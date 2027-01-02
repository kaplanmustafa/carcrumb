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

  /// 22 Dec 2026: 150 m wake geofence + late exit + GPS warm-up put the first confirming fix
  /// 300–600 m from the park in the field; a low park counts up to 1 km.
  func testLowParkWithin1kmIsPrepended() {
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 250, at: 130))), .some(expectedStart(at: 100)))
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 320, at: 130))), .some(expectedStart(at: 100)))
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 600, at: 130))), .some(expectedStart(at: 100)),
                   "field case: first fix ~600 m away")
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 990, at: 130))), .some(expectedStart(at: 100)))
    XCTAssertEqual(startPoint(departFromPark(.low, firstFix: fix(north: 1_050, at: 130))), .some(nil))
  }

  func testHighParkLimitStaysThreeKilometres() {
    XCTAssertEqual(DetectionConfig().startPointMaxDistance, 3_000)
    XCTAssertEqual(DetectionConfig().startPointMaxDistanceLowPark, 1_000)
  }

  func testPoorAccuracyFixCannotJudgeTheDistance() {
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 500, at: 130, accuracy: 150))), .some(nil))
    XCTAssertEqual(startPoint(departFromPark(.high, firstFix: fix(north: 500, at: 130, accuracy: -1))), .some(nil))
  }

  // MARK: Pending start point (confirming fix too poor to judge)

  func startPoints(_ fx: [Effect]) -> [LocationSample] {
    fx.compactMap { if case let .setTripStartPoint(p) = $0 { return p } else { return nil } }
  }

  func pendingDeparture(_ state: DetectionState) -> PendingDeparture? {
    if case let .driving(trip) = state { return trip.pendingDeparture }
    if case let .maybeParked(trip, _, _) = state { return trip.pendingDeparture }
    return nil
  }

  /// Warm-up fix at 150 m accuracy confirms driving; the next good fix (40 m) 30 s later is
  /// 800 m from the high park: the start point follows as the first effect of that fix.
  func testPoorConfirmingFixKeepsTheDeparturePendingUntilAGoodFix() {
    let (driving, fx) = run([
      (100, .wake(.geofenceExit)),
      (130, .location(fix(north: 500, at: 130, accuracy: 150))),
    ], from: parked(.high))
    XCTAssertEqual(fx, [.startGPS, .beginTrip(startedAt: at(100))], "no start point yet")
    XCTAssertEqual(pendingDeparture(driving)?.until, at(250), "confirmation + 2 min")

    let (still, poorFx) = reducer.reduce(driving, .location(fix(north: 650, at: 145, accuracy: 300)), now: at(145))
    XCTAssertEqual(startPoints(poorFx), [], "another poor fix cannot judge either")
    XCTAssertNotNil(pendingDeparture(still))

    let (resolved, goodFx) = reducer.reduce(still, .location(fix(north: 800, at: 160, accuracy: 40)), now: at(160))
    XCTAssertEqual(goodFx.first, .setTripStartPoint(expectedStart(at: 100)), "first, before the fix is recorded")
    XCTAssertEqual(startPoints(goodFx).count, 1)
    XCTAssertNil(pendingDeparture(resolved), "decided once")
    let (_, laterFx) = reducer.reduce(resolved, .location(fix(north: 950, at: 175)), now: at(175))
    XCTAssertEqual(startPoints(laterFx), [])
  }

  /// Low park: the pending decision uses the same 1 km limit.
  func testPendingLowParkUsesTheLowLimit() {
    let (driving, _) = run([(100, .wake(.geofenceExit)), (130, .location(fix(north: 400, at: 130, accuracy: 200)))],
                           from: parked(.low))
    let (_, near) = reducer.reduce(driving, .location(fix(north: 700, at: 150, accuracy: 60)), now: at(150))
    XCTAssertEqual(startPoints(near), [expectedStart(at: 100)])
    let (far, farFx) = reducer.reduce(driving, .location(fix(north: 1_400, at: 150, accuracy: 60)), now: at(150))
    XCTAssertEqual(startPoints(farFx), [], "1.4 km from an 'Olası park': no straight line")
    XCTAssertNil(pendingDeparture(far), "a judging fix decides, also negatively")
  }

  /// No usable fix within 2 min of the confirmation: the start point is dropped, a good fix
  /// later never adds it.
  func testPendingDepartureExpiresAfterTwoMinutes() {
    let (driving, _) = run([(100, .wake(.geofenceExit)), (130, .location(fix(north: 500, at: 130, accuracy: 150)))],
                           from: parked(.high))
    let (atLimit, limitFx) = reducer.reduce(driving, .location(fix(north: 900, at: 250, accuracy: 30)), now: at(250))
    XCTAssertEqual(startPoints(limitFx), [expectedStart(at: 100)], "exactly 2 min: still decides")
    XCTAssertNil(pendingDeparture(atLimit))

    let (expired, lateFx) = reducer.reduce(driving, .location(fix(north: 1_000, at: 251, accuracy: 30)), now: at(251))
    XCTAssertEqual(startPoints(lateFx), [])
    XCTAssertNil(pendingDeparture(expired))
  }

  // MARK: Pending start point through MAYBE_PARKED (review follow-up)

  /// Linked trip from a high park, poor confirming fix at 130 s (pending until 250 s), a false
  /// walking report at 140 s (traffic light) → MAYBE_PARKED.
  func pendingThenMaybeParked(from park: Confidence = .high, reducer: DetectionReducer? = nil,
                              carLink: Bool = true) -> DetectionState {
    let r = reducer ?? self.reducer
    var state = parked(park)
    var events: [(TimeInterval, DetectionEvent)] = [(100, .wake(.geofenceExit))]
    if carLink { events.append((101, .carLink(connected: true))) }
    events += [
      (130, .location(fix(north: 500, at: 130, accuracy: 150))),
      (140, .motion(.walking, startedAt: nil)),
    ]
    for (s, e) in events { state = r.reduce(state, e, now: at(s)).0 }
    return state
  }

  /// DRIVING → MAYBE_PARKED → DRIVING within the window: the vehicle-speed fix that brings the
  /// trip back is recorded as a route point by the engine, so it must decide the pending start
  /// point first (before it, `seedStart` found a non-empty route and the start was lost).
  func testFixReturningFromMaybeParkedResolvesThePendingDeparture() {
    let maybe = pendingThenMaybeParked()
    XCTAssertEqual(maybe.name, "MAYBE_PARKED")
    XCTAssertEqual(pendingDeparture(maybe)?.until, at(250))

    let (back, fx) = reducer.reduce(maybe, .location(fix(north: 800, at: 170, accuracy: 15)), now: at(170))
    XCTAssertEqual(back.name, "DRIVING")
    XCTAssertEqual(startPoints(fx), [expectedStart(at: 100)])
    XCTAssertEqual(fx.first, .stopAltimeter, "leaving MAYBE_PARKED: altimeter off first (reduce)")
    XCTAssertEqual(fx.firstIndex(of: .setTripStartPoint(expectedStart(at: 100))), 1,
                   "right after stopAltimeter, before anything else (the fix is appended after apply)")
    XCTAssertFalse(fx.contains(where: { $0.isEndTrip || $0.isBeginTrip }), "same trip")
    XCTAssertNil(pendingDeparture(back), "decided once")
    let (_, laterFx) = reducer.reduce(back, .location(fix(north: 950, at: 185)), now: at(185))
    XCTAssertEqual(startPoints(laterFx), [])
  }

  /// A judging fix that brings the trip back decides negatively too (too far for a low park).
  func testFixReturningFromMaybeParkedDecidesNegatively() {
    let maybe = pendingThenMaybeParked(from: .low)
    let (back, fx) = reducer.reduce(maybe, .location(fix(north: 1_400, at: 170, accuracy: 15)), now: at(170))
    XCTAssertEqual(back.name, "DRIVING")
    XCTAssertEqual(startPoints(fx), [])
    XCTAssertNil(pendingDeparture(back))
  }

  /// A poor fix bringing the trip back (noisy fast fix) cannot judge: still pending, and the
  /// next usable DRIVING fix decides as before.
  func testPoorFixReturningFromMaybeParkedKeepsItPending() {
    let maybe = pendingThenMaybeParked()
    // A lone poor fast fix does not end the stop check (2 Jan 2027); the second one does.
    let (still, _) = reducer.reduce(maybe, .location(fix(north: 700, at: 160, accuracy: 150)), now: at(160))
    XCTAssertEqual(still.name, "MAYBE_PARKED")
    let (back, fx) = reducer.reduce(still, .location(fix(north: 710, at: 161, accuracy: 150)), now: at(161))
    XCTAssertEqual(back.name, "DRIVING")
    XCTAssertEqual(startPoints(fx), [])
    XCTAssertNotNil(pendingDeparture(back))
    let (_, goodFx) = reducer.reduce(back, .location(fix(north: 850, at: 175, accuracy: 20)), now: at(175))
    XCTAssertEqual(goodFx.first, .setTripStartPoint(expectedStart(at: 100)))
  }

  /// A walking fix that keeps MAYBE_PARKED is not a route point and does not decide; the fix
  /// that later brings the trip back does.
  func testWalkingFixInMaybeParkedDoesNotDecide() {
    let maybe = pendingThenMaybeParked()
    let (still, walkFx) = reducer.reduce(maybe, .location(fix(north: 505, at: 150, speed: 1, accuracy: 10)), now: at(150))
    XCTAssertEqual(still.name, "MAYBE_PARKED")
    XCTAssertEqual(startPoints(walkFx), [])
    XCTAssertNotNil(pendingDeparture(still))
    let (_, fx) = reducer.reduce(still, .location(fix(north: 800, at: 170, accuracy: 15)), now: at(170))
    XCTAssertEqual(startPoints(fx), [expectedStart(at: 100)])
  }

  /// The window still bounds it: a fix returning from MAYBE_PARKED after 2 min drops the park.
  func testFixReturningFromMaybeParkedAfterTheWindowDropsIt() {
    let maybe = pendingThenMaybeParked()
    let (back, fx) = reducer.reduce(maybe, .location(fix(north: 800, at: 251, accuracy: 15)), now: at(251))
    XCTAssertEqual(back.name, "DRIVING")
    XCTAssertEqual(startPoints(fx), [])
    XCTAssertNil(pendingDeparture(back), "expired: dropped, a later good fix never adds it")
    let (_, laterFx) = reducer.reduce(back, .location(fix(north: 900, at: 260, accuracy: 15)), now: at(260))
    XCTAssertEqual(startPoints(laterFx), [])
  }

  /// The stop point here is a 150 m fix: too inaccurate to start the new piece's route
  /// (`beginTrip` without one). Nor does the old trip get one from the fix that belongs to the new piece, even with the
  /// window still open (widened here; with the defaults `shortStopMin` 3 min > 2 min window).
  func testShortStopSplitWithPendingDepartureGetsNoStartPoint() {
    var config = DetectionConfig()
    config.startPointPendingWindow = 3_600
    let wide = DetectionReducer(config: config)
    var state = pendingThenMaybeParked(reducer: wide, carLink: false)
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    var effects: [Effect] = []
    // Walking near the car (good fixes at walking speed, GPS not weak, no 40 m away).
    for s in stride(from: 150.0, through: 330, by: 10) {
      let (next, fx) = wide.reduce(state, .location(fix(north: 500, at: s, speed: 1, accuracy: 10)), now: at(s))
      state = next
      effects += fx
    }
    XCTAssertEqual(state.name, "MAYBE_PARKED")
    XCTAssertNotNil(pendingDeparture(state))
    let (split, fx) = wide.reduce(state, .location(fix(north: 520, at: 340, accuracy: 10)), now: at(340))
    effects += fx
    XCTAssertTrue(fx.contains(where: \.isEndTrip), "split: \(fx)")
    XCTAssertTrue(fx.contains(.beginTrip(startedAt: at(340))), "poor stop point: no start point: \(fx)")
    XCTAssertEqual(startPoints(effects), [])
    XCTAssertNil(pendingDeparture(split), "the new piece has nothing pending")
  }

  /// Same in DRIVING: a pending short stop split by a fast fix does not decide the old trip's
  /// start from the new piece's fix.
  func testSplitInDrivingDoesNotDecideTheOldTripsStart() {
    var config = DetectionConfig()
    config.startPointPendingWindow = 3_600
    let wide = DetectionReducer(config: config)
    var state = pendingThenMaybeParked(reducer: wide, carLink: false)
    for s in stride(from: 150.0, through: 330, by: 10) {
      state = wide.reduce(state, .location(fix(north: 500, at: s, speed: 1, accuracy: 10)), now: at(s)).0
    }
    // Core Motion says automotive: back to DRIVING with the qualified stop pending.
    state = wide.reduce(state, .motion(.automotive, startedAt: nil), now: at(335)).0
    guard case let .driving(trip) = state else { return XCTFail("got \(state.name)") }
    XCTAssertNotNil(trip.pendingStop)
    XCTAssertNotNil(trip.pendingDeparture)
    let (_, fx) = wide.reduce(state, .location(fix(north: 520, at: 340, accuracy: 10)), now: at(340))
    XCTAssertTrue(fx.contains(where: \.isBeginTrip), "split: \(fx)")
    XCTAssertEqual(startPoints(fx), [])
  }

  func testNoPendingDepartureFromIdleOrWithAGoodConfirmingFix() {
    let (fromIdle, _) = run([(100, .wake(.significantLocationChange)), (130, .location(fix(north: 200, at: 130, accuracy: 150)))],
                            from: .idle)
    XCTAssertNil(pendingDeparture(fromIdle))
    let (good, _) = run([(100, .wake(.geofenceExit)), (130, .location(fix(north: 5_000, at: 130)))], from: parked(.high))
    XCTAssertNil(pendingDeparture(good), "a good fix already decided (too far): nothing pending")
  }

  func testTripWithPendingDepartureRoundTrips() throws {
    var trip = Trip(startedAt: t0, hadCarLink: true)
    trip.pendingDeparture = PendingDeparture(
      park: ParkPoint(location: parkLocation, confidence: .low, parkedAt: parkLocation.timestamp), until: at(120))
    let data = try TraceFormat.makeEncoder().encode(DetectionState.driving(trip))
    XCTAssertEqual(try TraceFormat.makeDecoder().decode(DetectionState.self, from: data), .driving(trip))
  }

  /// Privacy (same rule as a PARKED restore): a trace restore never carries the previous park.
  func testTraceRestoreDropsThePreviousPark() throws {
    let park = ParkPoint(location: parkLocation, confidence: .high, parkedAt: parkLocation.timestamp)
    let maybe = TraceRecord(time: at(10), restore: PersistedDetectionState(
      state: .maybeDriving(since: t0, carLink: true, departure: park), savedAt: t0))
    XCTAssertEqual(maybe.payload, .restore(PersistedDetectionState(
      state: .maybeDriving(since: t0, carLink: true, departure: nil), savedAt: t0)))

    var trip = Trip(startedAt: t0, hadCarLink: false, buffer: [fix(north: 400, at: 5)])
    trip.pendingDeparture = PendingDeparture(park: park, until: at(120))
    let driving = TraceRecord(time: at(10), restore: PersistedDetectionState(state: .driving(trip), savedAt: t0, tripID: 4))
    var expected = trip
    expected.pendingDeparture = nil
    XCTAssertEqual(driving.payload, .restore(PersistedDetectionState(state: .driving(expected), savedAt: t0, tripID: 4)))

    for record in [maybe, driving] {
      let line = String(decoding: try TraceFormat.encodeLine(record), as: UTF8.self)
      XCTAssertFalse(line.lowercased().contains("departure"), line)
      XCTAssertFalse(line.contains("1799990000"), "park time absent")
    }
  }

  func testSetTripStartPointRoundTrips() throws {
    let effect = Effect.setTripStartPoint(expectedStart(at: 0))
    let data = try JSONEncoder().encode(effect)
    XCTAssertEqual(try JSONDecoder().decode(Effect.self, from: data), effect)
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

  /// Negative case of the history mapping: a low-confidence automotive blip (phone moved at
  /// the desk, a lift) separated from the real drive by more than 2 min of stationary does
  /// not pull the start earlier, although it is now kept as automotive.
  func testIsolatedLowConfidenceAutomotiveBlipDoesNotPullTheStartEarlier() throws {
    let blip = try XCTUnwrap(DriveStartEstimator.historyActivity(
      automotive: true, walking: false, running: false, cycling: false, stationary: false, lowConfidence: true))
    let still = try XCTUnwrap(DriveStartEstimator.historyActivity(
      automotive: false, walking: false, running: false, cycling: false, stationary: true, lowConfidence: false))
    let drive = try XCTUnwrap(DriveStartEstimator.historyActivity(
      automotive: true, walking: false, running: false, cycling: false, stationary: false, lowConfidence: false))
    let history = [
      ActivitySpan(start: at(600), activity: blip),    // 20 s low-confidence blip
      ActivitySpan(start: at(620), activity: still),   // 160 s stationary (> 2 min)
      ActivitySpan(start: at(780), activity: drive),   // the real drive
    ]
    XCTAssertEqual(DriveStartEstimator.estimateStart(history: history, detectedAt: at(1_200)), at(780))

    // Within the 2 min tolerance the blip would join the run (control).
    let close = [
      ActivitySpan(start: at(600), activity: blip),
      ActivitySpan(start: at(620), activity: still),   // 100 s
      ActivitySpan(start: at(720), activity: drive),
    ]
    XCTAssertEqual(DriveStartEstimator.estimateStart(history: close, detectedAt: at(1_200)), at(600))
  }
}
