import XCTest
@testable import CarCrumbDetection

/// "Kat tahmini" (docs/DECISIONS.md): only measured, for the "Karar günlüğü".
/// Synthetic coordinates only (41.0±0.1 / -40.0±0.1).
final class ParkElevationTrackerTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

  private func fix(_ seconds: TimeInterval, accuracy: Double = 8, speed: Double = 5) -> LocationSample {
    LocationSample(latitude: 41.0, longitude: -40.0, accuracy: accuracy, speed: speed, timestamp: at(seconds))
  }

  /// One reading per second in `range`, `meters` as a function of the second.
  private func read(_ tracker: inout ParkElevationTracker, _ range: ClosedRange<Int>, _ meters: (Int) -> Double) {
    for s in range { tracker.addReading(meters(s), at: at(Double(s))) }
  }

  private func addFix(_ tracker: inout ParkElevationTracker, _ seconds: TimeInterval, accuracy: Double = 8) {
    tracker.addFix(fix(seconds, accuracy: accuracy), goodAccuracy: 20)
  }

  /// Entrance at 100 s (level 2 m), 6 m down until 160 s, parked there.
  private func garage() -> ParkElevationTracker {
    var tracker = ParkElevationTracker()
    read(&tracker, 0...100) { _ in 2 }
    addFix(&tracker, 90)
    addFix(&tracker, 100)
    read(&tracker, 101...200) { s in 2 - min(Double(s - 100) / 10, 6) }
    addFix(&tracker, 130, accuracy: 65) // no good fix inside
    return tracker
  }

  private func assertElevation(
    _ value: Double?, _ expected: Double, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(try XCTUnwrap(value, file: file, line: line), expected, accuracy: 0.001, file: file, line: line)
  }

  // MARK: Value

  func testDownIntoACarPark() throws {
    try assertElevation(garage().elevation(walkingSince: at(190)), -6)
  }

  func testOpenAirIsZero() throws {
    var tracker = ParkElevationTracker()
    for s in 0...120 {
      tracker.addReading(-3, at: at(Double(s)))
      addFix(&tracker, Double(s))
    }
    try assertElevation(tracker.elevation(walkingSince: at(110)), 0)
  }

  /// The walking start is reported 60 s late: the stairs and the fixes outside do not count.
  func testLateWalkingReportUsesTheWalkingStart() throws {
    var tracker = garage()
    read(&tracker, 201...260) { s in -4 + Double(s - 200) / 10 }
    addFix(&tracker, 255)
    addFix(&tracker, 260)
    try assertElevation(tracker.elevation(walkingSince: at(200)), -6)
  }

  /// Walking, then the same trip goes on one level deeper.
  func testDrivingOnMeasuresTheNextStop() throws {
    var tracker = garage()
    try assertElevation(tracker.elevation(walkingSince: at(190)), -6)
    read(&tracker, 201...300) { s in -4 - min(Double(s - 200) / 10, 3) }
    try assertElevation(tracker.elevation(walkingSince: at(290)), -9)
  }

  func testWithoutGoodFixThereIsNoValue() {
    var tracker = ParkElevationTracker()
    read(&tracker, 0...60) { _ in 0 }
    addFix(&tracker, 10, accuracy: 35)
    addFix(&tracker, 20, accuracy: -1)
    XCTAssertNil(tracker.elevation(walkingSince: at(50)))
    addFix(&tracker, 55) // after the walking start
    XCTAssertNil(tracker.elevation(walkingSince: at(50)))
  }

  func testReadingGapGivesNoValue() throws {
    var tracker = ParkElevationTracker()
    read(&tracker, 0...100) { _ in 0 }
    addFix(&tracker, 100)
    try assertElevation(tracker.elevation(walkingSince: at(105)), 0)
    XCTAssertNil(tracker.elevation(walkingSince: at(106)), "no reading for 6 s")
    // A gap at the entrance: not measured against an older fix instead.
    addFix(&tracker, 150)
    read(&tracker, 160...200) { _ in -3 }
    XCTAssertNil(tracker.elevation(walkingSince: at(190)))
  }

  // MARK: Sessions

  func testResetForgetsEverything() {
    var tracker = garage()
    tracker.reset()
    XCTAssertEqual(tracker.entryCount, 0)
    XCTAssertNil(tracker.elevation(walkingSince: at(190)))
  }

  func testNextTripNeedsItsOwnFix() throws {
    var tracker = garage()
    tracker.beginNextTrip()
    read(&tracker, 201...260) { _ in -4 }
    XCTAssertNil(tracker.elevation(walkingSince: at(250)))
    addFix(&tracker, 260)
    read(&tracker, 261...300) { _ in -7 }
    try assertElevation(tracker.elevation(walkingSince: at(290)), -3)
  }

  func testClockSetBackStartsAgain() throws {
    var tracker = garage()
    tracker.addReading(-4, at: at(198)) // small step: skipped
    try assertElevation(tracker.elevation(walkingSince: at(190)), -6)
    tracker.addReading(-4, at: at(50))
    XCTAssertEqual(tracker.entryCount, 1)
  }

  func testMemoryIsBounded() {
    var tracker = ParkElevationTracker()
    for s in 0..<8000 {
      tracker.addReading(0, at: at(Double(s) / 10)) // 10 per second
      addFix(&tracker, Double(s) / 10)
    }
    XCTAssertEqual(tracker.entryCount, 2 * ParkElevationTracker.maxEntries)
    tracker.addReading(0, at: at(100_000))
    XCTAssertEqual(tracker.entryCount, ParkElevationTracker.maxEntries + 1, "readings older than the window are gone")
  }

  // MARK: Which walking start

  func testWalkingStartOfTheWrittenPark() {
    var trip = Trip(startedAt: at(0), hadCarLink: true)
    let park = ParkPoint(location: fix(100, speed: 0), confidence: .high, parkedAt: at(100))
    let end = Effect.endTrip(status: .confirmed, endedAt: at(200))
    let saved = [Effect.stopGPS, end, .saveParking(park)]
    let split = [end, Effect.saveParking(park), .beginTrip(startedAt: at(400))]
    func start(_ old: DetectionState, _ event: DetectionEvent, _ effects: [Effect]) -> Date? {
      ParkElevationTracker.walkingStart(from: old, event: event, effects: effects, now: at(500))
    }
    func stopped(_ trip: Trip) -> DetectionState { .maybeParked(trip: trip, candidate: fix(100, speed: 0), walkingSince: at(190)) }

    XCTAssertEqual(start(stopped(trip), .tick, saved), at(190))
    XCTAssertEqual(start(stopped(trip), .location(fix(450)), split), at(190))
    XCTAssertEqual(start(.driving(trip), .motion(.walking, startedAt: at(180)), saved), at(180))
    XCTAssertEqual(start(.driving(trip), .motion(.walking), saved), at(500))
    XCTAssertNil(start(.driving(trip), .tick, saved), "stationary timeout: walking never seen")
    XCTAssertNil(start(.maybeDriving(since: at(0), carLink: false), .tick, saved))

    trip.pendingStop = PendingStop(candidate: fix(50, speed: 0), walkingSince: at(60), endedAt: at(170))
    XCTAssertEqual(start(.driving(trip), .location(fix(450)), split), at(60))
    XCTAssertEqual(start(stopped(trip), .location(fix(450)), split), at(60))
    XCTAssertEqual(start(stopped(trip), .tick, saved), at(190), "a park at the current stop")
  }

  func testOnlyAReductionWithAParkHasAValue() throws {
    let tracker = garage()
    let trip = Trip(startedAt: at(0), hadCarLink: true)
    let old = DetectionState.maybeParked(trip: trip, candidate: fix(100), walkingSince: at(190))
    let park = ParkPoint(location: fix(100), confidence: .low, parkedAt: at(100))
    try assertElevation(tracker.elevation(from: old, event: .tick, effects: [.stopGPS, .saveParking(park)], now: at(300)), -6)
    XCTAssertNil(tracker.elevation(from: old, event: .tick, effects: [.stopGPS], now: at(300)))
  }
}
