import XCTest
@testable import CarCrumbDetection

/// "Kurtarma" (docs/DECISIONS.md, 28 Dec 2026). Times in minutes after `t0`; no coordinates.
final class MissedTripFinderTests: XCTestCase {
  private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
  private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
  private func entry(_ minutes: Double, _ activity: MotionActivity, low: Bool = false) -> MotionHistoryEntry {
    MotionHistoryEntry(start: at(minutes), activity: activity, lowConfidence: low)
  }
  private func trip(_ start: Double, _ end: Double) -> TripInterval { TripInterval(start: at(start), end: at(end)) }
  private func scan(_ history: [MotionHistoryEntry], from: Double = 0, now: Double = 600) -> MissedTripFinder.Scan {
    MissedTripFinder.scan(history: history, from: at(from), now: at(now))
  }

  // MARK: Candidates

  func testDriveBetweenWalksIsACandidate() {
    let result = scan([entry(0, .stationary), entry(10, .automotive), entry(30, .walking), entry(35, .stationary)])
    XCTAssertEqual(result.candidates, [trip(10, 30)])
    XCTAssertEqual(result.nextMark, at(570))
  }

  func testEntryOrderDoesNotMatter() {
    XCTAssertEqual(scan([entry(30, .walking), entry(10, .automotive)]).candidates, [trip(10, 30)])
  }

  func testEmptyHistory() {
    XCTAssertEqual(scan([]), MissedTripFinder.Scan(candidates: [], nextMark: at(570)))
  }

  func testMinimumAutomotiveTime() {
    XCTAssertEqual(scan([entry(10, .automotive), entry(15, .walking)]).candidates, [trip(10, 15)], "exactly 5 min")
    XCTAssertEqual(scan([entry(10, .automotive), entry(14.9, .walking)]).candidates, [])
    // Interruptions do not count as automotive time: 2 + 2 min driven in an 8 min piece.
    XCTAssertEqual(scan([
      entry(10, .automotive), entry(12, .stationary), entry(16, .automotive), entry(18, .walking),
    ]).candidates, [])
  }

  func testMinimumConfidentTime() {
    XCTAssertEqual(scan([entry(10, .automotive, low: true), entry(40, .walking)]).candidates, [], "low confidence only")
    XCTAssertEqual(scan([
      entry(10, .automotive, low: true), entry(20, .automotive), entry(22.9, .walking),
    ]).candidates, [])
    XCTAssertEqual(scan([
      entry(10, .automotive, low: true), entry(20, .automotive), entry(23, .walking),
    ]).candidates, [trip(10, 23)])
  }

  func testRedLightAndShortStopDoNotSplit() {
    XCTAssertEqual(scan([
      entry(10, .automotive), entry(15, .stationary), entry(17, .automotive), entry(20, .walking),
      entry(25, .automotive), entry(30, .walking),
    ]).candidates, [trip(10, 30)], "exactly 5 min does not split")
  }

  func testLongerInterruptionSplits() {
    XCTAssertEqual(scan([
      entry(10, .automotive), entry(20, .walking), entry(25.1, .automotive), entry(35, .walking),
    ]).candidates, [trip(10, 20), trip(25.1, 35)])
  }

  func testLowConfidenceWalkingStillEndsTheDrive() {
    XCTAssertEqual(scan([entry(10, .automotive), entry(20, .walking, low: true)]).candidates, [trip(10, 20)])
  }

  // MARK: Long gap (phone off)

  func testAutomotiveEntryStretchedOverALongGapIsNotBelieved() {
    // Phone switched off right after the last automotive entry, on again 8 h later.
    let result = scan([
      entry(10, .automotive), entry(20, .stationary), entry(21, .automotive), entry(500, .stationary),
    ])
    XCTAssertEqual(result.candidates, [trip(10, 20)])
    XCTAssertEqual(scan([entry(10, .automotive), entry(500, .stationary)]).candidates, [])
  }

  func testLastEntryIsNotCountedUntilTheEndOfTheQuery() {
    XCTAssertEqual(scan([entry(10, .automotive)]).candidates, [])
  }

  // MARK: Unsettled pieces and the mark

  func testRecentPieceWaitsAndHoldsTheMark() {
    let history = [entry(100, .automotive), entry(120, .walking)]
    let early = scan(history, now: 149)
    XCTAssertEqual(early.candidates, [])
    XCTAssertEqual(early.nextMark, at(100), "scanned again from its start")
    let later = MissedTripFinder.scan(history: history, from: early.nextMark, now: at(150))
    XCTAssertEqual(later.candidates, [trip(100, 120)])
    XCTAssertEqual(later.nextMark, at(120))
  }

  func testDriveInProgressHoldsTheMark() {
    let result = scan([entry(100, .automotive), entry(110, .stationary), entry(111, .automotive)], now: 160)
    XCTAssertEqual(result.candidates, [])
    XCTAssertEqual(result.nextMark, at(100))
  }

  func testPieceTooShortSoFarAlsoHoldsTheMark() {
    XCTAssertEqual(scan([entry(118, .automotive), entry(121, .stationary)], now: 150).nextMark, at(118))
  }

  func testSettledPieceCloseToAnUnsettledOneWaitsForIt() {
    let history = [entry(100, .automotive), entry(115, .walking), entry(122, .automotive), entry(140, .walking)]
    let early = scan(history, now: 160)
    XCTAssertEqual(early.candidates, [], "written alone it would block its neighbour (10 min margin)")
    XCTAssertEqual(early.nextMark, at(100))
    XCTAssertEqual(scan(history, now: 171).candidates, [trip(100, 115), trip(122, 140)])
  }

  func testSettledPieceFarFromAnUnsettledOneIsReported() {
    let result = scan([
      entry(10, .automotive), entry(30, .stationary), entry(100, .automotive), entry(120, .walking),
    ], now: 130)
    XCTAssertEqual(result.candidates, [trip(10, 30)])
    XCTAssertEqual(result.nextMark, at(100))
  }

  func testNothingBeforeTheMarkIsUsedAndTheMarkNeverGoesBack() {
    let history = [entry(0, .automotive), entry(20, .walking)]
    XCTAssertEqual(scan(history, from: 20).candidates, [], "deleted trip stays away")
    XCTAssertEqual(scan(history, from: 17).candidates, [])
    XCTAssertEqual(scan(history, from: 590).nextMark, at(590))
  }

  // MARK: Overlap with recorded trips

  func testOverlapMargin() {
    let candidate = trip(100, 120)
    func kept(_ start: Double, _ end: Double) -> Bool {
      !MissedTripFinder.excluding([candidate], known: [trip(start, end)]).isEmpty
    }
    XCTAssertFalse(kept(105, 110))
    XCTAssertFalse(kept(50, 90.1))
    XCTAssertTrue(kept(50, 90))
    XCTAssertFalse(kept(129.9, 150))
    XCTAssertTrue(kept(130, 150))
    XCTAssertFalse(kept(110, 110), "abandoned trip (ends at its start)")
    XCTAssertEqual(MissedTripFinder.excluding([candidate], known: []), [candidate])
  }

  // MARK: Mark

  func testFirstRunReadsNothing() {
    XCTAssertEqual(MissedTripMark.plan(mark: nil, now: t0), .reset)
  }

  func testPlanScansFromTheMarkAtMostSevenDays() {
    XCTAssertEqual(MissedTripMark.plan(mark: at(-60), now: t0), .scan(from: at(-60)))
    XCTAssertEqual(MissedTripMark.plan(mark: at(-30 * 24 * 60), now: t0), .scan(from: at(-7 * 24 * 60)))
  }

  func testClockSetBackResetsInsteadOfLocking() {
    XCTAssertEqual(MissedTripMark.plan(mark: at(24 * 60), now: t0), .reset)
    XCTAssertEqual(MissedTripMark.plan(mark: at(10), now: t0), .wait, "just moved ahead by a deletion")
    XCTAssertEqual(MissedTripMark.plan(mark: t0, now: t0), .wait)
  }

  func testDeletedTripStaysDeleted() {
    XCTAssertEqual(MissedTripMark.afterDeletingTrip(mark: at(0), endedAt: at(100), now: at(600)), at(110))
    XCTAssertEqual(MissedTripMark.afterDeletingTrip(mark: at(500), endedAt: at(100), now: at(600)), at(500), "never back")
    XCTAssertEqual(MissedTripMark.afterDeletingTrip(mark: at(0), endedAt: at(599), now: at(600)), at(609))
    XCTAssertEqual(MissedTripMark.afterDeletingTrip(mark: at(0), endedAt: at(9000), now: at(600)), at(610), "future end")
    XCTAssertEqual(MissedTripMark.afterDeletingTrip(mark: nil, endedAt: at(100), now: at(600)), at(600))
  }

  func testScanInterval() {
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: nil, now: t0))
    XCTAssertFalse(MissedTripFinder.isScanDue(lastRun: at(-9.9), now: t0))
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: at(-10), now: t0))
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: at(60), now: t0), "clock set back")
  }

  func testSettingsRoundTrip() throws {
    let suite = "carcrumb-tests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MissedTripSettings(defaults: defaults)
    XCTAssertNil(settings.mark)
    settings.mark = t0
    XCTAssertEqual(MissedTripSettings(defaults: defaults).mark, t0)
  }
}
