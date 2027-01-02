import XCTest
@testable import CarCrumbDetection

/// "Karar günlüğü" (docs/DECISIONS.md, 28 Dec 2026). The shortTrip* reasons: `ShortTripTests`.
final class DecisionLogTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
  private static let day: TimeInterval = 24 * 3600

  private static func fix(at seconds: TimeInterval, speed: Double) -> LocationSample {
    LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 8, speed: speed, timestamp: at(seconds))
  }

  private static let park = ParkPoint(location: fix(at: 0, speed: 0), confidence: .high, parkedAt: at(0))

  private func entry(_ seconds: TimeInterval, _ code: DecisionLogCode = .wakeMotion) -> DecisionLogEntry {
    DecisionLogEntry(at: Self.at(seconds), code: code)
  }

  // MARK: Contract

  func testCodesEqualTheTypeScriptUnion() throws {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<3 { url.deleteLastPathComponent() }
    let source = try String(contentsOf: url.appendingPathComponent("src/CarCrumbDetection.types.ts"), encoding: .utf8)
    let lines = source.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
    let start = try XCTUnwrap(lines.firstIndex(of: "export type DecisionLogCode ="))
    var names: [String] = []
    for line in lines[(start + 1)...] where line.hasPrefix("| '") {
      names.append(line.components(separatedBy: "'")[1])
      if line.hasSuffix(";") { break }
    }
    XCTAssertEqual(names.sorted(), DecisionLogCode.allCases.map(\.rawValue).sorted())
  }

  func testEntryHasOnlyTimeCodeAndTwoNumbers() throws {
    let entry = DecisionLogEntry(at: Self.t0, code: .shortTripTooClose, value: 200, limit: 250)
    let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
    XCTAssertEqual(Set(json.keys), ["at", "code", "value", "limit"])
  }

  // MARK: Numbers

  func testDistanceIsRoundedTo10Metres() throws {
    func value(_ meters: Double) -> Double? {
      DecisionLogEntry(at: Self.t0, code: .shortTripTooClose, value: meters, limit: 250).value
    }
    XCTAssertEqual(value(187.6), 180)
    XCTAssertEqual(value(249.9), 240, "never looks like the limit it missed")
    XCTAssertEqual(value(-12), 0)
    XCTAssertEqual(DecisionLogEntry(at: Self.t0, code: .shortTripTooFewSteps, value: 7).value, 7)
    // Also when read from a file.
    let json = Data(#"{"at":0,"code":"shortTripTooClose","value":187.6}"#.utf8)
    XCTAssertEqual(try JSONDecoder().decode(DecisionLogEntry.self, from: json).value, 180)
  }

  func testParkNumbersAreWholeMetres() {
    func value(_ code: DecisionLogCode, _ meters: Double) -> Double? {
      DecisionLogEntry(at: Self.t0, code: code, value: meters).value
    }
    for code in [DecisionLogCode.parkSavedHigh, .parkSavedLow, .parkSavedUnlinked] {
      XCTAssertEqual(value(code, 4.2), 5, "never better than it was")
    }
    XCTAssertEqual(value(.parkSetManually, 14.4), 14)
    XCTAssertEqual(value(.parkSetManually, 0.3), 0)
  }

  func testParkElevationKeepsItsSignAndOneDecimal() throws {
    func value(_ meters: Double) -> Double? {
      DecisionLogEntry(at: Self.t0, code: .parkElevation, value: meters).value
    }
    XCTAssertEqual(value(-5.84), -5.8)
    XCTAssertEqual(value(3.06), 3.1)
    XCTAssertEqual(value(-0.04)?.sign, .plus, "never shown as -0")
    // Reading it back changes nothing.
    let entry = DecisionLogEntry(at: Self.t0, code: .parkElevation, value: -5.84)
    XCTAssertEqual(try JSONDecoder().decode(DecisionLogEntry.self, from: JSONEncoder().encode(entry)), entry)
  }

  func testNonFiniteNumbersAreDropped() {
    let entry = DecisionLogEntry(at: Self.t0, code: .driveNotConfirmed, value: .infinity, limit: .nan)
    XCTAssertNil(entry.value)
    XCTAssertNil(entry.limit)
  }

  func testUnconfirmedSpeedIsRoundedDownToKmh() {
    let entry = DecisionLogRules.driveNotConfirmed(maxSpeed: 4.99, now: Self.t0) // 17.96 km/h
    XCTAssertEqual(entry, DecisionLogEntry(at: Self.t0, code: .driveNotConfirmed, value: 17, limit: 18))
    XCTAssertNil(DecisionLogRules.driveNotConfirmed(maxSpeed: nil, now: Self.t0).value)
  }

  // MARK: Pruning

  func testKeepsTheNewest200InWriteOrder() {
    var log = DecisionLog()
    for i in 0..<205 { log.append([entry(Double(i))], now: Self.at(Double(i))) }
    XCTAssertEqual(log.entries.count, 200)
    XCTAssertEqual(log.entries.first, entry(5))
    XCTAssertEqual(log.entries.last, entry(204))
  }

  func testDropsEntriesOlderThan7Days() {
    var log = DecisionLog(entries: [entry(0), entry(10)])
    XCTAssertFalse(log.prune(now: Self.at(7 * Self.day)))
    XCTAssertTrue(log.prune(now: Self.at(7 * Self.day + 5)))
    XCTAssertEqual(log.entries, [entry(10)])
  }

  func testClockSetBackKeepsTheWriteOrder() {
    var log = DecisionLog()
    log.append([entry(3600, .wakeVisit)], now: Self.at(3600))
    log.append([entry(0, .drivingStarted)], now: Self.at(0)) // an hour back
    XCTAssertEqual(log.entries.map(\.code), [.wakeVisit, .drivingStarted])
    // Dated a month ahead: does not stay until then.
    log = DecisionLog(entries: [entry(30 * Self.day), entry(0)])
    log.prune(now: Self.at(10))
    XCTAssertEqual(log.entries, [entry(0)])
  }

  func testUnknownCodeSkipsOnlyThatEntry() throws {
    let json = Data(#"{"entries":[{"at":0,"code":"fromTheFuture"},{"at":1,"code":"wakeVisit"}]}"#.utf8)
    XCTAssertEqual(try JSONDecoder().decode(DecisionLog.self, from: json).entries.map(\.code), [.wakeVisit])
  }

  // MARK: State changes

  private func codes(
    _ old: DetectionState, _ new: DetectionState, _ event: DetectionEvent = .tick, effects: [Effect] = [], leftRest: Bool = false
  ) -> [DecisionLogCode] {
    DecisionLogRules.transition(
      from: old, to: new, event: event, effects: effects, leftRestGeofence: leftRest, maxSpeed: 3,
      shortTrip: ShortTripGate(), now: Self.t0).map(\.code)
  }

  func testWakeReasons() {
    let driving = DetectionState.maybeDriving(since: Self.t0, carLink: false)
    let cases: [(DetectionEvent, Bool, DecisionLogCode)] = [
      (.wake(.geofenceExit), false, .wakeParkGeofence),
      (.wake(.geofenceExit), true, .wakeRestGeofence),
      (.wake(.significantLocationChange), false, .wakeSignificantChange),
      (.wake(.visit), false, .wakeVisit),
      (.motion(.automotive, startedAt: nil), false, .wakeMotion),
      (.carLink(connected: true), false, .wakeCarLink),
    ]
    for (event, leftRest, code) in cases {
      XCTAssertEqual(codes(.idle, driving, event, leftRest: leftRest), [code])
      XCTAssertEqual(codes(.parked(Self.park), driving, event, leftRest: leftRest), [code])
      XCTAssertEqual(codes(driving, driving, event, leftRest: leftRest), [], "already awake")
    }
  }

  func testTripStates() {
    let trip = Trip(startedAt: Self.t0, hadCarLink: false)
    let maybeDriving = DetectionState.maybeDriving(since: Self.t0, carLink: false, departure: Self.park)
    let maybeParked = DetectionState.maybeParked(trip: trip, candidate: Self.fix(at: 0, speed: 0), walkingSince: Self.t0)
    let end = Effect.endTrip(status: .uncertain, endedAt: Self.t0)
    let begin = Effect.beginTrip(startedAt: Self.t0)
    XCTAssertEqual(codes(maybeDriving, .driving(trip)), [.drivingStarted])
    XCTAssertEqual(codes(.driving(trip), maybeParked), [.maybeParked])
    XCTAssertEqual(codes(maybeParked, .driving(trip)), [.drivingResumed])
    XCTAssertEqual(codes(.driving(trip), .driving(trip)), [])
    XCTAssertEqual(codes(maybeParked, maybeParked), [])
    // "Kısa durak": a new trip, not the old one resumed.
    XCTAssertEqual(codes(maybeParked, .driving(trip), effects: [end, begin]), [.drivingStarted])
    XCTAssertEqual(codes(.driving(trip), .driving(trip), effects: [end, begin]), [.drivingStarted])
    // The store's results are noted by the engine.
    XCTAssertEqual(codes(maybeParked, .parked(Self.park), effects: [end]), [])
    XCTAssertEqual(codes(maybeDriving, .parked(Self.park), effects: [begin, end]), [])
    // Ended without a park: why.
    var counted = trip
    counted.pedometerAvailable = true
    counted.stopEvidence = StopEvidence(walkedBefore: 90, stepsSinceWalking: 4)
    func stop(_ trip: Trip) -> DetectionState {
      .maybeParked(trip: trip, candidate: Self.fix(at: 0, speed: 0), walkingSince: Self.t0)
    }
    XCTAssertEqual(codes(stop(counted), .idle, effects: [end]), [.parkSkippedTooFewSteps])
    counted.stopEvidence = StopEvidence(walkedBefore: 20, stepsSinceWalking: 40)
    XCTAssertEqual(codes(stop(counted), .idle, effects: [end]), [.parkSkippedShortWalk])
    let linked = Trip(startedAt: Self.t0, hadCarLink: true)
    XCTAssertEqual(codes(.driving(trip), .idle, .stopSteps(since: Self.t0, count: 9), effects: [end]), [.parkSkippedTooFewSteps])
    XCTAssertEqual(codes(.driving(trip), .idle, .stopSteps(since: Self.t0, count: 10), effects: [end]), [.parkSkippedNoStopPoint])
    XCTAssertEqual(codes(.driving(trip), .idle, .stopSteps(since: Self.t0, count: nil), effects: [end]), [.parkSkippedStepsUnknown])
    XCTAssertEqual(codes(.driving(trip), .idle, effects: [end]), [.parkSkippedStepsUnknown])
    XCTAssertEqual(codes(.driving(linked), .idle, effects: [end]), [.parkSkippedNoStopPoint])
    XCTAssertEqual(codes(maybeDriving, .idle).last, .driveNotConfirmed)
    XCTAssertEqual(codes(maybeDriving, .idle).count, 2)
  }
}
