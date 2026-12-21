import XCTest
@testable import CarCrumbDetection

// "GPS'siz park" and "Kısa durak" (docs/DECISIONS.md, 21 Dec 2026), plus the altimeter
// effects. Runs only on macOS CI (`swift test`). Synthetic inputs; trace fixtures at the end.

/// Shared helpers: same drive as DetectionReducerTests (stop at 41.0 / 29.0 at t+600).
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
    fx.compactMap { if case let .beginTrip(d) = $0 { return d } else { return nil } }
  }

  func hasGeofence(_ fx: [Effect]) -> Bool {
    fx.contains { if case .setGeofence = $0 { return true } else { return false } }
  }

  /// Car stop point of `driveToStop`: good standstill fix (would be a high park).
  var stop: LocationSample { sample(41.0, 29.0, speed: 0, at: 600) }

  /// Drive with car link until a stop at (41.0, 29.0) at t+600; engine off (link drops) at `drop`.
  /// `linked: false`: no car link at all (bus / taxi / unknown car).
  func driveToStop(linkDropsAt drop: TimeInterval? = 602, linked: Bool = true) -> [(TimeInterval, DetectionEvent)] {
    var events: [(TimeInterval, DetectionEvent)] = [(0, .wake(.significantLocationChange))]
    if linked { events.append((1, .carLink(connected: true))) }
    events += [
      (10, .location(sample(41.01, 29.01, speed: 12, at: 10))),
      (598, .location(sample(41.0, 29.0001, speed: 2, at: 598))),
      (600, .location(sample(41.0, 29.0, speed: 0, at: 600))),
    ]
    if linked, let drop { events.append((drop, .carLink(connected: false))) }
    return events
  }
}

// MARK: - GPS'siz park

final class GPSWeakParkTests: StopRulesTestCase {
  /// Indoor car park (home → work in the field): no fix after the walking start, 30 s of walking
  /// → low park right away instead of the 10 min timeout. The good standstill stop fix is still
  /// the park point, but the confidence is low on this path.
  func testIndoorCarParkWalking30sParksLowQuickly() {
    let events = driveToStop() + [
      (606, .motion(.walking, startedAt: at(604))),
      (620, .tick), // 16 s walked
    ]
    let (before, _) = run(events)
    XCTAssertEqual(before.name, "MAYBE_PARKED")

    let (state, effects) = run(events + [(634, .tick)]) // 30 s walked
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
      (605, .motion(.walking)),
      (626, .motion(.stationary, startedAt: at(625))), // 20 s
      (660, .motion(.walking, startedAt: at(658))),
      (665, .tick), // 20 + 7
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED")
    XCTAssertEqual(run(events + [(670, .tick)]).0.name, "PARKED", "20 + 12 s ≥ 30 s")
  }

  /// Elevator: hardly any walking, but a floor change of ≥ 2.5 m (first reading = baseline).
  func testFloorChangeConfirms() {
    let events = driveToStop() + [
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 10.0)), // baseline (absolute value is meaningless)
      (615, .motion(.stationary)), // 10 s walked, then the elevator
      (625, .altitude(relativeMeters: 8.8)),
    ]
    XCTAssertEqual(run(events).0.name, "MAYBE_PARKED", "1.2 m is not a floor")
    let (state, effects) = run(events + [(640, .altitude(relativeMeters: 7.4))])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertEqual(parks(effects).map(\.confidence), [.low])
    XCTAssertTrue(effects.contains(.endTrip(status: .confirmed, endedAt: at(640))))
  }

  /// With weak GPS and nothing confirming, the timeout is 5 min instead of 10.
  func testWeakGPSTimeoutIsFiveMinutes() {
    let events = driveToStop() + [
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

  /// GPS good (a good fix with known speed after the walking start): the old rule is unchanged,
  /// walking 30 s near the car does not confirm and the timeout stays 10 min.
  func testGoodGPSKeepsDistanceRule() {
    let (state, _) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))), // ~6 m from the car
      (700, .tick), // 95 s walked
      (905, .tick), // weak-GPS timeout would have fired
    ])
    XCTAssertEqual(state.name, "MAYBE_PARKED")
  }

  /// A fix with bad accuracy or unknown speed does not make GPS "good".
  func testPoorOrSpeedlessFixesKeepGPSWeak() {
    let (state, _) = run(driveToStop() + [
      (605, .motion(.walking)),
      (615, .location(sample(41.0001, 29.0, speed: 1, at: 615, accuracy: 65))),
      (625, .location(sample(41.0001, 29.0, speed: -1, at: 625, accuracy: 8))),
      (636, .tick),
    ])
    XCTAssertEqual(state.name, "PARKED")
  }

  /// Car link still connected (CarPlay on): neither walking nor a floor change confirms.
  func testCarLinkConnectedBlocksWeakGPSPark() {
    let (state, effects) = run(driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (606, .altitude(relativeMeters: 0)),
      (640, .altitude(relativeMeters: 3.5)),
      (700, .tick),
    ])
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertTrue(parks(effects).isEmpty)
  }

  /// No car link at all: "Bağlantısız park" — uncertain trip, low park, no geofence.
  func testUnlinkedTripWeakGPSWritesLowUnlinkedParkWithoutGeofence() {
    let (state, effects) = run(driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (640, .tick),
    ])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(state, .parked(point))
    XCTAssertEqual(Array(effects.suffix(4)), [
      .stopAltimeter, .stopGPS, .endTrip(status: .uncertain, endedAt: at(640)), .saveParking(point),
    ])
    XCTAssertFalse(hasGeofence(effects))
  }

  /// A late walking report (start 46 s ago, no fix since): confirmed in the same reduction,
  /// so the altimeter is never started nor stopped.
  func testLateWalkingWithWeakGPSConfirmsOnEntryWithoutAltimeter() {
    let (state, effects) = run(driveToStop() + [(650, .motion(.walking, startedAt: at(604)))])
    XCTAssertEqual(state.name, "PARKED")
    XCTAssertFalse(effects.contains { $0.isAltimeter })
    XCTAssertEqual(parks(effects).map(\.confidence), [.low])
  }

  /// A MAYBE_PARKED state saved by an older build (no stopEvidence) still follows the rule.
  func testStateWithoutStopEvidenceStartsCollecting() {
    let trip = Trip(startedAt: t0, hadCarLink: true, buffer: [stop], carLinkConnected: false,
                    lastMovingAt: at(598), stoppedAt: at(598), lastStopFix: stop, lastActivity: .walking)
    let old = DetectionState.maybeParked(trip: trip, candidate: stop, walkingSince: at(605))
    XCTAssertEqual(reducer.reduce(old, .tick, now: at(620)).0.name, "MAYBE_PARKED")
    XCTAssertEqual(reducer.reduce(old, .tick, now: at(640)).0.name, "PARKED")
  }
}

// MARK: - Altimeter effects

final class AltimeterEffectTests: StopRulesTestCase {
  func testStartOnEnterStopOnEveryExit() {
    let (mp, enter) = run(driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))), // GPS good: stays
    ])
    XCTAssertEqual(mp.name, "MAYBE_PARKED")
    XCTAssertEqual(enter.filter(\.isAltimeter), [.startAltimeter])
    XCTAssertEqual(enter.last, .startAltimeter, "appended after the entering reduction's effects")

    // Back to DRIVING (automotive), by a fast fix, by a park, by a timeout: stopAltimeter first.
    let exits: [(TimeInterval, DetectionEvent)] = [
      (630, .motion(.automotive)),
      (630, .location(sample(41.001, 29.0, speed: 9, at: 630))),
      (630, .location(sample(41.0005, 29.0, speed: 1.2, at: 630))),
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
}

// MARK: - Kısa durak

final class ShortStopTests: StopRulesTestCase {
  /// Stop with walking (good GPS, too close to confirm), back in the car, link reconnects.
  func stopWithWalking(walkUntil: TimeInterval = 700) -> [(TimeInterval, DetectionEvent)] {
    driveToStop() + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))),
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

    let resume = sample(41.01, 29.01, speed: 10, at: 870)
    let (state, fx) = reducer.reduce(back, .location(resume), now: at(870))
    let point = ParkPoint(location: stop, confidence: .high, parkedAt: at(600))
    XCTAssertEqual(fx, [
      .endTrip(status: .confirmed, endedAt: at(605)),
      .saveParking(point),
      .setGeofence(center: stop, radius: 150),
      .beginTrip(startedAt: at(845)),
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
  }

  /// The fast fix arrives while still MAYBE_PARKED (no automotive report): split at that fix.
  func testShortStopSplitsTripDirectlyFromMaybeParked() {
    let (state, fx) = run(stopWithWalking() + [(870, .location(sample(41.01, 29.01, speed: 10, at: 870)))])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(Array(fx.suffix(5)), [
      .stopAltimeter,
      .endTrip(status: .confirmed, endedAt: at(605)),
      .saveParking(ParkPoint(location: stop, confidence: .high, parkedAt: at(600))),
      .setGeofence(center: stop, radius: 150),
      .beginTrip(startedAt: at(870)),
    ])
    XCTAssertEqual(tripStarts(fx), [t0, at(870)])
  }

  /// Under 3 min: back to the same trip (traffic / quick stop).
  func testShortTrafficStopStaysSameTrip() {
    let (state, fx) = run(driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)), // false walking in traffic
      (700, .motion(.automotive)),
      (710, .location(sample(41.01, 29.01, speed: 10, at: 710))),
    ])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(tripStarts(fx), [t0])
    XCTAssertFalse(fx.contains { $0.isEndTrip })
  }

  /// A long stop with little walking (15 s): same trip.
  func testLongStopWithoutEnoughWalkingStaysSameTrip() {
    let (state, fx) = run(driveToStop() + [
      (606, .motion(.walking, startedAt: at(605))),
      (610, .location(sample(41.00003, 29.0, speed: 0.6, at: 610))),
      (620, .motion(.stationary, startedAt: at(620))),
      (900, .motion(.automotive)),
      (910, .location(sample(41.01, 29.01, speed: 10, at: 910))),
    ])
    XCTAssertEqual(state.name, "DRIVING")
    XCTAssertEqual(tripStarts(fx), [t0])
    XCTAssertTrue(parks(fx).isEmpty)
  }

  /// No car link: the first part is uncertain with a low unlinked park and no geofence;
  /// the next trip starts without a car link too.
  func testUnlinkedShortStopWritesOlasiParkWithoutGeofence() {
    let (state, fx) = run(driveToStop(linked: false) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)),
      (850, .motion(.automotive)),
      (870, .location(sample(41.01, 29.01, speed: 10, at: 870))),
    ])
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: at(600))
    XCTAssertEqual(Array(fx.suffix(3)), [
      .endTrip(status: .uncertain, endedAt: at(605)),
      .saveParking(point),
      .beginTrip(startedAt: at(850)),
    ])
    XCTAssertFalse(hasGeofence(fx))
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertFalse(trip.hadCarLink)
  }

  /// Walking out again after a qualified stop replaces it (new MAYBE_PARKED, no pending split).
  func testNewWalkingClearsPendingStop() {
    let (state, _) = run(stopWithWalking() + [
      (850, .motion(.automotive)),
      (860, .carLink(connected: false)),
      (870, .motion(.walking)),
    ])
    guard case let .maybeParked(trip, _, walkingSince) = state else { return XCTFail("got \(state.name)") }
    XCTAssertNil(trip.pendingStop)
    XCTAssertEqual(walkingSince, at(870))
  }

  /// Car link connected during the whole stop (never dropped since the walking start): the
  /// user stayed with the running car, so a long stop with walking is still one trip, by both
  /// the automotive path and the direct path.
  func testLinkConnectedWholeStopStaysOneTrip() {
    let stop: [(TimeInterval, DetectionEvent)] = driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))),
      (700, .motion(.stationary)), // 95 s walked, 4+ min stop
    ]
    let viaAutomotive = run(stop + [
      (850, .motion(.automotive)),
      (870, .location(sample(41.01, 29.01, speed: 10, at: 870))),
    ])
    let direct = run(stop + [(870, .location(sample(41.01, 29.01, speed: 10, at: 870)))])
    for (state, fx) in [viaAutomotive, direct] {
      XCTAssertEqual(state.name, "DRIVING")
      XCTAssertEqual(tripStarts(fx), [t0], "no split")
      XCTAssertFalse(fx.contains { $0.isEndTrip })
      XCTAssertTrue(parks(fx).isEmpty)
    }
  }

  /// Link connected at the walking start, dropped during the stop, reconnected before driving
  /// off: split, by both paths.
  func testLinkDroppedThenReconnectedDuringStopSplits() {
    let stop: [(TimeInterval, DetectionEvent)] = driveToStop(linkDropsAt: nil) + [
      (605, .motion(.walking)),
      (620, .location(sample(41.00005, 29.0, speed: 0.9, at: 620))),
      (640, .carLink(connected: false)),
      (700, .motion(.stationary)),
      (840, .carLink(connected: true)),
    ]
    let viaAutomotive = run(stop + [
      (850, .motion(.automotive, startedAt: at(845))),
      (870, .location(sample(41.01, 29.01, speed: 10, at: 870))),
    ])
    XCTAssertEqual(tripStarts(viaAutomotive.1), [t0, at(845)])
    let direct = run(stop + [(870, .location(sample(41.01, 29.01, speed: 10, at: 870)))])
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
      (860, .location(sample(41.0002, 29.0, speed: 3, at: 860))),
    ])
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertNotNil(trip.pendingStop)
    XCTAssertEqual(tripStarts(fx), [t0])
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

  /// Home → work, indoor car park: GPS lost at the entrance (still rolling), walking from t+700,
  /// park at t+730 (30 s walking) instead of the 10 min timeout. Low, geofence moved.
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
      .startAltimeter,
      .stopAltimeter,
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: at(730)),
      .saveParking(point),
      .setGeofence(center: entrance, radius: 150),
    ])
  }

  /// Elevator after parking: 12 s of walking, then a 2.8 m drop → park at the altitude reading.
  func testElevatorFloorChangeParks() throws {
    let result = try replay("synthetic_garage_elevator_floor_change.jsonl")
    XCTAssertEqual(result.finalState.name, "PARKED")
    XCTAssertEqual(result.transitions.last?.at, at(722))
    XCTAssertEqual(result.transitions.last?.eventType, "altitude")
    XCTAssertTrue(result.effects.contains(.endTrip(status: .confirmed, endedAt: at(722))))
    let parks = result.effects.compactMap { if case let .saveParking(p) = $0 { return p } else { return nil } }
    XCTAssertEqual(parks.map(\.confidence), [.low])
  }

  /// Work → market → home without car link (wireless CarPlay adapter seen as speaker): ~8 min in
  /// the market with indoor GPS too poor for the distance rule. When the car moves again the
  /// trip splits at the walking start; the market park is an "Olası park" (low, no geofence).
  func testMarketStopSplitsTripWithoutCarLink() throws {
    let result = try replay("synthetic_market_short_stop_no_carlink.jsonl")
    let market = ParkPoint(
      location: LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(600)),
      confidence: .low, parkedAt: at(600))
    let home = ParkPoint(
      location: LocationSample(latitude: 41.06, longitude: -39.94, accuracy: 5, speed: 0, timestamp: at(1700)),
      confidence: .low, parkedAt: at(1700))
    XCTAssertEqual(result.transitions.map(\.to),
                   ["MAYBE_DRIVING", "DRIVING", "MAYBE_PARKED", "DRIVING", "MAYBE_PARKED", "PARKED"])
    XCTAssertEqual(result.effects.filter { !$0.isAltimeter }, [
      .startGPS,
      .beginTrip(startedAt: t0),
      .endTrip(status: .uncertain, endedAt: at(604)),
      .saveParking(market),
      .beginTrip(startedAt: at(1080)),
      .stopGPS,
      .endTrip(status: .uncertain, endedAt: at(1760)),
      .saveParking(home),
    ])
    XCTAssertFalse(result.effects.contains { if case .setGeofence = $0 { return true } else { return false } })
    XCTAssertEqual(result.finalState, .parked(home))
  }
}
