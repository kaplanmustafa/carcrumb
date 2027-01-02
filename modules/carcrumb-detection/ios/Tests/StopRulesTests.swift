import XCTest
@testable import CarCrumbDetection

// "GPS'siz park" and "Kısa durak" (docs/DECISIONS.md, 21 Dec 2026), plus the altimeter
// effects. Runs only on macOS CI (`swift test`). Synthetic inputs; trace fixtures at the end.

/// Shared helpers: same drive as DetectionReducerTests, moved into the synthetic box (stop at 41.0 / -40.0 at t+600).
class StopRulesTestCase: XCTestCase {
  let reducer = DetectionReducer()
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

  func sample(_ lat: Double, _ lon: Double, speed: Double, at seconds: TimeInterval, accuracy: Double = 5) -> LocationSample {
    LocationSample(latitude: lat, longitude: lon, accuracy: accuracy, speed: speed, timestamp: t0.addingTimeInterval(seconds))
  }

  func run(_ events: [(TimeInterval, DetectionEvent)], from start: DetectionState = .idle) -> (DetectionState, [Effect]) {
    var state = start
    var effects: [Effect] = []
    for (s, e) in events {
      let (next, fx) = reducer.reduce(state, e, now: t0.addingTimeInterval(s))
      state = next
      effects += fx
    }
    return (state, effects)
  }

  func parks(_ fx: [Effect]) -> [ParkPoint] {
    fx.compactMap { if case let .saveParking(p) = $0 { return p } else { return nil } }
  }

  func tripStarts(_ fx: [Effect]) -> [Date] {
    fx.compactMap { if case let .beginTrip(d, _) = $0 { return d } else { return nil } }
  }

  func hasGeofence(_ fx: [Effect]) -> Bool {
    fx.contains { if case .setGeofence = $0 { return true } else { return false } }
  }

  func hasEndTrip(_ fx: [Effect]) -> Bool {
    fx.contains { if case .endTrip = $0 { return true } else { return false } }
  }

  /// liveUpdates reports "location unavailable" (positive evidence of weak GPS).
  func degraded(_ s: TimeInterval) -> (TimeInterval, DetectionEvent) {
    (s, .locationSignal(degraded: true))
  }

  /// Car stop point of `driveToStop`: good standstill fix (would be a high park).
  var stop: LocationSample { sample(41.0, -40.0, speed: 0, at: 600) }

  /// Drive with car link until a stop at (41.0, -40.0) at t+600; engine off (link drops) at `drop`.
  /// `linked: false`: no car link at all (bus / taxi / unknown car).
  func driveToStop(linkDropsAt drop: TimeInterval? = 602, linked: Bool = true) -> [(TimeInterval, DetectionEvent)] {
    var events: [(TimeInterval, DetectionEvent)] = [(0, .wake(.significantLocationChange))]
    if linked { events.append((1, .carLink(connected: true))) }
    events += [
      (10, .location(sample(41.01, -39.99, speed: 12, at: 10))),
      (598, .location(sample(41.0, -39.9999, speed: 2, at: 598))),
      (600, .location(sample(41.0, -40.0, speed: 0, at: 600))),
    ]
    if linked, let drop { events.append((drop, .carLink(connected: false))) }
    return events
  }
}

// MARK: - One altimeter for the whole GPS session (docs/DECISIONS.md "Kat tahmini")

final class ContinuousAltimeterTests: StopRulesTestCase {
  /// The altimeter keeps its zero between two stops: metres driven down are no floor change.
  func testMetresDrivenBetweenTwoStopsAreNoFloorChange() {
    let (state, effects) = run(driveToStop() + [
      degraded(603),
      (605, .motion(.walking)), (606, .altitude(relativeMeters: -2)),
      (608, .motion(.automotive)),
      (640, .motion(.walking)), (641, .altitude(relativeMeters: -8)),
      (655, .altitude(relativeMeters: -8.1)),
    ])
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.altitudeBaseline, -8)
    XCTAssertEqual(trip.stopEvidence?.floorChanged, false)
    XCTAssertTrue(parks(effects).isEmpty)
  }
}

// MARK: - GPS'siz park

final class GPSWeakParkTests: StopRulesTestCase {
  /// Indoor car park (home → work in the field): GPS reported unavailable, no fix after the
  /// walking start, 30 s of walking (Core Motion keeps reporting it) → low park right away
  /// instead of the 10 min timeout. The good standstill stop fix is still the park point, but
  /// the confidence is low on this path.
  func testIndoorCarParkWalking30sParksLowQuickly() {
    let events = driveToStop() + [
      degraded(603),
      (606, .motion(.walking, startedAt: at(604))),
      (616, .motion(.walking, startedAt: at(604))),
      (620, .tick), // 16 s walked
    ]
    let (before, _) = run(events)
    XCTAssertEqual(before.name, "MAYBE_PARKED")

    let (state, effects) = run(events + [(626, .motion(.walking, startedAt: at(604))), (634, .tick)]) // 30 s
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(Array(effects.suffix(5)), [
      .stopAltimeter,
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: at(634)),
      .saveParking(point),
      .setGeofence(center: stop, radius: 150),
    ])
  }

  /// Walking time is cumulative: two runs of 20 s and 12 s, separated by standing still.
  func testWalkingTimeIsCumulativeAcrossRuns() {
    let events = driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (626, .motion(.stationary, startedAt: at(625))), // 20 s (closed by Core Motion's date)
      (660, .motion(.walking, startedAt: at(658))),
      (665, .tick), // 20 + 7
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    XCTAssertEqual(run(events + [(670, .tick)]).0.name, "PARKED", "20 + 12 s ≥ 30 s")
  }

  /// Finding 3: an open walking run counts only up to its latest walking evidence + 10 s. A 5 s
  /// walk at the car park barrier, then no motion report at all: ticks never reach 30 s.
  func testOpenWalkingRunCountsOnlyToLastEvidence() {
    let (state, _) = run(driveToStop() + [
      degraded(603),
      (606, .motion(.walking, startedAt: at(604))),
      (620, .tick), (634, .tick), (660, .tick), (700, .tick),
    ])
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.walked(until: at(700), grace: 10), 12, "604 → 606 + 10 s")
  }

  /// Elevator: hardly any walking, but a floor change of ≥ 2.5 m (first reading = baseline)
  /// that persists: two readings ≥ 2.5 m at least 10 s apart.
  func testFloorChangeMustPersist() {
    let events = driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 10.0)), // baseline (absolute value is meaningless)
      (615, .motion(.stationary)), // 10 s walked, then the elevator
      (625, .altitude(relativeMeters: 8.8)),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED", "1.2 m is not a floor")
    let first = events + [(640, .altitude(relativeMeters: 7.4))]
    XCTAssertEqual(run(first).0.name, "MAYBE_PARKED", "one reading ≥ 2.5 m is not enough")
    let (state, effects) = run(first + [(650, .altitude(relativeMeters: 7.3))])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertEqual(parks(effects).map(\.confidence), [.low])
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(650))))
  }

  /// Finding 4: pressure spikes (door, ventilation) that fall back below 2.5 m never confirm.
  func testSingleAltitudeSpikeDoesNotConfirm() {
    let (state, effects) = run(driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 0.0)),
      (615, .motion(.stationary)),
      (620, .altitude(relativeMeters: -3.0)), // spike
      (625, .altitude(relativeMeters: -0.1)), // back: the run restarts
      (640, .altitude(relativeMeters: -3.0)), // spike again, 20 s after the first one
      (645, .altitude(relativeMeters: -0.2)),
      (700, .tick),
    ])
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.floorChanged, false)
    XCTAssertEqual(trip.stopEvidence?.maxAltitudeChange, 3.0)
    XCTAssertTrue(parks(effects).isEmpty)
  }

  /// With weak GPS and nothing confirming, the timeout is 5 min instead of 10.
  func testWeakGPSTimeoutIsFiveMinutes() {
    let events = driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (615, .motion(.stationary)), // 10 s walked: not enough
      (904, .tick),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    let (state, effects) = run(events + [(905, .tick)])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(605))), "timeout path: ends at the walking start")
  }

  /// No car link, weak GPS, only 15 s of walking: no weak-GPS park; at the 5 min timeout the
  /// trip ends uncertain without a park (a timeout is not a park confirmation).
  func testUnlinkedWeakGPS15sWalkingIsUncertainAtFiveMinutes() {
    let events = driveToStop(linked: false) + [
      degraded(603),
      (605, .motion(.walking)),
      (620, .motion(.stationary)), // 15 s
      (904, .tick),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    let (state, effects) = run(events + [(905, .tick)])
    XCTAssertEqual(state, .idle)
    XCTAssertEqual(Array(effects.suffix(3)), [.stopAltimeter, .stopGPS, .endTrip(status: .uncertain, endedAt: at(605))])
    XCTAssertTrue(parks(effects).isEmpty)
  }

  /// Q2: no fixes only because liveUpdates paused at standstill (traffic jam, false walking,
  /// no car link) is not weak GPS: 30 s of reported walking does not park, the timeout stays
  /// 10 min.
  func testStationaryPauseWithoutFixesIsNotWeakGPS() {
    let events = driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (615, .motion(.walking, startedAt: at(605))),
      (625, .motion(.walking, startedAt: at(605))),
      (635, .motion(.walking, startedAt: at(605))),
      (640, .tick),
      (904, .tick),
    ]
    let (state, effects) = run(events)
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertTrue(parks(effects).isEmpty)
    let (later, laterFx) = run(events + [(1205, .tick)])
    XCTAssertEqual(later, .idle)
    XCTAssertTrue(parks(laterFx).isEmpty)
  }

  /// Sliding window: while good fixes keep coming (every 20 s) GPS is good even with a
  /// degraded signal reported, so 95 s of walking near the car does not confirm; 30 s after the
  /// last good fix GPS is weak and the walking since the walking start confirms.
  func testGoodFixesKeepGPSGoodUntilWindowPasses() {
    var events = driveToStop() + [degraded(603), (605, .motion(.walking))]
    for s in stride(from: 620.0, through: 700, by: 20) {
      events.append((s, .location(sample(41.00005, -40.0, speed: 0.9, at: s)))) // ~6 m from the car
    }
    events.append((729, .tick))
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED", "last good fix 29 s ago")
    let (state, effects) = run(events + [(731, .tick)])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(731))))
    XCTAssertEqual(parks(effects).map(\.confidence), [.low])
  }

  /// No positive evidence of poor GPS: a good fix, then nothing for minutes is not weak (the
  /// old distance rule and the 10 min timeout stay).
  func testNoTroubleEvidenceKeepsDistanceRule() {
    let (state, _) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (640, .motion(.walking, startedAt: at(605))),
      (700, .tick),
      (905, .tick),
    ])
    XCTAssertEqual(state.name, "MAYBE_PARKED")
  }

  /// Market (field, 21 Dec 2026): car in the open, unlinked; the user walks 40 s outdoors with
  /// good fixes, then enters the building (poor fixes, location unavailable) and keeps walking.
  /// GPS turns weak 30 s after the last good fix and the walking since the walking start
  /// (including the outdoor part) confirms right then: low "Olası park", wake-only geofence.
  func testMarketWalkIntoBuildingParks30sAfterGPSTurnsWeak() {
    let events = driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (615, .location(sample(41.00005, -40.0, speed: 1.2, at: 615))),
      (625, .location(sample(41.0001, -40.0, speed: 1.2, at: 625))),
      (635, .location(sample(41.00015, -40.0, speed: 1.2, at: 635))),
      (645, .location(sample(41.0002, -40.0, speed: 1.2, at: 645))), // last good fix (22 m)
      (650, .locationSignal(degraded: true)),
      (655, .location(sample(41.0002, -40.0, speed: 0.8, at: 655, accuracy: 70))),
      (665, .motion(.walking, startedAt: at(605))),
      (674, .tick),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED", "29 s since the last good fix")
    let (state, effects) = run(events + [(675, .motion(.walking, startedAt: at(605))), (676, .tick)])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(Array(effects.suffix(4)), [
      .stopGPS, .endTrip(status: .uncertain, endedAt: at(675)), .saveParking(point), .setGeofence(center: stop, radius: 150),
    ])
  }

  /// Safety net: unlinked, 11 min in the market with good-enough GPS near the car (no weak
  /// evidence) and 90 s of walking: at the 10 min timeout a LOW "Olası park" at the candidate
  /// (uncertain trip, ends at the walking start, wake-only geofence) instead of no park.
  func testUnlinkedTimeoutWithEnoughWalkingWritesOlasiPark() {
    let events = driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.0001, -40.0, speed: 1.2, at: 620, accuracy: 12))),
      (695, .motion(.stationary, startedAt: at(695))), // 90 s walked
      (1204, .tick),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    let (state, effects) = run(events + [(1205, .tick)])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(Array(effects.suffix(4)), [
      .stopGPS, .endTrip(status: .uncertain, endedAt: at(605)), .saveParking(point), .setGeofence(center: stop, radius: 150),
    ])
  }

  /// Linked trips keep the old timeout result (confirmed + low park + geofence), whatever the
  /// walking; the safety net is for unlinked trips only.
  func testLinkedTimeoutUnchangedBySafetyNet() {
    let (state, effects) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.0001, -40.0, speed: 1.2, at: 620, accuracy: 12))),
      (695, .motion(.stationary, startedAt: at(695))),
      (1205, .tick),
    ])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(605))))
    XCTAssertTrue(hasGeofence(effects))
  }

  /// Pedometer steps extend an open Core Motion run up to the step-proven time, without the
  /// +10 s grace: 1.8 steps per second, each update capped by the gap since the previous one.
  func testPedometerStepsExtendOpenRunWithoutGrace() {
    let events = driveToStop() + [
      degraded(603),
      (605, .motion(.walking)), // report grace: up to 615
      (612, .steps(count: 13)), // 7.2 s of steps, capped by the 7 s gap → run proven to 612
      (622, .steps(count: 31)), // 10 s → 622
      (632, .steps(count: 49)), // 10 s → 632
      (634, .tick),
      (640, .tick),
    ]
    let (state, _) = run(events)
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.walked(until: at(640), grace: 10) ?? 0, 27, accuracy: 0.001, "no grace after the last step update")
    XCTAssertEqual(run(events + [(642, .steps(count: 67))]).0.name, "PARKED", "37 s")
    // Without the steps the run counts only to 605 + 10 s.
    let (noSteps, _) = run(driveToStop() + [degraded(603), (605, .motion(.walking)), (636, .tick)])
    XCTAssertEqual(noSteps.name, "MAYBE_PARKED")
  }

  /// Pedometer only (Core Motion said stationary right after the walking start): 60 steps ≈
  /// 33 s of walking confirm the 30 s rule with weak GPS.
  func testPedometerOnly60StepsConfirm() {
    let events = driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (606, .motion(.stationary, startedAt: at(606))), // 1 s
      (615, .steps(count: 20)), // 11.1 s of steps, capped by the 10 s gap since 605
      (627, .steps(count: 40)), // 11.1 s
      (638, .tick), // 22.1 s
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    let (state, effects) = run(events + [(639, .steps(count: 60))]) // 33.2 s
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(639))))
  }

  /// Walk / stop cycles: a late update after a long pause adds only the time of its steps; an
  /// unchanged or lower (stale) count adds nothing and keeps the reference.
  func testWalkStopCyclesDoNotInflate() {
    let events = driveToStop() + [
      (605, .motion(.walking)),
      (615, .motion(.stationary, startedAt: at(615))), // 10 s
      (620, .steps(count: 18)), // 10 s (no run open)
      (640, .steps(count: 18)), // unchanged
      (700, .steps(count: 27)), // 9 steps = 5 s, not the 60 s gap
      (710, .motion(.walking, startedAt: at(709))),
      (716, .motion(.stationary, startedAt: at(715))), // 6 s
      (760, .steps(count: 36)), // 5 s
      (770, .steps(count: 3)), // stale: ignored
      (800, .tick),
    ]
    let (state, _) = run(events)
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.walked(until: at(800), grace: 10) ?? 0, 36, accuracy: 0.001)
    XCTAssertEqual(trip.stopEvidence?.lastStepCount, 36)
    XCTAssertEqual(trip.stopEvidence?.stepsSinceWalking, 36)
    XCTAssertNil(trip.stopEvidence?.walkingRunSince)
  }

  /// Review: a late walking report dating its run before the latest step update does not
  /// count the step time again (the run starts at `lastStepAt`).
  func testLateWalkingRunDoesNotDoubleCountStepTime() {
    let events = driveToStop() + [
      (605, .motion(.walking)),
      (606, .motion(.stationary, startedAt: at(606))), // 1 s
      (630, .steps(count: 36)), // 20 s of steps (no run open)
      (632, .motion(.walking, startedAt: at(610))), // run dated 610, starts at 630
    ]
    let (state, _) = run(events)
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.walkingRunSince, at(630))
    XCTAssertEqual(trip.stopEvidence?.walked(until: at(632), grace: 10) ?? 0, 23, accuracy: 0.001, "1 + 20 + 2, not 1 + 20 + 22")
  }

  /// Review: the pedometer counts from the walking start, also for a late walking report
  /// (steps already walked are not lost).
  func testPedometerStartsAtWalkingStart() {
    let (state, effects) = run(driveToStop() + [(642, .motion(.walking, startedAt: at(605)))])
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertEqual(effects.last, .startAltimeter(since: at(605)))
  }

  /// Re-review 1: a single false `walking` report in a jam / tunnel, then 40 s of 1.5 m/s fixes
  /// with 80 m accuracy, no car link: the poor fixes are weakness evidence but not walking
  /// evidence, so the run ends at 605 + 10 s and nothing parks; the car moving on returns to
  /// DRIVING (Core Motion automotive or a fix at vehicle speed).
  func testPoorWalkingSpeedFixesInJamDoNotPark() {
    var events = driveToStop(linked: false) + [(605, .motion(.walking))]
    for (i, s) in stride(from: 610.0, through: 650, by: 5).enumerated() {
      events.append((s, .location(sample(41.0 + Double(i + 1) * 0.00007, -40.0, speed: 1.5, at: s, accuracy: 80))))
    }
    events.append((660, .tick))
    let (state, effects) = run(events)
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.walked(until: at(660), grace: 10) ?? 0, 10, accuracy: 0.001)
    XCTAssertTrue(parks(effects).isEmpty)
    XCTAssertEqual(run(events + [(665, .motion(.automotive))]).0.name, "DRIVING")
    XCTAssertEqual(run(events + [(665, .location(sample(41.002, -40.0, speed: 8, at: 665)))]).0.name, "DRIVING")
  }

  /// Re-review 2: a stale restore (process dead past the resume age) of an unlinked
  /// MAYBE_PARKED applies the same safety net as the live timeout: ≥ 60 s of walking up to the
  /// save time → LOW "Olası park" (uncertain, wake-only geofence); less → no park.
  func testStaleRestoreOfUnlinkedMaybeParkedAppliesSafetyNet() {
    func restored(walkedBefore: TimeInterval) -> (DetectionState, [Effect]) {
      let trip = Trip(startedAt: t0, hadCarLink: false, buffer: [stop],
                      stopEvidence: StopEvidence(walkedBefore: walkedBefore))
      let mp = DetectionState.maybeParked(trip: trip, candidate: stop, walkingSince: at(605))
      return StateRestorePolicy.restore(PersistedDetectionState(state: mp, savedAt: at(700)), now: at(700 + 3600))
    }
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    let (parked, parkedFx) = restored(walkedBefore: 70)
    XCTAssertEqual(parked, .parked(point))
    XCTAssertEqual(parkedFx, [.endTrip(status: .uncertain, endedAt: at(605)), .saveParking(point), .setGeofence(center: stop, radius: 150)])
    let (idle, idleFx) = restored(walkedBefore: 20)
    XCTAssertEqual(idle, .idle)
    XCTAssertEqual(idleFx, [.endTrip(status: .uncertain, endedAt: at(605))])
  }

  /// A fresh restore keeps the step reference: the pedometer restarts from the same walking
  /// start (`startAltimeter(since:)`), so its counts continue the old ones.
  func testFreshRestoreKeepsStepReference() {
    let trip = Trip(startedAt: t0, hadCarLink: true, buffer: [stop],
                    stopEvidence: StopEvidence(walkedBefore: 20, lastStepCount: 40))
    let mp = DetectionState.maybeParked(trip: trip, candidate: stop, walkingSince: at(605))
    let (state, fx) = StateRestorePolicy.restore(PersistedDetectionState(state: mp, savedAt: at(610)), now: at(650))
    XCTAssertEqual(fx, [.startGPS, .startAltimeter(since: at(605))])
    guard case let .maybeParked(restored, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(restored.stopEvidence?.lastStepCount, 40)
    XCTAssertEqual(restored.stopEvidence?.walkedBefore, 20)
  }

  /// A good fix after the walking start, then a floor change while GPS is still good (within
  /// the window): the readings do not count as a floor change, later weak GPS finds none.
  func testGoodFixThenFloorChangeDoesNotPark() {
    let (state, effects) = run(driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 0.0)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (630, .altitude(relativeMeters: -3.0)),
      (645, .altitude(relativeMeters: -3.1)),
      (700, .tick),
    ])
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.floorChanged, false, "readings taken while GPS was good")
    XCTAssertEqual(trip.stopEvidence?.maxAltitudeChange, 3.1)
    XCTAssertTrue(parks(effects).isEmpty)
  }

  /// A fix with bad accuracy or unknown speed does not make GPS "good"; it is itself evidence
  /// of weak GPS (no locationSignal needed).
  func testPoorOrSpeedlessFixesKeepGPSWeak() {
    let (state, _) = run(driveToStop() + [
      (605, .motion(.walking)),
      (615, .location(sample(41.0001, -40.0, speed: 1, at: 615, accuracy: 65))),
      (625, .location(sample(41.0001, -40.0, speed: -1, at: 625, accuracy: 8))),
      (630, .motion(.walking, startedAt: at(605))),
      (636, .tick),
    ])
    XCTAssertEqual(state.name, "PARKED")
  }

  /// Car link still connected (CarPlay on): neither walking nor a floor change confirms.
  func testCarLinkConnectedBlocksWeakGPSPark() {
    let (state, effects) = run(driveToStop(linkDropsAt: nil) + [
      degraded(603),
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 0)),
      (640, .altitude(relativeMeters: 3.5)),
      (651, .altitude(relativeMeters: 3.6)),
      (660, .motion(.walking, startedAt: at(605))),
      (700, .tick),
    ])
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertTrue(parks(effects).isEmpty)
  }

  /// No car link at all: "Bağlantısız park" — uncertain trip, low park, wake-only geofence (22 Dec 2026).
  func testUnlinkedTripWeakGPSWritesLowUnlinkedParkWithWakeGeofence() {
    let (state, effects) = run(driveToStop(linked: false) + [
      degraded(603),
      (605, .motion(.walking)),
      (630, .motion(.walking, startedAt: at(605))),
      (640, .tick),
    ])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(Array(effects.suffix(4)), [
      .stopGPS, .endTrip(status: .uncertain, endedAt: at(640)), .saveParking(point), .setGeofence(center: stop, radius: 150),
    ])
  }

  /// A late walking report (start 46 s ago, no fix since): confirmed in the same reduction,
  /// so the altimeter is never started nor stopped.
  func testLateWalkingWithWeakGPSConfirmsOnEntryWithoutAltimeter() {
    let (state, effects) = run(driveToStop() + [degraded(603), (650, .motion(.walking, startedAt: at(604)))])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertFalse(effects.contains { $0.isAltimeter })
    XCTAssertEqual(parks(effects).map(\.confidence), [.low])
  }

  /// A park confirmation wins over everything else in the same event: 35 s of walking with
  /// weak GPS were reached before the automotive report is handled.
  func testParkConfirmationWinsOverAutomotiveReport() {
    let (state, effects) = run(driveToStop() + [
      degraded(603),
      (605, .motion(.walking)),
      (630, .motion(.walking, startedAt: at(605))),
      (640, .motion(.automotive, startedAt: at(639))),
    ])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(640))))
  }

  /// Finding 8: a MAYBE_PARKED state saved by an older build (no stopEvidence) starts
  /// conservatively: GPS assumed good, so no weak-GPS park and the 10 min timeout.
  func testStateWithoutStopEvidenceAssumesGoodGPS() {
    let trip = Trip(startedAt: t0, hadCarLink: true, buffer: [stop], carLinkConnected: false,
                    lastMovingAt: at(598), stoppedAt: at(598), lastStopFix: stop, lastActivity: .walking,
                    gpsDegraded: true)
    let old = DetectionState.maybeParked(trip: trip, candidate: stop, walkingSince: at(605))
    XCTAssertEqual(reducer.reduce(old, .tick, now: at(640)).0.name, "MAYBE_PARKED")
    XCTAssertEqual(reducer.reduce(old, .tick, now: at(904)).0.name, "MAYBE_PARKED", "not the 5 min timeout")
    XCTAssertEqual(reducer.reduce(old, .tick, now: at(1205)).0.name, "PARKED", "10 min timeout")
  }
}

// MARK: - Altimeter effects

final class AltimeterEffectTests: StopRulesTestCase {
  func testStartOnEnterStopOnEveryExit() {
    let (mp, enter) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))), // GPS good: stays
    ])
    XCTAssertEqual(mp.name, "MAYBE_PARKED")
    XCTAssertEqual(enter.filter(\.isAltimeter), [.startAltimeter(since: at(605))])
    XCTAssertEqual(enter.last, .startAltimeter(since: at(605)), "appended after the entering reduction's effects")

    // Back to DRIVING (automotive), by a fast fix, by a park, by a timeout: stopAltimeter first.
    let exits: [(TimeInterval, DetectionEvent)] = [
      (630, .motion(.automotive)),
      (630, .location(sample(41.001, -40.0, speed: 9, at: 630))),
      (630, .location(sample(41.0005, -40.0, speed: 1.2, at: 630))),
      (1205, .tick),
    ]
    for (s, event) in exits {
      let (next, fx) = reducer.reduce(mp, event, now: at(s))
      XCTAssertNotEqual(next.name, "MAYBE_PARKED", "\(event.typeName)")
      XCTAssertEqual(fx.first, .stopAltimeter, "\(event.typeName)")
      XCTAssertEqual(fx.filter(\.isAltimeter), [.stopAltimeter])
    }
  }

  func testAltitudeOutsideMaybeParkedIsIgnored() {
    let (driving, _) = run(driveToStop(linkDropsAt: nil))
    let (next, fx) = reducer.reduce(driving, .altitude(relativeMeters: 50), now: at(700))
    XCTAssertEqual(next, driving)
    XCTAssertEqual(fx, [])
    XCTAssertEqual(reducer.reduce(.idle, .altitude(relativeMeters: 1), now: at(700)).1, [])
  }

  func testFirstReadingIsTheBaseline() {
    let (state, _) = run(driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: -4.0)),
      (607, .altitude(relativeMeters: -3.5)),
    ])
    guard case let .maybeParked(trip, _, _) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.stopEvidence?.altitudeBaseline, -4.0)
    XCTAssertEqual(trip.stopEvidence?.maxAltitudeChange, 0.5)
  }

  /// The location signal level is kept on the trip in DRIVING and seeds the stop evidence.
  func testLocationSignalSeedsStopEvidence() {
    let (driving, fx) = run(driveToStop() + [degraded(603)])
    guard case let .driving(trip) = driving else { return XCTFail("got \(driving.name)") }
    XCTAssertTrue(trip.gpsDegraded)
    XCTAssertFalse(fx.contains { $0.isAltimeter })
    let (mp, _) = reducer.reduce(driving, .motion(.walking), now: at(605))
    guard case let .maybeParked(parkedTrip, _, _) = mp else { return XCTFail("got \(mp.name)") }
    let evidence = parkedTrip.stopEvidence
    XCTAssertEqual(evidence?.lastTroubleAt, at(605))
    XCTAssertEqual(evidence?.lastGoodFixAt, at(600), "seeded from the buffer (stop fix)")
    XCTAssertEqual(evidence?.isGPSWeak(at: at(629), window: 30, signalDegraded: true), false, "good fix 29 s ago")
    XCTAssertEqual(evidence?.isGPSWeak(at: at(630), window: 30, signalDegraded: true), true)
    XCTAssertEqual(evidence?.isGPSWeak(at: at(630), window: 30, signalDegraded: false), true, "trouble after the good fix")
  }
}

// MARK: - Kısa durak

final class ShortStopTests: StopRulesTestCase {
  /// Stop with walking (good GPS, too close to confirm), back in the car, link reconnects.
  func stopWithWalking(walkUntil: TimeInterval = 700) -> [(TimeInterval, DetectionEvent)] {
    driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (walkUntil, .motion(.stationary)),
      (840, .carLink(connected: true)),
    ]
  }

  /// Automotive after 4 min (95 s walked), then driving speed: end + park + begin in one list.
  func testShortStopSplitsTripViaAutomotive() {
    let (back, fx1) = run(stopWithWalking() + [(850, .motion(.automotive, startedAt: at(845)))])
    guard case let .driving(oldTrip) = back else { return XCTFail("got \(back.name)") }
    XCTAssertEqual(oldTrip.pendingStop, PendingStop(candidate: stop, walkingSince: at(605), endedAt: at(845)))
    XCTAssertEqual(fx1.last, .stopAltimeter)

    let resume = sample(41.01, -39.99, speed: 10, at: 870)
    let (state, fx) = reducer.reduce(back, .location(resume), now: at(870))
    let point = ParkPoint(location: stop, confidence: .high, parkedAt: at(600))
    XCTAssertEqual(fx, [
      .endTrip(status: .confirmed, endedAt: at(605)),
      .saveParking(point),
      .setGeofence(center: stop, radius: 150),
      .beginTrip(startedAt: at(845), startPoint: startAtStop(at: 845)), // ~1.4 km, high park: <= 3 km
    ], "GPS stays on: no stopGPS / startGPS")
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.startedAt, at(845))
    XCTAssertTrue(trip.hadCarLink)
    XCTAssertTrue(trip.carLinkConnected)
    XCTAssertEqual(trip.buffer, [resume])
    XCTAssertEqual(trip.lastStopFix, resume)
    XCTAssertEqual(trip.lastMovingAt, at(870))
    XCTAssertNil(trip.pendingStop)
    XCTAssertNil(trip.stopEvidence)
    XCTAssertNil(trip.candidateExcludedSince)
  }

  /// The fast fix arrives while still MAYBE_PARKED (no automotive report): split at that fix.
  func testShortStopSplitsTripDirectlyFromMaybeParked() {
    let (state, fx) = run(stopWithWalking() + [(870, .location(sample(41.01, -39.99, speed: 10, at: 870)))])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(Array(fx.suffix(5)), [
      .stopAltimeter,
      .endTrip(status: .confirmed, endedAt: at(605)),
      .saveParking(ParkPoint(location: stop, confidence: .high, parkedAt: at(600))),
      .setGeofence(center: stop, radius: 150),
      // Kept before the fix that split the trip (route order).
      .beginTrip(startedAt: at(870), startPoint: startAtStop(at: 869)),
    ])
    XCTAssertEqual(tripStarts(fx), [t0, at(870)])
  }

  /// Two short stops in a row: each new piece starts at its own stop.
  func testTwoShortStopsInARowEachStartAtTheirOwnStop() {
    let second = sample(41.02, -39.98, speed: 0, at: 1000)
    let first: [(TimeInterval, DetectionEvent)] = stopWithWalking() + [
      (850, .motion(.automotive, startedAt: at(845))),
      (870, .location(sample(41.01, -39.99, speed: 10, at: 870))),
    ]
    let next: [(TimeInterval, DetectionEvent)] = [
      (998, .location(sample(41.02, -39.9801, speed: 2, at: 998))),
      (1000, .location(second)),
      (1002, .carLink(connected: false)),
      (1005, .motion(.walking)),
      (1020, .location(sample(41.02005, -39.98, speed: 0.9, at: 1020))),
      (1100, .motion(.stationary)),
      (1250, .motion(.automotive)),
      (1270, .location(sample(41.022, -39.98, speed: 10, at: 1270))), // ~220 m
    ]
    let (_, fx) = run(first + next)
    var secondStart = second
    secondStart.timestamp = at(1250)
    XCTAssertEqual(parks(fx).map(\.location), [stop, second])
    XCTAssertTrue(fx.contains(.beginTrip(startedAt: at(845), startPoint: startAtStop(at: 845))))
    XCTAssertEqual(fx.last, .beginTrip(startedAt: at(1250), startPoint: secondStart))
  }

  /// The stop as the start point of the next trip.
  func startAtStop(at s: TimeInterval) -> LocationSample {
    var point = stop
    point.timestamp = at(s)
    return point
  }

  /// Unlinked short stop ("Olası park", limit 1 km): the drive home starts at the stop.
  func testUnlinkedShortStopSeedsTheNextStartNearby() {
    let (_, fx) = run(driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)),
      (850, .motion(.automotive)),
      (870, .location(sample(41.002, -40.0, speed: 10, at: 870))), // ~220 m
    ])
    XCTAssertEqual(fx.last, .beginTrip(startedAt: at(850), startPoint: startAtStop(at: 850)))
  }

  /// Finding 1: noisy fixes at "driving speed" (80 m accuracy indoors) never split, by either
  /// path; the qualified stop stays pending and the next good fast fix splits. A single one does
  /// not even end the stop check (2 Jan 2027), two in a row go back to the trip.
  func testNoisyFastFixDoesNotSplit() {
    let noisy = sample(41.0003, -40.0, speed: 6, at: 870, accuracy: 80)
    XCTAssertEqual(run(stopWithWalking() + [(870, .location(noisy))]).0.name, "MAYBE_PARKED")
    let again = sample(41.0003, -40.0, speed: 6, at: 871, accuracy: 80)
    let (direct, directFx) = run(stopWithWalking() + [(870, .location(noisy)), (871, .location(again))])
    guard case let .driving(directTrip) = direct else { return XCTFail("got \(direct.name)") }
    XCTAssertEqual(tripStarts(directFx), [t0])
    XCTAssertFalse(hasEndTrip(directFx))
    XCTAssertEqual(directTrip.pendingStop, PendingStop(candidate: stop, walkingSince: at(605), endedAt: at(871)))

    let viaAutomotive = stopWithWalking() + [
      (850, .motion(.automotive, startedAt: at(845))),
      (860, .location(sample(41.0003, -40.0, speed: 6, at: 860, accuracy: 80))),
    ]
    let (pending, pendingFx) = run(viaAutomotive)
    guard case let .driving(pendingTrip) = pending else { return XCTFail("got \(pending.name)") }
    XCTAssertEqual(tripStarts(pendingFx), [t0])
    XCTAssertFalse(hasEndTrip(pendingFx))
    XCTAssertNotNil(pendingTrip.pendingStop)

    let (_, splitFx) = run(viaAutomotive + [(870, .location(sample(41.01, -39.99, speed: 10, at: 870)))])
    XCTAssertEqual(tripStarts(splitFx), [t0, at(845)])
  }

  /// Under 3 min: back to the same trip (traffic / quick stop).
  func testShortTrafficStopStaysSameTrip() {
    let (state, fx) = run(driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)), // false walking in traffic
      (700, .motion(.automotive)),
      (710, .location(sample(41.01, -39.99, speed: 10, at: 710))),
    ])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(tripStarts(fx), [t0])
    XCTAssertFalse(hasEndTrip(fx))
  }

  /// Boundary: link dropped, 95 s walked; a 170 s stop is one trip, 180 s splits (both paths).
  func testStopDurationBoundary() {
    let base = driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)), // 95 s walked
    ]
    func fast(_ s: TimeInterval) -> (TimeInterval, DetectionEvent) {
      (s, .location(sample(41.01, -39.99, speed: 10, at: s)))
    }
    let short = run(base + [(776, .motion(.automotive, startedAt: at(775))), fast(780)])
    XCTAssertEqual(tripStarts(short.1), [t0], "170 s: one trip")
    XCTAssertFalse(hasEndTrip(short.1))
    let enough = run(base + [(786, .motion(.automotive, startedAt: at(785))), fast(790)])
    XCTAssertEqual(tripStarts(enough.1), [t0, at(785)], "180 s: split")

    XCTAssertEqual(tripStarts(run(base + [fast(775)]).1), [t0], "direct path, 170 s")
    XCTAssertEqual(tripStarts(run(base + [fast(785)]).1), [t0, at(785)], "direct path, 180 s")
  }

  /// A long stop with little walking (15 s): same trip.
  func testLongStopWithoutEnoughWalkingStaysSameTrip() {
    let (state, fx) = run(driveToStop() + [
      (606, .motion(.walking, startedAt: at(605))),
      (610, .location(sample(41.00003, -40.0, speed: 0.6, at: 610))),
      (620, .motion(.stationary, startedAt: at(620))),
      (900, .motion(.automotive)),
      (910, .location(sample(41.01, -39.99, speed: 10, at: 910))),
    ])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(tripStarts(fx), [t0])
    XCTAssertTrue(parks(fx).isEmpty)
  }

  /// No car link: the first part is uncertain with a low unlinked park and its wake-only geofence;
  /// the next trip starts without a car link too.
  func testUnlinkedShortStopWritesOlasiParkWithWakeGeofence() {
    let (state, fx) = run(driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)),
      (850, .motion(.automotive)),
      (870, .location(sample(41.01, -39.99, speed: 10, at: 870))),
    ])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(Array(fx.suffix(4)), [
      .endTrip(status: .uncertain, endedAt: at(605)),
      .saveParking(point),
      .setGeofence(center: stop, radius: 150),
      .beginTrip(startedAt: at(850)), // ~1.4 km from a low park: farther than 1 km, no start point
    ])
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertFalse(trip.hadCarLink)
  }

  /// Q5: walking out again after a qualified stop (forgot something) keeps the pending stop;
  /// the trip still ends at the first walking start and the next one begins when the car
  /// finally leaves, by both paths.
  func testNewWalkingKeepsPendingStop() {
    let again = stopWithWalking() + [
      (850, .motion(.automotive, startedAt: at(845))),
      (860, .carLink(connected: false)),
      (870, .motion(.walking)),
    ]
    let (mp, _) = run(again)
    guard case let .maybeParked(trip, _, walkingSince) = mp else { return XCTFail("got \(mp.name)") }
    XCTAssertEqual(trip.pendingStop, PendingStop(candidate: stop, walkingSince: at(605), endedAt: at(845)))
    XCTAssertEqual(walkingSince, at(870))

    let viaAutomotive = run(again + [
      (880, .motion(.automotive, startedAt: at(878))),
      (890, .location(sample(41.01, -39.99, speed: 10, at: 890))),
    ])
    XCTAssertEqual(tripStarts(viaAutomotive.1), [t0, at(878)])
    XCTAssertTrue(viaAutomotive.1.contains(.endTrip(status: .confirmed, endedAt: at(605))))

    let direct = run(again + [(890, .location(sample(41.01, -39.99, speed: 10, at: 890)))])
    XCTAssertEqual(tripStarts(direct.1), [t0, at(890)])
    XCTAssertTrue(direct.1.contains(.endTrip(status: .confirmed, endedAt: at(605))))
  }

  /// Car link connected during the whole stop (never dropped since the walking start): the
  /// user stayed with the running car, so a long stop with walking is still one trip, by both
  /// the automotive path and the direct path.
  func testLinkConnectedWholeStopStaysOneTrip() {
    let stop: [(TimeInterval, DetectionEvent)] = driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)), // 95 s walked, 4+ min stop
    ]
    let viaAutomotive = run(stop + [
      (850, .motion(.automotive)),
      (870, .location(sample(41.01, -39.99, speed: 10, at: 870))),
    ])
    let direct = run(stop + [(870, .location(sample(41.01, -39.99, speed: 10, at: 870)))])
    for (state, fx) in [viaAutomotive, direct] {
      XCTAssertEqual(state.name, "DRIVING")
      XCTAssertEqual(tripStarts(fx), [t0], "no split")
      XCTAssertFalse(hasEndTrip(fx))
      XCTAssertTrue(parks(fx).isEmpty)
    }
  }

  /// Link connected at the walking start, dropped during the stop, reconnected before driving
  /// off: split, by both paths.
  func testLinkDroppedThenReconnectedDuringStopSplits() {
    let stop: [(TimeInterval, DetectionEvent)] = driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (640, .carLink(connected: false)),
      (700, .motion(.stationary)),
      (840, .carLink(connected: true)),
    ]
    let viaAutomotive = run(stop + [
      (850, .motion(.automotive, startedAt: at(845))),
      (870, .location(sample(41.01, -39.99, speed: 10, at: 870))),
    ])
    XCTAssertEqual(tripStarts(viaAutomotive.1), [t0, at(845)])
    let direct = run(stop + [(870, .location(sample(41.01, -39.99, speed: 10, at: 870)))])
    XCTAssertEqual(tripStarts(direct.1), [t0, at(870)])
    for (state, fx) in [viaAutomotive, direct] {
      XCTAssertTrue(fx.contains(.endTrip(status: .confirmed, endedAt: at(605))))
      guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
      XCTAssertTrue(trip.carLinkConnected)
    }
  }

  /// Slow vehicle speed (leaving the parking lot) does not split yet; driving speed does.
  func testPendingStopWaitsForDrivingSpeed() {
    let (state, fx) = run(stopWithWalking() + [
      (850, .motion(.automotive)),
      (860, .location(sample(41.0002, -40.0, speed: 3, at: 860))),
    ])
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertNotNil(trip.pendingStop)
    XCTAssertEqual(tripStarts(fx), [t0])
  }
}

// MARK: - Walking-phase fixes are never candidates (Q4)

final class WalkingFixExclusionTests: StopRulesTestCase {
  /// Walking → automotive (no fix at vehicle speed) → walking fixes must not become the park
  /// point of the next walking start; a good fix at vehicle speed lifts the exclusion.
  func testWalkingFixesAreNeverCandidatesAfterReturnWithoutVehicleFix() {
    let back = driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (630, .location(sample(41.0001, -40.0, speed: 1.0, at: 630))),
      (650, .motion(.automotive)),
    ]
    let (driving, _) = run(back)
    guard case let .driving(trip) = driving else { return XCTFail("got \(driving.name)") }
    XCTAssertEqual(trip.candidateExcludedSince, at(605))
    XCTAssertFalse(trip.buffer.contains { $0.timestamp >= at(605) }, "walking fixes dropped")
    XCTAssertEqual(trip.lastStopFix, stop)

    // Still walking around (the automotive report was wrong): a good walking-speed fix, then
    // walking again. The candidate stays the car's stop point.
    let (mp, _) = run(back + [
      (660, .location(sample(41.0002, -40.0, speed: 1.0, at: 660))),
      (670, .motion(.walking, startedAt: at(668))),
    ])
    guard case let .maybeParked(_, candidate, _) = mp else { return XCTFail("got \(mp.name)") }
    XCTAssertEqual(candidate, stop)

    let (moving, _) = run(back + [(680, .location(sample(41.001, -40.0, speed: 9, at: 680)))])
    guard case let .driving(movingTrip) = moving else { return XCTFail("got \(moving.name)") }
    XCTAssertNil(movingTrip.candidateExcludedSince)
    XCTAssertEqual(movingTrip.buffer.last?.timestamp, at(680))
  }

  /// Back to DRIVING by a good fast fix: the walking fixes of the stop leave the buffer too.
  func testReturnByVehicleFixDropsWalkingFixes() {
    let (state, _) = run(driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (630, .location(sample(41.001, -40.0, speed: 9, at: 630))),
    ])
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertNil(trip.candidateExcludedSince)
    XCTAssertEqual(trip.buffer.filter { $0.timestamp >= at(605) }.map(\.timestamp), [at(630)])
  }
}

// MARK: - Adım şartı

/// "Adım şartı" (DECISIONS "GPS'siz park", 21 Dec 2026): without car link, every park
/// confirmation needs ≥ `unlinkedMinSteps` (10) pedometer steps since MAYBE_PARKED started,
/// when the pedometer is available (`.pedometerAvailability(available: true)`).
final class StepRequirementTests: StopRulesTestCase {
  var unlinkedPoint: ParkPoint { ParkPoint(location: stop, confidence: .low, parkedAt: at(600)) }

  /// Unlinked stop, pedometer availability fed at t+604 (nil = not fed), Core Motion says
  /// walking from t+605, good walking-speed fixes ending 55 m away at t+640 (55 − 5 ≥ 40 m:
  /// the distance rule alone would confirm).
  func walkAway(available: Bool?, steps: [(TimeInterval, Int)] = []) -> [(TimeInterval, DetectionEvent)] {
    var events = driveToStop(linked: false)
    if let available { events.append((604, .pedometerAvailability(available: available))) }
    events += [
      (605, .motion(.walking)),
      (620, .location(sample(41.0002, -40.0, speed: 1.2, at: 620))),
    ]
    events += steps.filter { $0.0 < 640 }.map { ($0.0, DetectionEvent.steps(count: $0.1)) }
    events.append((640, .location(sample(41.0005, -40.0, speed: 1.2, at: 640))))
    events += steps.filter { $0.0 >= 640 }.map { ($0.0, DetectionEvent.steps(count: $0.1)) }
    return events
  }

  /// Jam with a false walking report: good fixes 50 m away (car creeping) but 0 steps → no park.
  func testUnlinkedFalseWalkingWithoutStepsDoesNotPark() {
    let (state, effects) = run(walkAway(available: true))
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertTrue(parks(effects).isEmpty)
    XCTAssertFalse(hasEndTrip(effects))
  }

  /// Same with 20 steps → "Olası park" (uncertain, low, wake-only geofence) at the far fix.
  func testUnlinkedWalkWithStepsParks() {
    let (state, effects) = run(walkAway(available: true, steps: [(630, 20)]))
    XCTAssertEqual(state, .parked(unlinkedPoint))
    XCTAssertEqual(Array(effects.suffix(4)), [
      .stopGPS, .endTrip(status: .uncertain, endedAt: at(640)), .saveParking(unlinkedPoint), .setGeofence(center: stop, radius: 150),
    ])
  }

  /// Steps arriving after the far fix confirm with the latest fix (fixes may stop once the
  /// user stands still).
  func testStepsAfterFarFixConfirmWithLatestFix() {
    let (state, effects) = run(walkAway(available: true, steps: [(645, 20)]))
    XCTAssertEqual(state, .parked(unlinkedPoint))
    XCTAssertTrue(effects.contains(.endTrip(status: .uncertain, endedAt: at(645))))
  }

  /// Boundary: 9 steps are not enough, 10 are.
  func testMinimumStepsBoundary() {
    XCTAssertEqual(run(walkAway(available: true, steps: [(630, 9)])).0.name, "MAYBE_PARKED")
    XCTAssertEqual(run(walkAway(available: true, steps: [(630, 10)])).0.name, "PARKED")
    // Counts are cumulative since the walking start: the highest one counts, a lower (stale)
    // count changes nothing.
    let (state, _) = run(walkAway(available: true, steps: [(625, 30), (630, 5), (635, 12)]))
    XCTAssertEqual(state.name, "PARKED")
    let (pending, _) = run(walkAway(available: true, steps: [(625, 4), (630, 2), (635, 5)]))
    guard case let .maybeParked(trip, _, _) = pending else { return XCTFail("got \(pending.name)") }
    XCTAssertEqual(trip.stopEvidence?.stepsSinceWalking, 5)
    XCTAssertEqual(trip.stopEvidence?.lastStepCount, 5)
  }

  /// Pedometer unavailable / not authorized, or availability unknown (older state): old
  /// behaviour, the distance rule parks with 0 steps.
  func testPedometerUnavailableKeepsOldBehaviour() {
    XCTAssertEqual(run(walkAway(available: false)).0, .parked(unlinkedPoint))
    XCTAssertEqual(run(walkAway(available: nil)).0, .parked(unlinkedPoint))
  }

  /// Late walking report while still DRIVING: the far fix is already in the buffer, but no
  /// steps can exist yet → MAYBE_PARKED; the first steps then confirm with that fix.
  func testLateWalkingReportWaitsForSteps() {
    let events = driveToStop(linked: false) + [
      (604, .pedometerAvailability(available: true)),
      (640, .location(sample(41.0005, -40.0, speed: 1.2, at: 640))),
      (642, .motion(.walking, startedAt: at(605))),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    let (state, effects) = run(events + [(650, .steps(count: 20))])
    XCTAssertEqual(state, .parked(unlinkedPoint))
    XCTAssertTrue(effects.contains(.endTrip(status: .uncertain, endedAt: at(650))))
  }

  /// Weak GPS evidence (36 s of walking while GPS is weak) needs steps too.
  func testWeakGPSParkNeedsSteps() {
    let base = driveToStop(linked: false) + [
      degraded(603),
      (604, .pedometerAvailability(available: true)),
      (606, .motion(.walking, startedAt: at(604))),
      (616, .motion(.walking, startedAt: at(604))),
      (626, .motion(.walking, startedAt: at(604))),
    ]
    let tail: [(TimeInterval, DetectionEvent)] = [(636, .motion(.walking, startedAt: at(604))), (640, .tick)]
    let (noSteps, effects) = run(base + tail)
    XCTAssertEqual(noSteps.name, "MAYBE_PARKED")
    XCTAssertTrue(parks(effects).isEmpty)
    let (withSteps, fx) = run(base + [(630, .steps(count: 40))] + tail)
    XCTAssertEqual(withSteps, .parked(unlinkedPoint))
    XCTAssertTrue(hasGeofence(fx), "wake-only geofence (22 Dec 2026)")
  }

  /// Safety net: 90 s of walking reports but 0 steps → no park at the timeout (uncertain trip);
  /// with steps → "Olası park" as before.
  func testSafetyNetNeedsSteps() {
    let events = driveToStop(linked: false) + [
      (604, .pedometerAvailability(available: true)),
      (605, .motion(.walking)),
      (620, .location(sample(41.0001, -40.0, speed: 1.2, at: 620, accuracy: 12))),
      (695, .motion(.stationary, startedAt: at(695))), // 90 s walked
    ]
    let (state, effects) = run(events + [(1205, .tick)])
    XCTAssertEqual(state, .idle)
    XCTAssertTrue(parks(effects).isEmpty)
    XCTAssertEqual(effects.last, .endTrip(status: .uncertain, endedAt: at(605)))
    let (parked, _) = run(events + [(700, .steps(count: 60)), (1205, .tick)])
    XCTAssertEqual(parked, .parked(unlinkedPoint))
  }

  /// Stale restore applies the same safety net, so it needs the steps too.
  func testStaleRestoreSafetyNetNeedsSteps() {
    let events = driveToStop(linked: false) + [
      (604, .pedometerAvailability(available: true)),
      (605, .motion(.walking)),
      (695, .motion(.stationary, startedAt: at(695))),
    ]
    let (noSteps, _) = run(events)
    let (withSteps, _) = run(events + [(700, .steps(count: 60))])
    guard case let .maybeParked(trip, candidate, since) = noSteps,
          case let .maybeParked(stepTrip, _, _) = withSteps else { return XCTFail("not MAYBE_PARKED") }
    let (a, _) = reducer.maybeParkedTimedOut(trip, candidate: candidate, walkingSince: since, walkedUntil: at(700))
    XCTAssertEqual(a, .idle)
    let (b, _) = reducer.maybeParkedTimedOut(stepTrip, candidate: candidate, walkingSince: since, walkedUntil: at(700))
    XCTAssertEqual(b, .parked(unlinkedPoint))
  }

  /// Unlinked short stop with 0 steps: no split, the stop stays in the same trip.
  func testUnlinkedShortStopWithoutStepsDoesNotSplit() {
    let stopEvents: [(TimeInterval, DetectionEvent)] = driveToStop(linked: false) + [
      (604, .pedometerAvailability(available: true)),
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
    ]
    let rest: [(TimeInterval, DetectionEvent)] = [
      (700, .motion(.stationary)),
      (850, .motion(.automotive)),
      (870, .location(sample(41.01, -39.99, speed: 10, at: 870))),
    ]
    let (state, fx) = run(stopEvents + rest)
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(trip.startedAt, t0)
    XCTAssertNil(trip.pendingStop)
    XCTAssertEqual(tripStarts(fx), [t0])
    XCTAssertFalse(hasEndTrip(fx))
    // With steps the old split applies.
    let (split, fx2) = run(stopEvents + [(650, .steps(count: 60))] + rest)
    XCTAssertEqual(tripStarts(fx2), [t0, at(850)])
    XCTAssertEqual(parks(fx2), [unlinkedPoint])
    guard case let .driving(next) = split else { return XCTFail("got \(split.name)") }
    XCTAssertEqual(next.pedometerAvailable, true, "the next trip inherits the availability")
  }

  /// Linked trips: no step requirement.
  func testLinkedTripUnaffected() {
    let events = driveToStop() + [
      (604, .pedometerAvailability(available: true)),
      (605, .motion(.walking)),
      (640, .location(sample(41.0005, -40.0, speed: 1.2, at: 640))),
    ]
    let (state, effects) = run(events)
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(640))))
    XCTAssertTrue(hasGeofence(effects))
  }

  /// Persisted state: the availability and the step total survive; older states decode as
  /// unknown availability (requirement skipped) and 0 steps.
  func testCodableRoundTripAndLegacyDecode() throws {
    var evidence = StopEvidence(walkingRunSince: at(605))
    evidence.stepsSinceWalking = 37
    let trip = Trip(startedAt: t0, hadCarLink: false, stopEvidence: evidence, pedometerAvailable: true)
    let decoded = try JSONDecoder().decode(Trip.self, from: JSONEncoder().encode(trip))
    XCTAssertEqual(decoded, trip)

    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(trip)) as! [String: Any]
    legacy.removeValue(forKey: "pedometerAvailable")
    var legacyEvidence = legacy["stopEvidence"] as! [String: Any]
    legacyEvidence.removeValue(forKey: "stepsSinceWalking")
    legacy["stopEvidence"] = legacyEvidence
    let old = try JSONDecoder().decode(Trip.self, from: JSONSerialization.data(withJSONObject: legacy))
    XCTAssertNil(old.pedometerAvailable)
    XCTAssertEqual(old.stopEvidence?.stepsSinceWalking, 0)
  }

  /// Outside an open trip the availability event changes nothing.
  func testAvailabilityIgnoredOutsideOpenTrip() {
    XCTAssertEqual(reducer.reduce(.idle, .pedometerAvailability(available: true), now: t0).0, .idle)
    let md = DetectionState.maybeDriving(since: t0, carLink: false)
    XCTAssertEqual(reducer.reduce(md, .pedometerAvailability(available: true), now: at(5)).0, md)
  }

  /// `pedometerAvailability` wire format (sensor trace) round-trips.
  func testPedometerAvailabilityWireFormat() throws {
    let record = TraceRecord(time: t0, event: .pedometerAvailability(available: true))
    let line = try TraceFormat.encodeLine(record)
    XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(#""available":true"#))
    XCTAssertEqual(try TraceFormat.decodeLines(line), [record])
  }
}

// MARK: - Yürüme bildirimi gelmezse

/// DECISIONS "Yürüme bildirimi gelmezse" (2 Jan 2027): an unlinked trip about to end without a park
/// asks for the steps since the car last moved.
final class StopStepsTests: StopRulesTestCase {
  var point: ParkPoint { ParkPoint(location: stop, confidence: .low, parkedAt: at(600)) }

  /// Last vehicle-speed fix at t+590, standstill at t+600, no walking report ever.
  func drive(pedometer: Bool? = true) -> [(TimeInterval, DetectionEvent)] {
    var events: [(TimeInterval, DetectionEvent)] = [
      (0, .wake(.significantLocationChange)),
      (10, .location(sample(41.01, -39.99, speed: 12, at: 10))),
      (590, .location(sample(41.0001, -40.0, speed: 6, at: 590))),
      (600, .location(sample(41.0, -40.0, speed: 0, at: 600))),
    ]
    if let pedometer { events.append((604, .pedometerAvailability(available: pedometer))) }
    return events
  }

  func testStepsAfterTheStopWriteOlasiPark() {
    let (waiting, asked) = run(drive() + [(1500, .tick)])
    XCTAssertEqual(waiting.name, "DRIVING")
    XCTAssertEqual(asked.last, .queryStopSteps(since: at(590)))
    XCTAssertFalse(hasEndTrip(asked))
    // Not asked twice while waiting.
    XCTAssertEqual(reducer.reduce(waiting, .tick, now: at(1515)).1, [])

    let (state, effects) = reducer.reduce(waiting, .stopSteps(since: at(590), count: 10), now: at(1501))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(effects, [
      .stopGPS, .endTrip(status: .uncertain, endedAt: at(600)), .saveParking(point), .setGeofence(center: stop, radius: 150),
    ])
  }

  func testWithoutEnoughStepsThereIsNoPark() {
    let ended: [Effect] = [.stopGPS, .endTrip(status: .uncertain, endedAt: at(600))]
    let waiting = run(drive() + [(1500, .tick)]).0
    for count in [9, 0, nil] {
      let (state, effects) = reducer.reduce(waiting, .stopSteps(since: at(590), count: count), now: at(1501))
      XCTAssertEqual(state, .idle)
      XCTAssertEqual(effects, ended)
    }
    // No answer: the wait is bounded.
    let (state, effects) = reducer.reduce(waiting, .tick, now: at(1530))
    XCTAssertEqual(state, .idle)
    XCTAssertEqual(effects, ended)
  }

  func testNotAskedWithoutPedometerOrWithCarLink() {
    for pedometer in [false, nil] {
      let (state, effects) = run(drive(pedometer: pedometer) + [(1500, .tick)])
      XCTAssertEqual(state, .idle)
      XCTAssertTrue(parks(effects).isEmpty)
      XCTAssertEqual(effects.last, .endTrip(status: .uncertain, endedAt: at(600)))
    }
    let (linked, effects) = run(driveToStop() + [(604, .pedometerAvailability(available: true)), (1500, .tick)])
    // `driveToStop` slows down to 2 m/s at t+598.
    XCTAssertEqual(linked, .parked(ParkPoint(location: stop, confidence: .low, parkedAt: at(598))))
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(598))))
  }

  /// The car drives on while the answer is on its way: it belongs to the old stop.
  func testAnswerOfAnEarlierStopIsIgnored() {
    let moving = run(drive() + [(1500, .tick), (1501, .location(sample(41.001, -40.0, speed: 9, at: 1501)))]).0
    let (state, effects) = reducer.reduce(moving, .stopSteps(since: at(590), count: 50), now: at(1502))
    XCTAssertEqual(state, moving)
    XCTAssertEqual(effects, [])
    // The next stop is asked for again.
    XCTAssertEqual(reducer.reduce(moving, .tick, now: at(2401)).1, [.queryStopSteps(since: at(1501))])
  }

  /// Walking reported only after the MAYBE_PARKED timeout: no step session could run, ask too.
  func testWalkingReportedAfterTheTimeoutAsksForSteps() {
    let (waiting, asked) = run(drive() + [(1300, .motion(.walking, startedAt: at(605)))])
    XCTAssertEqual(waiting.name, "DRIVING")
    XCTAssertEqual(asked.last, .queryStopSteps(since: at(590)))
    XCTAssertEqual(reducer.reduce(waiting, .stopSteps(since: at(590), count: 200), now: at(1301)).0, .parked(point))
    XCTAssertEqual(reducer.reduce(waiting, .stopSteps(since: at(590), count: 3), now: at(1301)).0, .idle)
    XCTAssertEqual(reducer.reduce(waiting, .tick, now: at(1330)).0, .idle, "the wait is bounded here as well")
  }

  /// Out at once, no fix of the standing car: where the user stands still later is not the car.
  func testPlaceWalkedToIsNotThePark() {
    let last = sample(41.0001, -40.0, speed: 6, at: 590)
    var events: [(TimeInterval, DetectionEvent)] = [
      (0, .wake(.significantLocationChange)),
      (10, .location(sample(41.01, -39.99, speed: 12, at: 10))),
      (590, .location(last)),
      (593, .location(sample(41.00005, -40.0, speed: 1.5, at: 593))),
      (604, .pedometerAvailability(available: true)),
    ]
    for i in 1...11 {
      let s = 600 + Double(i) * 20
      events.append((s, .location(sample(41.0 - Double(i) * 0.00023, -40.0, speed: 1.3, at: s))))
    }
    events.append((830, .location(sample(41.0 - 11.5 * 0.00023, -40.0, speed: 0.2, at: 830, accuracy: 10))))
    let (waiting, asked) = run(events + [(1500, .tick)])
    XCTAssertEqual(asked.last, .queryStopSteps(since: at(590)))
    let (state, effects) = reducer.reduce(waiting, .stopSteps(since: at(590), count: 300), now: at(1501))
    XCTAssertEqual(state, .parked(ParkPoint(location: last, confidence: .low, parkedAt: at(590))))
    XCTAssertTrue(effects.contains(.endTrip(status: .uncertain, endedAt: at(593))))
  }

  /// GPS was poor just before the stop and good right after it: the standing car's own fix counts.
  func testGoodFixRightAfterTheStopWins() {
    let parked = sample(41.0, -40.0, speed: 0, at: 605)
    func waiting(lastGood: TimeInterval, stopFix: Bool) -> DetectionState {
      var events: [(TimeInterval, DetectionEvent)] = [
        (0, .wake(.significantLocationChange)),
        (lastGood, .location(sample(41.002, -40.0, speed: 12, at: lastGood))),
        (589, .location(sample(41.0006, -40.0, speed: 8, at: 589, accuracy: 35))),
        (590, .location(sample(41.0005, -40.0, speed: 8, at: 590, accuracy: 35))),
        (600, .location(sample(41.0, -40.0, speed: 0, at: 600, accuracy: 30))),
        (604, .pedometerAvailability(available: true)),
      ]
      if stopFix { events.append((605, .location(parked))) }
      // Later fixes push the ones from the stop out of the buffer.
      events.append((700, .location(sample(41.0, -40.0, speed: -1, at: 700, accuracy: 60))))
      return run(events + [(1500, .tick)]).0
    }
    func answer(_ state: DetectionState) -> DetectionState {
      reducer.reduce(state, .stopSteps(since: at(590), count: 50), now: at(1501)).0
    }
    let point = ParkPoint(location: parked, confidence: .low, parkedAt: at(605))
    XCTAssertEqual(answer(waiting(lastGood: 585, stopFix: true)), .parked(point))
    XCTAssertEqual(answer(waiting(lastGood: 100, stopFix: true)), .parked(point))
    // The only known fix is minutes older than the stop: no park.
    XCTAssertEqual(answer(waiting(lastGood: 100, stopFix: false)), .idle)
  }

  /// Indoor car park: the last fix is from the entrance, then GPS is gone.
  func testIndoorCarParkParksAtTheLastFix() {
    let entrance = sample(41.0, -40.0, speed: 3, at: 590)
    let waiting = run([
      (0, .wake(.significantLocationChange)),
      (10, .location(sample(41.01, -39.99, speed: 12, at: 10))),
      (590, .location(entrance)),
      degraded(595),
      (604, .pedometerAvailability(available: true)),
      (1500, .tick),
    ]).0
    XCTAssertEqual(
      reducer.reduce(waiting, .stopSteps(since: at(590), count: 30), now: at(1501)).0,
      .parked(ParkPoint(location: entrance, confidence: .low, parkedAt: at(590))))
  }

  /// One noisy fast fix indoors is no drive: the steps still count from the real stop, and the
  /// park stays at the car.
  func testLoneNoisyFastFixIsNoMovement() {
    let (waiting, asked) = run(drive() + [
      (700, .location(sample(41.001, -40.0, speed: 3, at: 700, accuracy: 60))),
      (900, .location(sample(41.001, -40.0, speed: 6, at: 900, accuracy: 60))),
      (1500, .tick),
    ])
    XCTAssertEqual(asked.last, .queryStopSteps(since: at(590)))
    XCTAssertEqual(reducer.reduce(waiting, .stopSteps(since: at(590), count: 200), now: at(1501)).0, .parked(point))
  }

  /// While the stop is being judged: the park is still confirmed, at the car.
  func testLoneNoisyFastFixKeepsTheStopCheck() {
    let (state, _) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.0002, -40.0, speed: 6, at: 620, accuracy: 60))),
      (680, .location(sample(41.0006, -40.0, speed: 1, at: 680))),
    ])
    guard case let .parked(park) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(park.location, stop)
  }

  /// Between the standstill and a late walking start: the park point is the car, not the walker.
  func testLoneNoisyFastFixDoesNotHideTheStandstill() {
    let (state, _) = run(driveToStop() + [
      (603, .location(sample(41.0, -40.0, speed: 6, at: 603, accuracy: 60))),
      (604, .location(sample(41.0002, -40.0, speed: 1.2, at: 604))),
      (606, .motion(.walking)),
      (680, .location(sample(41.0006, -40.0, speed: 1, at: 680))),
    ])
    guard case let .parked(park) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(park.location, stop)
  }

  /// The drive before the stop does not back a noisy fix after it.
  func testStandstillSeparatesANoisyFixFromTheDrive() {
    let events: [(TimeInterval, DetectionEvent)] = [
      (0, .wake(.significantLocationChange)),
      (10, .location(sample(41.01, -39.99, speed: 12, at: 10))),
      (595, .location(sample(41.0001, -40.0, speed: 6, at: 595))),
      (600, .location(sample(41.0, -40.0, speed: 0, at: 600))),
      (603, .location(sample(41.0, -40.0, speed: 6, at: 603, accuracy: 60))),
    ]
    guard case let .driving(trip) = run(events).0 else { return XCTFail("not driving") }
    XCTAssertEqual(trip.lastMovingAt, at(595))
    XCTAssertEqual(trip.lastStopFix, stop)

    let (state, _) = run(events + [
      (604, .location(sample(41.0002, -40.0, speed: 1.2, at: 604))),
      (606, .motion(.walking)),
      (680, .location(sample(41.0006, -40.0, speed: 1, at: 680))),
    ])
    guard case let .parked(park) = state else { return XCTFail("got \(state.name)") }
    XCTAssertEqual(park.location, stop)
  }

  /// Leaving after a short stop with a poor first fix: no "GPS'siz park" that would stop the
  /// GPS; the second fast fix resumes the trip and the next good one splits it.
  func testNoisyFirstFixOfADepartureIsNoWeakGps() {
    let stopped = driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)),
      (840, .location(sample(41.0001, -40.0, speed: 6, at: 840, accuracy: 40))),
    ]
    XCTAssertEqual(run(stopped).0.name, "MAYBE_PARKED")
    let resumed = stopped + [(841, .location(sample(41.0002, -40.0, speed: 7, at: 841, accuracy: 40)))]
    guard case let .driving(trip) = run(resumed).0 else { return XCTFail("not driving") }
    XCTAssertEqual(trip.pendingStop, PendingStop(candidate: stop, walkingSince: at(605), endedAt: at(841)))
    let (_, effects) = run(resumed + [(850, .location(sample(41.002, -40.0, speed: 10, at: 850)))])
    XCTAssertEqual(tripStarts(effects), [t0, at(841)])
    XCTAssertFalse(effects.contains(.stopGPS))
  }

  /// Same with the link back and GPS silent since the stop: the 6 min stop still splits.
  func testNoisyFirstFixWithTheLinkBackStillSplits() {
    let (_, effects) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, -40.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)),
      (950, .carLink(connected: true)),
      (965, .location(sample(41.0001, -40.0, speed: 6, at: 965, accuracy: 35))),
      (966, .location(sample(41.0002, -40.0, speed: 7, at: 966))),
    ])
    XCTAssertEqual(tripStarts(effects), [t0, at(966)])
  }

  /// Under 3 min, no link, 40 s walked: one trip, no park.
  func testNoisyFirstFixAfterAVeryShortStopStaysSameTrip() {
    let (state, effects) = run(driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (645, .motion(.stationary)),
      (725, .location(sample(41.0001, -40.0, speed: 6, at: 725, accuracy: 35))),
      (726, .location(sample(41.0002, -40.0, speed: 7, at: 726))),
    ])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(tripStarts(effects), [t0])
    XCTAssertFalse(hasEndTrip(effects))
  }

  /// The same noisy fix twice is still one fix; a fix without speed in between does not matter.
  func testWhatBacksANoisyFastFix() {
    let first = sample(41.001, -40.0, speed: 6, at: 700, accuracy: 60)
    let unknown = sample(41.001, -40.0, speed: -1, at: 701, accuracy: 60)
    let second = sample(41.0011, -40.0, speed: 6, at: 702, accuracy: 60)
    let cases: [([LocationSample], TimeInterval)] = [([first, first], 590), ([first, unknown, second], 702)]
    for (fixes, movedAt) in cases {
      let events = fixes.map { ($0.timestamp.timeIntervalSince(t0), DetectionEvent.location($0)) }
      guard case let .driving(trip) = run(drive() + events).0 else { return XCTFail("not driving") }
      XCTAssertEqual(trip.lastMovingAt, at(movedAt))
    }
  }

  /// Poor GPS in a real drive: two fast fixes in a row are movement, so is a single good one.
  func testRepeatedNoisyOrGoodFastFixIsMovement() {
    let repeated: [(TimeInterval, DetectionEvent)] = [
      (700, .location(sample(41.001, -40.0, speed: 6, at: 700, accuracy: 60))),
      (710, .location(sample(41.002, -40.0, speed: 6, at: 710, accuracy: 60))),
    ]
    let good: [(TimeInterval, DetectionEvent)] = [(710, .location(sample(41.002, -40.0, speed: 3, at: 710)))]
    for events in [repeated, good] {
      guard case let .driving(trip) = run(drive() + events).0 else { return XCTFail("not driving") }
      XCTAssertEqual(trip.lastMovingAt, at(710))
      XCTAssertNil(trip.stoppedAt)
    }
    // Too far apart to back each other.
    let apart = [repeated[0], (711, DetectionEvent.location(sample(41.002, -40.0, speed: 6, at: 711, accuracy: 60)))]
    guard case let .driving(trip) = run(drive() + apart).0 else { return XCTFail("not driving") }
    XCTAssertEqual(trip.lastMovingAt, at(590))
  }

  /// A jam shorter than the timeout asks nothing.
  func testShortJamAsksNothing() {
    let (state, effects) = run(drive() + [(1480, .tick), (1490, .location(sample(41.001, -40.0, speed: 9, at: 1490)))])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(effects.filter { $0 == .queryStopSteps(since: at(590)) }, [])
    XCTAssertFalse(hasEndTrip(effects))
  }

  /// Walking, then a false automotive report: back in DRIVING, the steps still decide.
  func testAsksAfterAFalseAutomotiveReport() {
    let (waiting, asked) = run(drive() + [
      (606, .motion(.walking, startedAt: at(605))), (620, .motion(.automotive)), (1500, .tick),
    ])
    XCTAssertEqual(asked.last, .queryStopSteps(since: at(590)))
    XCTAssertEqual(reducer.reduce(waiting, .stopSteps(since: at(590), count: 40), now: at(1501)).0, .parked(point))
  }

  /// The car link appears while waiting: the trip follows the rules of a linked one.
  func testCarLinkWhileWaitingIgnoresTheAnswer() {
    let linked = run(drive() + [(1500, .tick), (1501, .carLink(connected: true))]).0
    let (state, effects) = reducer.reduce(linked, .stopSteps(since: at(590), count: 50), now: at(1502))
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(effects, [])
  }

  /// A resumed trip lost the answer with its process: not persisted, so it asks again.
  func testQueryIsNotPersisted() throws {
    let waiting = run(drive() + [(1500, .tick)]).0
    let decoded = try JSONDecoder().decode(DetectionState.self, from: JSONEncoder().encode(waiting))
    XCTAssertEqual(reducer.reduce(decoded, .tick, now: at(1510)).1, [.queryStopSteps(since: at(590))])
  }

  func testWireFormat() throws {
    for count in [42, nil] {
      let record = TraceRecord(time: t0, event: .stopSteps(since: at(-900), count: count))
      XCTAssertEqual(try TraceFormat.decodeLines(TraceFormat.encodeLine(record)), [record])
    }
  }
}

// MARK: - Trace fixtures

final class StopScenarioTraceTests: XCTestCase {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

  /// <repo>/fixtures/traces, resolved from this file:
  /// <repo>/modules/carcrumb-detection/ios/Tests/StopRulesTests.swift
  static let tracesDir: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url.appendingPathComponent("fixtures/traces", isDirectory: true)
  }()

  func replay(_ name: String) throws -> TraceReplayer.Result {
    TraceReplayer().replay(try TraceFormat.decodeLines(Data(contentsOf: Self.tracesDir.appendingPathComponent(name))))
  }

  func parkings(_ fx: [Effect]) -> [ParkPoint] {
    fx.compactMap { if case let .saveParking(p) = $0 { return p } else { return nil } }
  }

  /// `locationSignal` wire format (sensor trace) round-trips.
  func testLocationSignalWireFormat() throws {
    let line = try TraceFormat.encodeLine(TraceRecord(time: t0, event: .locationSignal(degraded: true)))
    XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(#""degraded":true"#))
    XCTAssertEqual(try TraceFormat.decodeLines(line), [TraceRecord(time: t0, event: .locationSignal(degraded: true))])
  }

  /// Home → work, indoor car park: GPS lost at the entrance (still rolling, liveUpdates reports
  /// "location unavailable"), walking from t+700 (reported every 10 s), park at t+730 (30 s
  /// walking) instead of the 10 min timeout. Low, geofence moved.
  func testIndoorCarParkWalkParksAfter30s() throws {
    let result = try replay("synthetic_indoor_car_park_walk.jsonl")
    let entrance = LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 6, speed: 3, timestamp: at(600))
    let point = ParkPoint(location: entrance, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(result.finalState, .parked(point))
    XCTAssertEqual(result.transitions.map(\.to), ["MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "PARKED"])
    XCTAssertEqual(result.transitions.last?.at, at(730))
    XCTAssertEqual(result.effects, [
      .startGPS,
      .beginTrip(startedAt: t0),
      .startAltimeter(since: at(700)),
      .stopAltimeter,
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: at(730)),
      .saveParking(point),
      .setGeofence(center: entrance, radius: 150),
    ])
  }

  /// Elevator after parking: 12 s of walking, then a 2.8 m drop at t+722 that is still there at
  /// t+733 (≥ 10 s) → park at that reading.
  func testElevatorFloorChangeParks() throws {
    let result = try replay("synthetic_garage_elevator_floor_change.jsonl")
    XCTAssertEqual(result.finalState.name, "PARKED")
    XCTAssertEqual(result.transitions.last?.at, at(733))
    XCTAssertEqual(result.transitions.last?.eventType, "altitude")
    XCTAssertTrue(result.effects.contains(.endTrip(status: .confirmed, endedAt: at(733))))
    XCTAssertEqual(parkings(result.effects).map(\.confidence), [.low])
  }

  /// Work → market → home without car link (wireless CarPlay adapter seen as speaker): good
  /// fixes walking from the car (last at t+640), then indoor fixes too poor for the distance
  /// rule (t+660, 35 m). Sliding window (21 Dec 2026): GPS is weak from t+670 and the 46 s of
  /// walking since t+604 confirm at the next event (t+682): "Olası park" (low, wake-only geofence).
  /// The drive home is a new trip from the automotive report (t+1085). The pedometer is
  /// available and counts steps on both stops ("Adım şartı" met).
  func testMarketStopParksWhenGPSTurnsWeak() throws {
    let result = try replay("synthetic_market_short_stop_no_carlink.jsonl")
    let market = ParkPoint(
      location: LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(600)),
      confidence: .low, parkedAt: at(600))
    let home = ParkPoint(
      location: LocationSample(latitude: 41.06, longitude: -39.94, accuracy: 5, speed: 0, timestamp: at(1700)),
      confidence: .low, parkedAt: at(1700))
    XCTAssertEqual(result.transitions.map(\.to),
                   ["MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "PARKED", "MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "PARKED"])
    XCTAssertEqual(result.transitions[3].at, at(682))
    XCTAssertEqual(result.effects.filter { !$0.isAltimeter }, [
      .startGPS,
      .beginTrip(startedAt: t0),
      .stopGPS,
      .endTrip(status: .uncertain, endedAt: at(682)),
      .saveParking(market),
      .setGeofence(center: market.location, radius: 150),
      .startGPS,
      // The market "Olası park" (low) is ~170 m from the confirming fix: the drive home
      // starts there ("Başlangıç noktası", 1 km limit for a low park).
      .beginTrip(startedAt: at(1085), startPoint: LocationSample(
        latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(1085))),
      .stopGPS,
      .endTrip(status: .uncertain, endedAt: at(1760)),
      .saveParking(home),
      .setGeofence(center: home.location, radius: 150),
    ], "each 'Olası park' takes the wake-only geofence (22 Dec 2026)")
    XCTAssertEqual(result.finalState, .parked(home))
  }

  /// Market, 11 min, no car link, GPS good enough near the car (no weak evidence), 90 s of
  /// walking: the timeout safety net writes an "Olası park" at t+1204 (trip ends at the walking
  /// start t+604, wake-only geofence); the drive away is a new trip. 95 steps counted ("Adım şartı").
  func testMarket11MinUnlinkedSafetyNetPark() throws {
    let result = try replay("synthetic_market_11min_no_carlink.jsonl")
    let market = ParkPoint(
      location: LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(600)),
      confidence: .low, parkedAt: at(600))
    XCTAssertEqual(result.transitions.map(\.to),
                   ["MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "PARKED", "MAYBE_DRIVING", "DRIVING"])
    XCTAssertEqual(result.transitions[3].at, at(1204))
    XCTAssertEqual(result.effects.filter { !$0.isAltimeter }, [
      .startGPS,
      .beginTrip(startedAt: t0),
      .stopGPS,
      .endTrip(status: .uncertain, endedAt: at(604)),
      .saveParking(market),
      .setGeofence(center: market.location, radius: 150),
      .startGPS,
      .beginTrip(startedAt: at(1262), startPoint: LocationSample(
        latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(1262))),
    ])
  }

  /// `steps` wire format (sensor trace) round-trips.
  func testStepsWireFormat() throws {
    let line = try TraceFormat.encodeLine(TraceRecord(time: t0, event: .steps(count: 14)))
    XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(#""count":14"#))
    XCTAssertEqual(try TraceFormat.decodeLines(line), [TraceRecord(time: t0, event: .steps(count: 14))])
  }

  /// Fuel stop with car link, 4 min (t+310 walking → t+545 automotive), ~2.5 min walking: the
  /// trip splits at the walking start with a high park at the pump; the next trip begins at
  /// the automotive start and ends with its own park.
  func testFuelStop4MinSplitsTrip() throws {
    let result = try replay("synthetic_fuel_stop_4min_split.jsonl")
    let pump = ParkPoint(
      location: LocationSample(latitude: 41.005, longitude: -39.995, accuracy: 5, speed: 0, timestamp: at(300)),
      confidence: .high, parkedAt: at(300))
    let home = ParkPoint(
      location: LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(900)),
      confidence: .high, parkedAt: at(900))
    XCTAssertEqual(result.transitions.map(\.to),
                   ["MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "DRIVING", "MAYBE_PARKED", "PARKED"])
    XCTAssertEqual(result.effects.filter { !$0.isAltimeter }, [
      .startGPS,
      .beginTrip(startedAt: t0),
      .endTrip(status: .confirmed, endedAt: at(310)),
      .saveParking(pump),
      .setGeofence(center: pump.location, radius: 150),
      .beginTrip(startedAt: at(545), startPoint: LocationSample(
        latitude: 41.005, longitude: -39.995, accuracy: 5, speed: 0, timestamp: at(545))),
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: at(960)),
      .saveParking(home),
      .setGeofence(center: home.location, radius: 150),
    ])
    XCTAssertEqual(result.finalState, .parked(home))
  }
}
