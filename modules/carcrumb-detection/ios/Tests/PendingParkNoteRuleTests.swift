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

  /// Reduces `events` from `start` with a note of `stop`, settled like the engine does.
  private func follow(
    noteOf stop: TimeInterval, from start: DetectionState, _ events: [(TimeInterval, DetectionEvent)]
  ) -> Outcome {
    var out = Outcome(state: start)
    for (s, event) in events {
      let (next, fx) = reducer.reduce(out.state, event, now: at(s))
      if out.waits, !PendingParkNoteRule.keepsNote(of: at(stop), from: out.state, to: next, effects: fx) {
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
    XCTAssertEqual(PendingParkNoteRule.stop(of: parking), at(605))
    let out = follow(noteOf: 605, from: parking, [(615, .tick), walkedAway(660)])
    XCTAssertEqual(out.state.name, "PARKED")
    XCTAssertEqual(out.park?.location, stop)
  }

  func testDriveGoesOnDropsTheNote() {
    for event in [(650, .motion(.automotive)), fast(650)] as [(TimeInterval, DetectionEvent)] {
      let out = follow(noteOf: 605, from: parking, [event])
      XCTAssertEqual(out.state.name, "DRIVING")
      XCTAssertFalse(out.waits)
    }
  }

  func testEndWithoutParkDropsTheNote() {
    let unlinked = run(driveToStop(linked: false) + [(605, .motion(.walking))]).0
    XCTAssertEqual(unlinked.name, "MAYBE_PARKED")
    let out = follow(noteOf: 605, from: unlinked, [(1210, .tick)])
    XCTAssertEqual(out.state.name, "IDLE")
    XCTAssertTrue(out.parks.isEmpty)
    XCTAssertFalse(out.waits)
  }

  func testShortStopKeepsTheNoteUntilItsParkIsWritten() {
    let waiting = follow(noteOf: 605, from: parking, backInCar + [(860, .tick)])
    XCTAssertEqual(waiting.state.name, "DRIVING")
    XCTAssertTrue(waiting.waits)
    XCTAssertEqual(PendingParkNoteRule.stop(of: waiting.state), at(605))

    let split = follow(noteOf: 605, from: parking, backInCar + [fast(870)])
    XCTAssertEqual(split.state.name, "DRIVING")
    XCTAssertEqual(split.park?.location, stop)

    // Straight from MAYBE_PARKED, without an automotive report.
    let direct = follow(noteOf: 605, from: parking, [(700, .motion(.stationary)), fast(870)])
    XCTAssertEqual(direct.state.name, "DRIVING")
    XCTAssertEqual(direct.park?.location, stop)
  }

  func testNewStopDoesNotGetTheNoteOfAPendingStop() {
    let again = backInCar + [(870, .motion(.walking))]
    let second = follow(noteOf: 605, from: parking, again)
    XCTAssertEqual(second.state.name, "MAYBE_PARKED")
    XCTAssertTrue(second.waits, "the first stop may still be written")
    XCTAssertNil(PendingParkNoteRule.stop(of: second.state), "ambiguous after a relaunch")

    let parked = follow(noteOf: 605, from: parking, again + [walkedAway(930)])
    XCTAssertEqual(parked.state.name, "PARKED")
    XCTAssertEqual(parked.parks.count, 1)
    XCTAssertNil(parked.park)

    let split = follow(noteOf: 605, from: parking, again + [fast(890)])
    XCTAssertEqual(split.state.name, "DRIVING")
    XCTAssertNotNil(split.park, "the park of the first stop")
  }

  func testNoteOfTheNewStopDoesNotGoToThePendingOne() {
    let second = run(backInCar + [(870, .motion(.walking))], from: parking).0
    let split = follow(noteOf: 870, from: second, [fast(890)])
    XCTAssertEqual(split.parks.count, 1)
    XCTAssertNil(split.park)
    XCTAssertFalse(follow(noteOf: 870, from: second, [(880, .motion(.automotive))]).waits)
    XCTAssertNotNil(follow(noteOf: 870, from: second, [walkedAway(930)]).park)
  }

  func testStationaryTimeoutWithPendingStop() {
    let stayed = follow(noteOf: 605, from: parking, backInCar + [(1510, .tick)])
    XCTAssertEqual(stayed.state.name, "PARKED")
    XCTAssertEqual(stayed.park?.location, stop, "the car never moved")

    // Crept on without a good fix: not that stop any more.
    let moved = follow(noteOf: 605, from: parking, backInCar + [
      (900, .location(sample(41.005, -40.0, speed: 4, at: 900, accuracy: 50))), (1810, .tick),
    ])
    XCTAssertEqual(moved.parks.count, 1)
    XCTAssertNil(moved.park)
  }

  func testRestore() {
    func keeps(_ state: DetectionState, savedAt: TimeInterval, now: TimeInterval) -> (String, Bool) {
      let (next, fx) = StateRestorePolicy.restore(
        PersistedDetectionState(state: state, savedAt: at(savedAt), tripID: 1), now: at(now), reducer: reducer)
      return (next.name, PendingParkNoteRule.keepsNote(of: at(605), from: state, to: next, effects: fx))
    }
    XCTAssertTrue(keeps(parking, savedAt: 610, now: 640) == ("MAYBE_PARKED", true))
    XCTAssertTrue(keeps(parking, savedAt: 610, now: 5000) == ("PARKED", true), "closed as a park")
    let unlinked = run(driveToStop(linked: false) + [(605, .motion(.walking))]).0
    XCTAssertTrue(keeps(unlinked, savedAt: 610, now: 5000) == ("IDLE", false), "no park")

    XCTAssertNil(PendingParkNoteRule.stop(of: .idle))
    XCTAssertNil(PendingParkNoteRule.stop(of: run(driveToStop()).0), "DRIVING without a pending stop")
  }
}
