import XCTest
@testable import CarCrumbDetection

/// "Çok kısa yolculuk" (docs/DECISIONS.md, 28 Dec 2026). Synthetic coordinates only.
final class ShortTripTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

  /// `north` metres north of the market.
  private static func fix(north: Double, at seconds: TimeInterval, accuracy: Double = 8, speed: Double = -1) -> LocationSample {
    LocationSample(latitude: 41.0 + north / 111_195, longitude: -40.0, accuracy: accuracy, speed: speed, timestamp: at(seconds))
  }

  private static let market = ParkPoint(
    location: fix(north: 0, at: -1200, accuracy: 5, speed: 0), confidence: .high, parkedAt: at(-1200))

  private static func entry(_ seconds: TimeInterval, _ activity: MotionActivity, low: Bool = false) -> MotionHistoryEntry {
    MotionHistoryEntry(start: at(seconds), activity: activity, lowConfidence: low)
  }

  /// 90 s of driving, then walking.
  private static let driveHome = [entry(-600, .walking), entry(0, .automotive), entry(90, .walking)]

  /// The engine's part (`process` / `queryShortTrip`) without the sensors: gate → reducer, and
  /// an immediate or a held back answer from the motion history.
  private struct Sim {
    var state: DetectionState = .parked(market)
    var gate = ShortTripGate()
    var history: [MotionHistoryEntry] = []
    var steps: Int? = 40
    var motionAvailable = true
    var answersAtOnce = true
    var queries: [(generation: Int, now: Date)] = []
    var effects: [Effect] = []
    let reducer = DetectionReducer()

    mutating func send(_ event: DetectionEvent, _ seconds: TimeInterval) { process(event, now: at(seconds)) }

    mutating func process(_ event: DetectionEvent, now: Date) {
      let step = gate.admit(event, state: state, now: now, motionAvailable: motionAvailable)
      if step == .hold { return }
      if step == .holdAndQuery { return query(now) }
      let (next, fx) = reducer.reduce(state, event, now: now)
      state = next
      effects += fx
      if step == .reduceAndQuery { query(now) }
    }

    mutating func query(_ now: Date) {
      let generation = gate.beginQuery(now: now)
      queries.append((generation, now))
      if answersAtOnce { answer(generation, asked: now, now: now) }
    }

    mutating func answer(_ generation: Int, asked: Date, now: Date) {
      guard gate.isCurrent(generation), case let .maybeDriving(since, _, departure) = state, let departure else { return }
      let evidence = ShortTripFinder.drive(in: history, after: departure.parkedAt, now: asked).flatMap {
        ShortTripFinder.evidence(
          drive: $0, session: since, departure: departure, fixes: gate.fixes, hadCarLink: gate.linkSeen,
          steps: gate.linkSeen ? nil : steps, timedOut: gate.isHolding)
      }
      guard gate.answer(generation) else { return }
      if let evidence { process(.shortTrip(evidence), now: now) }
      if gate.isHolding, case .maybeDriving = state { process(.tick, now: now) }
    }

    /// Ticks every 15 s, like the engine.
    mutating func tick(from: TimeInterval, through: TimeInterval) {
      for s in stride(from: from, through: through, by: 15) { send(.tick, s) }
    }
  }

  /// Leaves the market's geofence at 30 s; GPS never shows a speed; home is 400 m away.
  private func driveToHome(_ sim: inout Sim, home: Double = 400, accuracy: Double = 8) {
    sim.send(.wake(.geofenceExit), 30)
    sim.send(.motion(.automotive, startedAt: Self.at(0)), 31)
    sim.send(.location(Self.fix(north: 200, at: 45, accuracy: 60)), 45)
    sim.send(.location(Self.fix(north: home, at: 95, accuracy: accuracy)), 95)
  }

  private func assertShortTrip(_ sim: Sim, status: TripStatus, file: StaticString = #filePath, line: UInt = #line) {
    let point = ParkPoint(location: Self.fix(north: 400, at: 95), confidence: .low, parkedAt: Self.at(90))
    XCTAssertEqual(sim.state, .parked(point), file: file, line: line)
    XCTAssertEqual(sim.effects, [
      .startGPS, .stopGPS,
      .beginTrip(startedAt: Self.at(0)),
      .endTrip(status: status, endedAt: Self.at(90)),
      .saveParking(point),
      .setGeofence(center: point.location, radius: 150),
    ], file: file, line: line)
  }

  /// Back at the market's park, GPS off, nothing written.
  private func assertNothing(_ sim: Sim, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(sim.state, .parked(Self.market), file: file, line: line)
    XCTAssertEqual(sim.effects, [.startGPS, .stopGPS], file: file, line: line)
  }

  // MARK: Recorded

  func testMarketToHomeWithoutCarLink() {
    var sim = Sim(history: Self.driveHome)
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 110)
    assertShortTrip(sim, status: .uncertain)
  }

  func testWithCarLinkTheTripIsConfirmedAndTheParkStaysLow() {
    var sim = Sim(history: Self.driveHome, steps: 0) // no steps needed
    sim.send(.carLink(connected: true), 30)
    sim.send(.location(Self.fix(north: 400, at: 95)), 95)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 100) // still connected: no park yet
    XCTAssertEqual(sim.state.name, "MAYBE_DRIVING")
    sim.send(.carLink(connected: false), 105)
    sim.send(.tick, 120)
    assertShortTrip(sim, status: .confirmed)
  }

  func testStepsMayArriveAfterTheWalkingReport() {
    var sim = Sim(history: Self.driveHome, steps: 9)
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 100)
    XCTAssertEqual(sim.state.name, "MAYBE_DRIVING")
    sim.steps = 10
    sim.send(.tick, 115)
    assertShortTrip(sim, status: .uncertain)
  }

  func testDecidedAtTheTimeoutWhenWalkingWasOnlyInTheHistory() {
    var sim = Sim(history: Self.driveHome)
    driveToHome(&sim)
    sim.tick(from: 105, through: 315)
    XCTAssertEqual(sim.state.name, "MAYBE_DRIVING")
    XCTAssertTrue(sim.queries.isEmpty)
    sim.send(.tick, 330)
    assertShortTrip(sim, status: .uncertain)
  }

  func testLostCarLinkNeedsNoWalkingAtTheTimeout() {
    var sim = Sim(history: [Self.entry(0, .automotive), Self.entry(90, .stationary)])
    sim.send(.carLink(connected: true), 30)
    sim.send(.location(Self.fix(north: 400, at: 95)), 95)
    sim.send(.carLink(connected: false), 100)
    sim.tick(from: 105, through: 330)
    assertShortTrip(sim, status: .confirmed)
  }

  // MARK: Not recorded

  func testUnlinkedWithoutWalkingWritesNothing() {
    var sim = Sim(history: [Self.entry(0, .automotive), Self.entry(90, .stationary)])
    driveToHome(&sim)
    sim.tick(from: 105, through: 330)
    assertNothing(sim)
  }

  private func assertNotRecorded(
    _ history: [MotionHistoryEntry], steps: Int? = 40, home: Double = 400, accuracy: Double = 8,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    var sim = Sim(history: history, steps: steps)
    driveToHome(&sim, home: home, accuracy: accuracy)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 110)
    sim.tick(from: 120, through: 330)
    assertNothing(sim, file: file, line: line)
  }

  func testWalkingOrCyclingThereIsNoTrip() {
    assertNotRecorded([Self.entry(-600, .walking)])
    assertNotRecorded([Self.entry(0, .cycling), Self.entry(90, .walking)])
  }

  func testAutomotiveTimeThreshold() {
    assertNotRecorded([Self.entry(31, .automotive), Self.entry(90, .walking)])
    assertNotRecorded([Self.entry(0, .automotive, low: true), Self.entry(90, .walking)])
    XCTAssertNotNil(ShortTripFinder.drive(
      in: [Self.entry(30, .automotive), Self.entry(90, .walking)], after: Self.at(-1200), now: Self.at(100)))
  }

  func testTooNearOrPoorAccuracy() {
    assertNotRecorded(Self.driveHome, home: 255) // 255 - 8 - 5 < 250
    assertNotRecorded(Self.driveHome, accuracy: 21)
  }

  func testWithoutStepsTheUserMaySitInABus() {
    assertNotRecorded(Self.driveHome, steps: 9)
  }

  func testAutomotiveFromBeforeTheParkIsTheOldTrip() {
    assertNotRecorded([Self.entry(-1300, .automotive), Self.entry(-1100, .walking)])
    // Began before the last trip's end, went on a little after it.
    XCTAssertNil(ShortTripFinder.drive(
      in: [Self.entry(-10, .automotive), Self.entry(90, .walking)], after: Self.at(0), now: Self.at(100)))
  }

  func testWithoutMotionPermissionNothingChanges() {
    var sim = Sim(history: Self.driveHome, motionAvailable: false)
    driveToHome(&sim)
    sim.tick(from: 105, through: 315)
    sim.send(.tick, 330)
    assertNothing(sim)
    XCTAssertTrue(sim.queries.isEmpty)
  }

  func testFromIdleThereIsNoQuery() {
    var sim = Sim(state: .idle, history: Self.driveHome)
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 110)
    sim.send(.tick, 330)
    XCTAssertEqual(sim.state, .idle)
    XCTAssertTrue(sim.queries.isEmpty)
  }

  // MARK: Red light

  func testRedLightThenDrivingOnIsOneNormalTrip() {
    var sim = Sim(history: [Self.entry(0, .automotive)]) // still automotive while waiting
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(100)), 105) // false report
    sim.tick(from: 110, through: 155)
    // Now the history has the false walking too, but no steps were taken.
    sim.history = Self.driveHome
    sim.steps = 2
    sim.send(.tick, 170)
    sim.send(.location(Self.fix(north: 450, at: 180, speed: 9)), 180)
    XCTAssertEqual(sim.state.name, "DRIVING")
    XCTAssertEqual(sim.effects.filter(\.isBeginTrip).count, 1)
    XCTAssertFalse(sim.effects.contains(where: \.isEndTrip))
  }

  // MARK: Late and missing answers

  func testAnswerAfterDrivingBeganIsDropped() throws {
    var sim = Sim(history: Self.driveHome, answersAtOnce: false)
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 110)
    let query = try XCTUnwrap(sim.queries.first)
    sim.send(.location(Self.fix(north: 450, at: 112, speed: 9)), 112)
    let before = sim.state
    sim.answer(query.generation, asked: query.now, now: Self.at(113))
    XCTAssertEqual(sim.state, before)
    XCTAssertFalse(sim.effects.contains(where: \.isEndTrip))
  }

  func testAnswerAfterAnEditIsDropped() throws {
    var sim = Sim(history: Self.driveHome, answersAtOnce: false)
    driveToHome(&sim)
    sim.send(.motion(.walking, startedAt: Self.at(90)), 110)
    let query = try XCTUnwrap(sim.queries.first)
    sim.gate.invalidateQuery() // a trip was deleted
    sim.answer(query.generation, asked: query.now, now: Self.at(111))
    XCTAssertEqual(sim.effects, [.startGPS])
    sim.gate.reset() // "Geçmişi sil"
    XCTAssertFalse(sim.gate.isCurrent(query.generation))
  }

  func testReducerIgnoresEvidenceOfAnotherSession() {
    let evidence = ShortTripEvidence(
      session: Self.at(30), startedAt: Self.at(0), endedAt: Self.at(90), park: Self.fix(north: 400, at: 95), hadCarLink: false)
    let reducer = DetectionReducer()
    let trip = Trip(startedAt: Self.at(100), hadCarLink: false)
    for state in [DetectionState.idle, .parked(Self.market), .driving(trip),
                  .maybeDriving(since: Self.at(100), carLink: false, departure: Self.market),
                  .maybeDriving(since: Self.at(30), carLink: true, departure: Self.market)] {
      let (next, effects) = reducer.reduce(state, .shortTrip(evidence), now: Self.at(110))
      XCTAssertEqual(next, state)
      XCTAssertEqual(effects, [])
    }
  }

  func testWithoutAnAnswerTheTimeoutIsOnlyDelayedBriefly() {
    var sim = Sim(history: Self.driveHome, answersAtOnce: false)
    driveToHome(&sim)
    sim.send(.tick, 330)
    XCTAssertEqual(sim.state.name, "MAYBE_DRIVING", "waits for the history")
    sim.send(.location(Self.fix(north: 400, at: 335)), 335)
    XCTAssertEqual(sim.queries.count, 1)
    sim.send(.tick, 345)
    assertNothing(sim)
  }

  func testDrivingSpeedWhileWaitingStillBeginsANormalTrip() {
    var sim = Sim(history: Self.driveHome, answersAtOnce: false)
    driveToHome(&sim)
    sim.send(.tick, 330)
    sim.send(.location(Self.fix(north: 450, at: 333, speed: 9)), 333)
    XCTAssertEqual(sim.state.name, "DRIVING")
  }

  // MARK: Kurtarma, trace

  func testTheSameDriveIsNotRecoveredLater() {
    let drive = TripInterval(start: Self.at(0), end: Self.at(90))
    XCTAssertEqual(MissedTripFinder.excluding([TripInterval(start: Self.at(0), end: Self.at(400))], known: [drive]), [])
  }

  func testWholeTripIsNotAShortStopSplit() {
    let begin = Effect.beginTrip(startedAt: Self.at(0))
    let end = Effect.endTrip(status: .uncertain, endedAt: Self.at(90))
    XCTAssertTrue([begin, end].isWholeTrip)
    XCTAssertFalse([begin, end].isShortStopSplit)
    XCTAssertTrue([end, begin].isShortStopSplit)
    XCTAssertFalse([end, begin].isWholeTrip)
    XCTAssertFalse([begin].isWholeTrip)
  }

  func testTraceReplaysTheShortTrip() throws {
    let data = try Data(contentsOf: TraceReplayerTests.tracesDir.appendingPathComponent("synthetic_market_to_home_90s.jsonl"))
    let records = try TraceFormat.decodeLines(data)
    let result = TraceReplayer().replay(records)
    XCTAssertEqual(result.transitions.map(\.to), ["MAYBE_DRIVING", "PARKED"])
    guard case let .parked(point) = result.finalState else { return XCTFail("expected PARKED") }
    XCTAssertEqual(point.confidence, .low)
    XCTAssertEqual(point.parkedAt, Self.at(90))
    XCTAssertTrue(result.effects.isWholeTrip)
    for record in records {
      XCTAssertEqual(try TraceFormat.decodeLines(try TraceFormat.encodeLine(record)), [record])
    }

    let report = TraceReport.analyze(records)
    XCTAssertEqual(report.trips.map(\.origin), ["shortTrip"])
    XCTAssertEqual(report.trips.first?.status, "uncertain")
    XCTAssertEqual(report.trips.first?.park?.confidence, "low")
  }
}
