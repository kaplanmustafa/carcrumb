import XCTest
@testable import CarCrumbDetection

// "Otopark notu" written while the car is being parked (docs/DECISIONS.md): which park a waiting
// note goes to. Real reductions, then `PendingParkNoteRule`. Runs on macOS CI (`swift test`).
final class PendingParkNoteRuleTests: StopRulesTestCase {
  private struct Outcome {
    var state: DetectionState
    /// The note is still waiting.
    var waits = true
    /// The park that got the note.
    var park: ParkPoint?
    var parks: [ParkPoint] = []
  }

  /// Reduces `events` from `start` with a note written at `stop`, settled like the engine does.
  private func follow(
    from start: DetectionState, _ events: [(TimeInterval, DetectionEvent)]
  ) -> Outcome {
    var out = Outcome(state: start)
    for (s, event) in events {
      let (next, fx) = reducer.reduce(out.state, event, now: at(s))
      if out.waits, !PendingParkNoteRule.keepsNote(of: stop, to: next, effects: fx) {
        out.waits = false
      }
      if let park = parks(fx).first {
        out.parks.append(park)
        if out.waits { out.park = park }
        out.waits = false
      }
      out.state = next
    }
    return out
  }

  private var parking: DetectionState { run(driveToStop() + [(605, .motion(.walking))]).0 }

  /// 95 s of walking, back in the car after 4 min: a pending short stop in DRIVING.
  private let backInCar: [(TimeInterval, DetectionEvent)] = [
    (700, .motion(.stationary)), (850, .motion(.automotive)),
  ]

  private func fast(_ s: TimeInterval) -> (TimeInterval, DetectionEvent) {
    (s, .location(sample(41.01, -39.99, speed: 10, at: s)))
  }

  private func walkedAway(_ s: TimeInterval) -> (TimeInterval, DetectionEvent) {
    (s, .location(sample(41.001, -40.0, speed: 1.2, at: s)))
  }

  func testConfirmedParkGetsTheNote() {
    XCTAssertEqual(PendingParkNoteRule.place(of: parking), stop)
    let out = follow(from: parking, [(615, .tick), walkedAway(660)])
    XCTAssertEqual(out.state.name, "PARKED")
    XCTAssertEqual(out.park?.location, stop)
  }

  func testDriveGoesOnDropsTheNote() {
    for events in [[fast(650)], [(650, .motion(.automotive)), fast(660)]] as [[(TimeInterval, DetectionEvent)]] {
      let out = follow(from: parking, events)
      XCTAssertEqual(out.state.name, "DRIVING")
      XCTAssertFalse(out.waits)
    }
  }

  /// Core Motion says automotive although the car stands still, then the user walks on.
  func testFalseAutomotiveReportKeepsTheNote() {
    let back = follow(from: parking, [(650, .motion(.automotive))])
    XCTAssertEqual(back.state.name, "DRIVING")
    XCTAssertTrue(back.waits)
    let parked = follow(from: parking, [(650, .motion(.automotive)), (660, .motion(.walking)), walkedAway(720)])
    XCTAssertEqual(parked.state.name, "PARKED")
    XCTAssertEqual(parked.park?.location, stop)
  }

  /// CarPlay stays connected: the MAYBE_PARKED timeout goes back to DRIVING, the car never moved.
  func testTimeoutWithLinkConnectedKeepsTheNote() {
    let linked = run(driveToStop(linkDropsAt: nil) + [(605, .motion(.walking))]).0
    let back = follow(from: linked, [(1210, .tick)])
    XCTAssertEqual(back.state.name, "DRIVING")
    XCTAssertTrue(back.waits)
  }

  /// Known limit: driving on without any GPS fix looks like a false automotive report. The park
  /// is written at the old candidate too, so the note stays with it.
  func testDriveOnWithoutGPSCannotBeToldApart() {
    let start = run(driveToStop() + [degraded(603), (605, .motion(.walking))]).0
    let out = follow(from: start, [
      (620, .motion(.automotive)), (700, .motion(.walking)), (735, .motion(.walking)),
    ])
    XCTAssertEqual(out.state.name, "PARKED")
    XCTAssertEqual(out.park?.location, stop)
  }

  func testRelaunchAfterFalseAutomotiveDropsTheNote() {
    let back = follow(from: parking, [(650, .motion(.automotive))])
    XCTAssertTrue(back.waits)
    XCTAssertNil(PendingParkNoteRule.place(of: back.state))
  }

  func testAnotherPlaceDoesNotGetTheNote() {
    guard case let .maybeParked(trip, _, since) = parking else { return XCTFail("not MAYBE_PARKED") }
    func keeps(_ latitude: Double, saved: Bool) -> Bool {
      let there = sample(latitude, -40.0, speed: 0, at: 700)
      let point = ParkPoint(location: there, confidence: .low, parkedAt: at(700))
      return PendingParkNoteRule.keepsNote(
        of: stop, to: saved ? .parked(point) : .maybeParked(trip: trip, candidate: there, walkingSince: since),
        effects: saved ? [.endTrip(status: .confirmed, endedAt: at(700)), .saveParking(point)] : [])
    }
    for saved in [false, true] {
      XCTAssertTrue(keeps(41.0002, saved: saved), "22 m: the same place, another fix")
      XCTAssertFalse(keeps(41.002, saved: saved), "222 m")
    }
  }

  func testEndWithoutParkDropsTheNote() {
    let unlinked = run(driveToStop(linked: false) + [(605, .motion(.walking))]).0
    XCTAssertEqual(unlinked.name, "MAYBE_PARKED")
    let out = follow(from: unlinked, [(1210, .tick)])
    XCTAssertEqual(out.state.name, "IDLE")
    XCTAssertTrue(out.parks.isEmpty)
    XCTAssertFalse(out.waits)
  }

  func testShortStopKeepsTheNoteUntilItsParkIsWritten() {
    let waiting = follow(from: parking, backInCar + [(860, .tick)])
    XCTAssertEqual(waiting.state.name, "DRIVING")
    XCTAssertTrue(waiting.waits)
    XCTAssertEqual(PendingParkNoteRule.place(of: waiting.state), stop)

    let split = follow(from: parking, backInCar + [fast(870)])
    XCTAssertEqual(split.state.name, "DRIVING")
    XCTAssertEqual(split.park?.location, stop)

    // Straight from MAYBE_PARKED, without an automotive report.
    let direct = follow(from: parking, [(700, .motion(.stationary)), fast(870)])
    XCTAssertEqual(direct.state.name, "DRIVING")
    XCTAssertEqual(direct.park?.location, stop)
  }

  /// Back to the car for something and away again: one place, whichever stop is written.
  func testSecondStopAtTheSamePlaceKeepsTheNote() {
    let again = backInCar + [(870, .motion(.walking))]
    let second = follow(from: parking, again)
    XCTAssertEqual(second.state.name, "MAYBE_PARKED")
    XCTAssertTrue(second.waits)
    XCTAssertEqual(PendingParkNoteRule.place(of: second.state), stop)

    let parked = follow(from: parking, again + [walkedAway(930)])
    XCTAssertEqual(parked.state.name, "PARKED")
    XCTAssertEqual(parked.park?.location, stop)

    let split = follow(from: parking, again + [fast(890)])
    XCTAssertEqual(split.state.name, "DRIVING")
    XCTAssertEqual(split.park?.location, stop)
  }

  func testStationaryTimeoutWithPendingStop() {
    let stayed = follow(from: parking, backInCar + [(1510, .tick)])
    XCTAssertEqual(stayed.state.name, "PARKED")
    XCTAssertEqual(stayed.park?.location, stop, "the car never moved")
  }

  func testRestore() {
    func keeps(_ state: DetectionState, savedAt: TimeInterval, now: TimeInterval) -> (String, Bool) {
      let (next, fx) = StateRestorePolicy.restore(
        PersistedDetectionState(state: state, savedAt: at(savedAt), tripID: 1), now: at(now), reducer: reducer)
      return (next.name, PendingParkNoteRule.keepsNote(of: stop, to: next, effects: fx))
    }
    XCTAssertTrue(keeps(parking, savedAt: 610, now: 640) == ("MAYBE_PARKED", true))
    XCTAssertTrue(keeps(parking, savedAt: 610, now: 5000) == ("PARKED", true), "closed as a park")
    let unlinked = run(driveToStop(linked: false) + [(605, .motion(.walking))]).0
    XCTAssertTrue(keeps(unlinked, savedAt: 610, now: 5000) == ("IDLE", false), "no park")

    XCTAssertNil(PendingParkNoteRule.place(of: .idle))
    XCTAssertNil(PendingParkNoteRule.place(of: run(driveToStop()).0), "DRIVING without a pending stop")
  }
}
