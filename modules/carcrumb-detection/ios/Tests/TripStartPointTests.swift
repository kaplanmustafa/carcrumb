import XCTest
@testable import CarCrumbDetection

// "Başlangıç noktası" (docs/DECISIONS.md, 22 Dec 2026, saha testi) and the history mapping of
// the trip start refinement. Runs only on macOS (CI / EAS). Synthetic coordinates inside the
// 41.0±0.1 / -40.0±0.1 box.
final class TripStartPointTests: XCTestCase {
  let reducer = DetectionReducer()
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

  static let metresPerDegreeLat = 6_371_000.0 * .pi / 180

  /// A fix `north` metres north of the park (41.0, -40.0).
  func fix(north: Double, at s: TimeInterval, speed: Double = 10, accuracy: Double = 8) -> LocationSample {
    LocationSample(latitude: 41.0 + north / Self.metresPerDegreeLat, longitude: -40.0,
                   accuracy: accuracy, speed: speed, timestamp: at(s))
  }

  let parkLocation = LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0,
                                    timestamp: Date(timeIntervalSince1970: 1_799_990_000))

  func parked(_ confidence: Confidence) -> DetectionState {
    .parked(ParkPoint(location: parkLocation, confidence: confidence, parkedAt: parkLocation.timestamp))
  }

  func run(_ events: [(TimeInterval, DetectionEvent)], from start: DetectionState) -> (DetectionState, [Effect]) {
    var state = start
    var effects: [Effect] = []
    for (s, e) in events {
      let (next, fx) = reducer.reduce(state, e, now: at(s))
      state = next
      effects += fx
    }
    return (state, effects)
  }

  /// Start point of the first `beginTrip` (outer nil: no beginTrip at all).
  func startPoint(_ fx: [Effect]) -> LocationSample?? {
    for effect in fx { if case let .beginTrip(_, point) = effect { return .some(point) } }
    return nil
  }

  func departFromPark(_ confidence: Confidence, firstFix: LocationSample) -> [Effect] {
    run([(100, .wake(.geofenceExit)), (firstFix.timestamp.timeIntervalSince(t0), .location(firstFix))],
        from: parked(confidence)).1
  }

  func expectedStart(at s: TimeInterval) -> LocationSample {
    var p = parkLocation
    p.timestamp = at(s)
    return p
  }

  // MARK: Reducer

  func testHighParkNearFirstFixIsPrepended() {
    let fx = departFromPark(.high, firstFix: fix(north: 1_200, at: 130))
    XCTAssertEqual(fx, [.startGPS, .beginTrip(startedAt: at(100), startPoint: expectedStart(at: 100))],
                   "park coordinate, timestamp = the reducer's trip start")
  }

  func testHighParkUpToThreeKilometres() {
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 2_990, at: 130))), .some(expectedStart(at: 100)))
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 3_100, at: 130))), .some(nil),
                   "farther than 3 km: not the departure point, no straight line")
  }

  func testHighParkFarAwayIsNotPrepended() {
    let fx = departFromPark(.high, firstFix: fix(north: 8_000, at: 130))
    XCTAssertEqual(fx, [.startGPS, .beginTrip(startedAt: at(100))])
  }

  func testLowParkFarAwayIsNotPrepended() {
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 1_200, at: 130))), .some(nil),
                   "an 'Olası park' 1.2 km away may not be where the car was")
  }

  func testLowParkWithin300mIsPrepended() {
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 250, at: 130))), .some(expectedStart(at: 100)))
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 320, at: 130))), .some(nil))
  }

  func testPoorAccuracyFixCannotJudgeTheDistance() {
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 500, at: 130, accuracy: 150))), .some(nil))
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 500, at: 130, accuracy: -1))), .some(nil))
  }

  func testTripFromIdleHasNoStartPoint() {
    let (_, fx) = run([(100, .wake(.significantLocationChange)), (130, .location(fix(north: 200, at: 130)))], from: .idle)
    XCTAssertEqual(fx, [.startGPS, .beginTrip(startedAt: at(100))])
  }

  /// The start point always lies before the confirming fix in route order, also when the fix
  /// is timestamped at (or before) the wake.
  func testStartPointPrecedesTheConfirmingFix() {
    let (_, fx) = run([(100, .wake(.geofenceExit)), (100, .location(fix(north: 400, at: 100)))], from: parked(.high))
    XCTAssertEqual(startPoint(fx), .some(expectedStart(at: 99)))
  }

  func testCarLinkInMaybeDrivingKeepsTheDeparture() {
    let (state, fx) = run([
      (100, .wake(.geofenceExit)),
      (101, .carLink(connected: true)),
      (130, .location(fix(north: 600, at: 130))),
    ], from: parked(.high))
    XCTAssertEqual(startPoint(fx), .some(expectedStart(at: 100)))
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertTrue(trip.hadCarLink)
  }

  /// Walking out of the geofence is not a drive: MAYBE_DRIVING times out back to PARKED with
  /// the same park (not IDLE), so the evening drive still starts at it.
  func testUnconfirmedWakeReturnsToParkedAndKeepsTheDeparture() {
    let start = parked(.high)
    let (back, fx) = run([(100, .wake(.geofenceExit)), (400, .tick)], from: start)
    XCTAssertEqual(back, start)
    XCTAssertEqual(fx, [.startGPS, .stopGPS])

    let (_, later) = run([(5_000, .wake(.significantLocationChange)), (5_030, .location(fix(north: 900, at: 5_030)))], from: back)
    XCTAssertEqual(startPoint(later), .some(expectedStart(at: 5_000)))
  }

  func testUnconfirmedWakeFromIdleStaysIdle() {
    let (state, fx) = run([(100, .wake(.significantLocationChange)), (400, .tick)], from: .idle)
    XCTAssertEqual(state, .idle)
    XCTAssertEqual(fx, [.startGPS, .stopGPS])
  }

  /// A short-stop split never carries a start point (the new trip begins at the stop itself).
  func testStartPointHelperNeedsADeparture() {
    XCTAssertNil(reducer.startPoint(departure: nil, confirmingFix: fix(north: 10, at: 10), tripStart: t0))
  }

  // MARK: Persistence

  /// `state.json` written before `departure` existed still decodes (no departure).
  func testMaybeDrivingDecodesStateWithoutDeparture() throws {
    let json = #"{"maybeDriving":{"since":1800000000,"carLink":true}}"#
    let state = try TraceFormat.makeDecoder().decode(DetectionState.self, from: Data(json.utf8))
    XCTAssertEqual(state, .maybeDriving(since: t0, carLink: true, departure: nil))
  }

  func testMaybeDrivingWithDepartureRoundTrips() throws {
    let state = DetectionState.maybeDriving(
      since: t0, carLink: false, departure: ParkPoint(location: parkLocation, confidence: .high, parkedAt: parkLocation.timestamp))
    let data = try TraceFormat.makeEncoder().encode(state)
    XCTAssertEqual(try TraceFormat.makeDecoder().decode(DetectionState.self, from: data), state)
  }

  func testBeginTripWithStartPointRoundTrips() throws {
    let effect = Effect.beginTrip(startedAt: t0, startPoint: expectedStart(at: 0))
    let data = try JSONEncoder().encode(effect)
    XCTAssertEqual(try JSONDecoder().decode(Effect.self, from: data), effect)
  }

  /// A stale MAYBE_DRIVING restored after a relaunch goes back to its park, not IDLE.
  func testStaleMaybeDrivingRestoresToItsPark() {
    let park = ParkPoint(location: parkLocation, confidence: .high, parkedAt: parkLocation.timestamp)
    let persisted = PersistedDetectionState(state: .maybeDriving(since: t0, carLink: false, departure: park), savedAt: t0)
    let (state, fx) = StateRestorePolicy.restore(persisted, now: at(86_400))
    XCTAssertEqual(state, .parked(park))
    XCTAssertEqual(fx, [])
    let (idle, _) = StateRestorePolicy.restore(
      PersistedDetectionState(state: .maybeDriving(since: t0, carLink: false), savedAt: t0), now: at(86_400))
    XCTAssertEqual(idle, .idle)
  }

  // MARK: Trip start refinement (history mapping, 22 Dec 2026)

  func testHistoryKeepsLowConfidenceAutomotive() {
    XCTAssertEqual(DriveStartEstimator.historyActivity(
      automotive: true, walking: false, running: false, cycling: false, stationary: true, lowConfidence: true), .automotive)
    XCTAssertNil(DriveStartEstimator.historyActivity(
      automotive: false, walking: true, running: false, cycling: false, stationary: false, lowConfidence: true),
      "other low-confidence entries are still dropped")
    XCTAssertEqual(DriveStartEstimator.historyActivity(
      automotive: false, walking: false, running: false, cycling: false, stationary: true, lowConfidence: false), .stationary)
    XCTAssertEqual(DriveStartEstimator.historyActivity(
      automotive: false, walking: false, running: false, cycling: false, stationary: false, lowConfidence: false), .unknown)
  }

  /// Field case: the drive began at 15:15 with low-confidence automotive in the car park, the
  /// wake came at 15:24. Dropping those entries made the stationary entry before them cover
  /// 15:13–15:20 (> 2 min interruption) and the start came out at 15:20; keeping them finds 15:15.
  func testLowConfidenceStartOfDriveIsFoundInHistory() {
    let detected = at(1_440) // "15:24"
    let history = [
      ActivitySpan(start: at(780), activity: .stationary),   // 15:13 at the gym
      ActivitySpan(start: at(900), activity: .automotive),   // 15:15 low confidence, car park
      ActivitySpan(start: at(1_200), activity: .automotive), // 15:20 medium / high
    ]
    XCTAssertEqual(DriveStartEstimator.estimateStart(history: history, detectedAt: detected), at(900))
    let withoutLow = history.filter { $0.start != at(900) }
    XCTAssertEqual(DriveStartEstimator.estimateStart(history: withoutLow, detectedAt: detected), at(1_200),
                   "the old mapping (low entries dropped) dated the start 5 min late")
  }
}
