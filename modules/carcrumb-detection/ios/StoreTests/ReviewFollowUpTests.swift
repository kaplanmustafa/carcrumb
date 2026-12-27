import Foundation
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// Review follow-ups of the "Başlangıç noktası" / "Park bildirimi" work (docs/DECISIONS.md,
// 22 Dec 2026): manual edits refresh MAYBE_DRIVING's departure, deferred park notifications,
// the post / remove ordering gate and the deferred start point in the route.
// Synthetic coordinates only (41.0±0.1 / -40.0±0.1). Runs on macOS CI (`swift test`).

// MARK: - Manual edit → engine state (ManualEditStatePolicy)

enum ManualEditDepartureScenarios {
  static let reducer = DetectionReducer()

  /// A confirmed trip with a high park, the engine woke from PARKED (MAYBE_DRIVING with that
  /// park as departure), then the user deletes the trip: the departure is gone, an unconfirmed
  /// wake falls back to IDLE (not PARKED) and a confirmed drive has no start point.
  static func deletedParkIsNeverRestoredNorUsed(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600))
    try store.saveParking(StoreFixtures.park(600, .high), tripID: trip)
    let park = try XCTUnwrap(try store.lastParking(), file: file, line: line).parkPoint
    let waking = DetectionState.maybeDriving(since: StoreFixtures.date(5_000), carLink: false, departure: park)

    let result = try store.deleteTrip(tripID: trip)
    XCTAssertNil(result.currentParking, file: file, line: line)
    let after = ManualEditStatePolicy.state(after: waking, currentParking: result.currentParking?.parkPoint, manualPark: false)
    XCTAssertEqual(after, .maybeDriving(since: StoreFixtures.date(5_000), carLink: false, departure: nil), file: file, line: line)

    let (timedOut, _) = reducer.reduce(after, .tick, now: StoreFixtures.date(5_400))
    XCTAssertEqual(timedOut, .idle, "not restored to the deleted park", file: file, line: line)
    let fix = RouteFixtures.sample(north: 300, at: 5_030)
    let (_, fx) = reducer.reduce(after, .location(fix), now: StoreFixtures.date(5_030))
    XCTAssertEqual(fx, [.beginTrip(startedAt: StoreFixtures.date(5_000))], "no start point at the deleted park",
                   file: file, line: line)
  }

  /// A corrected (manual) park replaces the departure; the drive then starts at the correction.
  static func correctedParkBecomesTheDeparture(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600))
    try store.saveParking(StoreFixtures.park(600, .low, lat: 41.05), tripID: trip)
    let old = try XCTUnwrap(try store.lastParking(), file: file, line: line).parkPoint
    let waking = DetectionState.maybeDriving(since: StoreFixtures.date(5_000), carLink: true, departure: old)

    let result = try store.setManualParking(latitude: 41.0, longitude: -40.0, now: StoreFixtures.date(1_000))
    let corrected = try XCTUnwrap(result.currentParking, file: file, line: line).parkPoint
    let after = ManualEditStatePolicy.state(after: waking, currentParking: corrected, manualPark: true)
    XCTAssertEqual(after, .maybeDriving(since: StoreFixtures.date(5_000), carLink: true, departure: corrected), file: file, line: line)
    let (_, fx) = reducer.reduce(after, .location(RouteFixtures.sample(north: 400, at: 5_030)), now: StoreFixtures.date(5_030))
    var expected = corrected.location
    expected.timestamp = StoreFixtures.date(5_000)
    XCTAssertEqual(fx, [.beginTrip(startedAt: StoreFixtures.date(5_000), startPoint: expected)], file: file, line: line)
  }
}

final class ManualEditStatePolicyTests: XCTestCase {
  let park = StoreFixtures.park(600, .high)
  let other = StoreFixtures.park(900, .low, lat: 41.03)
  let since = StoreFixtures.date(5_000)

  func testRestingStatesFollowTheStore() {
    XCTAssertEqual(ManualEditStatePolicy.state(after: .parked(park), currentParking: other, manualPark: false), .parked(other))
    XCTAssertEqual(ManualEditStatePolicy.state(after: .parked(park), currentParking: nil, manualPark: false), .idle)
    XCTAssertEqual(ManualEditStatePolicy.state(after: .idle, currentParking: other, manualPark: false), .idle,
                   "an unrelated edit does not adopt an older park")
    XCTAssertEqual(ManualEditStatePolicy.state(after: .idle, currentParking: other, manualPark: true), .parked(other))
  }

  func testMaybeDrivingRefreshesItsDeparture() {
    let waking = DetectionState.maybeDriving(since: since, carLink: true, departure: park)
    XCTAssertEqual(ManualEditStatePolicy.state(after: waking, currentParking: nil, manualPark: false),
                   .maybeDriving(since: since, carLink: true, departure: nil), "park deleted")
    XCTAssertEqual(ManualEditStatePolicy.state(after: waking, currentParking: other, manualPark: false),
                   .maybeDriving(since: since, carLink: true, departure: other), "falls back like PARKED")
    let fromIdle = DetectionState.maybeDriving(since: since, carLink: false)
    XCTAssertEqual(ManualEditStatePolicy.state(after: fromIdle, currentParking: other, manualPark: false), fromIdle)
    XCTAssertEqual(ManualEditStatePolicy.state(after: fromIdle, currentParking: other, manualPark: true),
                   .maybeDriving(since: since, carLink: false, departure: other), "a manual park is where the car is")
  }

  func testOpenTripKeepsItselfButRefreshesAPendingStartPoint() {
    var trip = Trip(startedAt: since, hadCarLink: true)
    XCTAssertEqual(ManualEditStatePolicy.state(after: .driving(trip), currentParking: nil, manualPark: false), .driving(trip))
    trip.pendingDeparture = PendingDeparture(park: park, until: since.addingTimeInterval(120))
    var cleared = trip
    cleared.pendingDeparture = nil
    XCTAssertEqual(ManualEditStatePolicy.state(after: .driving(trip), currentParking: nil, manualPark: false), .driving(cleared))
    var moved = trip
    moved.pendingDeparture = PendingDeparture(park: other, until: since.addingTimeInterval(120))
    XCTAssertEqual(ManualEditStatePolicy.state(after: .driving(trip), currentParking: other, manualPark: false), .driving(moved))
  }

  func testDeletedParkInMemory() throws {
    try ManualEditDepartureScenarios.deletedParkIsNeverRestoredNorUsed(InMemoryDetectionStore())
  }

  func testCorrectedParkInMemory() throws {
    try ManualEditDepartureScenarios.correctedParkBecomesTheDeparture(InMemoryDetectionStore())
  }
}

final class GRDBManualEditStatePolicyTests: TemporaryDirectoryTestCase {
  func testDeletedPark() throws {
    try ManualEditDepartureScenarios.deletedParkIsNeverRestoredNorUsed(makeStore())
  }

  func testCorrectedPark() throws {
    try ManualEditDepartureScenarios.correctedParkBecomesTheDeparture(makeStore())
  }
}

// MARK: - Deferred park notification

final class DeferredParkNotificationTests: XCTestCase {
  let high = StoreFixtures.park(600, .high)
  let low = StoreFixtures.park(700, .low, lat: 41.02)

  func testPostedOnlyWhenTheReplayWritesIt() throws {
    var d = DeferredParkNotification()
    d.deferred(high, splitting: false)
    XCTAssertNil(d.replayed(low, outcome: .inserted, enabled: true), "another park")
    XCTAssertEqual(d.waiting, high)
    let content = try XCTUnwrap(d.replayed(high, outcome: .inserted, enabled: true))
    XCTAssertEqual(content.title, ParkNotificationPolicy.titleHigh)
    XCTAssertNil(d.waiting)
    XCTAssertNil(d.replayed(high, outcome: .inserted, enabled: true), "posted once")
  }

  func testRejectedFailedOrDisabledReplayNotifiesNothing() {
    for outcome in [ParkingWriteOutcome.keptHigherConfidence, .keptManual, .rejectedUncertainTrip, .notKept] {
      var d = DeferredParkNotification()
      d.deferred(low, splitting: false)
      XCTAssertNil(d.replayed(low, outcome: outcome, enabled: true), outcome.rawValue)
      XCTAssertNil(d.waiting)
    }
    var failed = DeferredParkNotification()
    failed.deferred(low, splitting: false)
    XCTAssertNil(failed.replayed(low, outcome: nil, enabled: true), "write failed")
    var off = DeferredParkNotification()
    off.deferred(low, splitting: false)
    XCTAssertNil(off.replayed(low, outcome: .inserted, enabled: false), "setting off")
  }

  func testSplitAndCancelNeverNotify() {
    var split = DeferredParkNotification()
    split.deferred(high, splitting: true)
    XCTAssertNil(split.waiting)
    XCTAssertNil(split.replayed(high, outcome: .inserted, enabled: true))
    var cancelled = DeferredParkNotification()
    cancelled.deferred(high, splitting: false)
    cancelled.cancel() // next trip began / history deleted
    XCTAssertNil(cancelled.replayed(high, outcome: .inserted, enabled: true))
  }
}

final class GRDBDeferredParkingHandlerTests: TemporaryDirectoryTestCase {
  private final class Box { var locked = true }

  private func lockedStore(_ box: Box) -> GRDBDetectionStore {
    struct Locked: Error {}
    let dir = directory!
    return GRDBDetectionStore(directoryProvider: {
      if box.locked { throw Locked() }
      return dir
    })
  }

  /// A park buffered before the first unlock reaches the handler with the outcome of its
  /// replay; the engine's DeferredParkNotification then posts (written) or not (rejected).
  func testReplayReportsTheRealOutcome() throws {
    let box = Box()
    let store = lockedStore(box)
    var replayed: [(ParkPoint, ParkingWriteOutcome?)] = []
    store.setDeferredParkingHandler { replayed.append(($0, $1)) }

    let linked = try store.saveClosedTrip(
      startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(0), endedAt: StoreFixtures.date(600), status: .confirmed)
    let park = StoreFixtures.park(600, .high)
    XCTAssertThrowsError(try store.saveParking(park, tripID: linked)) { XCTAssertEqual($0 as? StoreError, .unavailable) }
    let uncertain = try store.saveClosedTrip(
      startedAt: StoreFixtures.date(1_000), detectedAt: StoreFixtures.date(1_000), endedAt: StoreFixtures.date(1_600), status: .uncertain)
    let rejected = StoreFixtures.park(1_600, .high, lat: 41.04)
    XCTAssertThrowsError(try store.saveParking(rejected, tripID: uncertain))
    XCTAssertTrue(replayed.isEmpty, "nothing reported while locked")

    var notification = DeferredParkNotification()
    notification.deferred(rejected, splitting: false)

    box.locked = false
    _ = try store.lastParking() // first open replays the buffer
    XCTAssertEqual(replayed.map { $0.0 }, [park, rejected])
    XCTAssertEqual(replayed.map { $0.1 }, [.inserted, .rejectedUncertainTrip])
    XCTAssertNil(notification.replayed(rejected, outcome: replayed[1].1, enabled: true),
                 "a park rejected at replay is never announced")

    var written = DeferredParkNotification()
    written.deferred(park, splitting: false)
    XCTAssertNotNil(written.replayed(park, outcome: replayed[0].1, enabled: true))
  }

  func testLiveWritesDoNotCallTheHandler() throws {
    let store = makeStore()
    var calls = 0
    store.setDeferredParkingHandler { _, _ in calls += 1 }
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600))
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high), tripID: trip), .inserted)
    XCTAssertEqual(calls, 0)
  }
}

// MARK: - Post / remove ordering (ParkNotifier)

final class NotificationPostGateTests: XCTestCase {
  func testRemoveWhilePostInFlightPreventsTheAdd() {
    let gate = NotificationPostGate()
    let captured = gate.current()      // post: before the asynchronous authorization check
    gate.advance()                     // remove(): next trip began
    var added = false
    XCTAssertFalse(gate.performIfCurrent(captured) { added = true })
    XCTAssertFalse(added)
  }

  func testPostWithoutRemovalAdds() {
    let gate = NotificationPostGate()
    let captured = gate.current()
    var added = false
    XCTAssertTrue(gate.performIfCurrent(captured) { added = true })
    XCTAssertTrue(added)
  }

  func testNewPostAfterRemovalStillWorks() {
    let gate = NotificationPostGate()
    let stale = gate.current()
    var order: [String] = []
    gate.advance { order.append("remove") }
    let fresh = gate.current()
    XCTAssertFalse(gate.performIfCurrent(stale) { order.append("stale add") })
    XCTAssertTrue(gate.performIfCurrent(fresh) { order.append("add") })
    XCTAssertEqual(order, ["remove", "add"])
  }

  func testConcurrentUseIsSafe() {
    let gate = NotificationPostGate()
    DispatchQueue.concurrentPerform(iterations: 1_000) { i in
      if i % 2 == 0 { gate.advance() } else { _ = gate.performIfCurrent(gate.current()) {} }
    }
    XCTAssertEqual(gate.current(), 500)
  }
}

// MARK: - Deferred start point in the route (engine mirror)

/// Mirrors `DetectionEngine.apply` + `recordRoute` for the start point: beginTrip seeds its
/// `startPoint`, setTripStartPoint seeds later, then the fix is offered if the state is DRIVING.
private struct StartPointRouteMirror {
  var reducer = DetectionReducer()
  var state: DetectionState
  var sampler = RouteSampler()

  mutating func send(_ offset: TimeInterval, _ event: DetectionEvent) {
    let (next, effects) = reducer.reduce(state, event, now: StoreFixtures.date(offset))
    state = next
    for effect in effects {
      switch effect {
      case let .beginTrip(_, start):
        sampler.begin(tripID: 1)
        if let start { sampler.seedStart(start) }
      case let .setTripStartPoint(start):
        sampler.seedStart(start)
      case .endTrip:
        sampler.reset()
      default:
        break
      }
    }
    if case let .location(sample) = event, case .driving = state { sampler.offer(sample, driving: true) }
  }
}

final class DeferredStartPointRouteTests: XCTestCase {
  /// The park (41.0 / -40.0), low confidence ("Olası park").
  let park = ParkPoint(location: RouteFixtures.sample(north: 0, at: -3_600, speed: 0), confidence: .low,
                       parkedAt: StoreFixtures.date(-3_600))

  /// Field case: geofence exit late, warm-up fix (accuracy 180 m) confirms driving ~500 m away,
  /// the first good fix 600 m away 20 s later: the route starts at the park, then that fix.
  func testRouteStartsAtTheParkWhenTheConfirmingFixWasPoor() {
    var m = StartPointRouteMirror(state: .parked(park))
    m.send(0, .wake(.geofenceExit))
    m.send(30, .location(RouteFixtures.sample(north: 500, at: 30, accuracy: 180)))
    XCTAssertEqual(m.state.name, "DRIVING")
    XCTAssertTrue(m.sampler.pending.isEmpty, "poor fix: neither a route point nor a start decision")
    m.send(50, .location(RouteFixtures.sample(north: 600, at: 50, accuracy: 8)))
    var start = park.location
    start.timestamp = StoreFixtures.date(0)
    XCTAssertEqual(m.sampler.pending, [RoutePoint(start), RoutePoint(RouteFixtures.sample(north: 600, at: 50, accuracy: 8))])
  }

  /// Review follow-up: a false walking report (traffic light) puts the trip in MAYBE_PARKED
  /// while the start point is pending; the fix that brings it back to DRIVING is the first
  /// route point, so the start point must be decided before it (it used to be lost).
  func testRouteStartsAtTheParkAfterAFalseStopWhilePending() {
    var m = StartPointRouteMirror(state: .parked(park))
    m.send(0, .wake(.geofenceExit))
    m.send(1, .carLink(connected: true))
    m.send(30, .location(RouteFixtures.sample(north: 500, at: 30, accuracy: 180)))
    m.send(40, .motion(.walking, startedAt: nil))
    XCTAssertEqual(m.state.name, "MAYBE_PARKED")
    m.send(60, .location(RouteFixtures.sample(north: 600, at: 60, accuracy: 8)))
    XCTAssertEqual(m.state.name, "DRIVING")
    var start = park.location
    start.timestamp = StoreFixtures.date(0)
    XCTAssertEqual(m.sampler.pending, [RoutePoint(start), RoutePoint(RouteFixtures.sample(north: 600, at: 60, accuracy: 8))])
  }
}
