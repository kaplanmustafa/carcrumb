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
    XCTAssertEqual(result.candidates, [], "the 10 min before it belong to the same doubtful drive")
    XCTAssertEqual(scan([entry(10, .automotive), entry(500, .stationary)]).candidates, [])
  }

  func testPiecesNextToAnUnbelievableEntryAreNotTwoShortTrips() {
    // 100-170 is one 70 min entry; 10 min drives on both sides, 2 and 5 min away.
    XCTAssertEqual(scan([
      entry(88, .automotive), entry(98, .stationary), entry(100, .automotive), entry(170, .stationary),
      entry(175, .automotive), entry(185, .walking),
    ]).candidates, [])
  }

  func testPieceFartherFromAnUnbelievableEntryIsStillFound() {
    XCTAssertEqual(scan([
      entry(80, .automotive), entry(90, .stationary), entry(100, .automotive), entry(170, .stationary),
      entry(176, .automotive), entry(186, .walking),
    ]).candidates, [trip(80, 90), trip(176, 186)])
  }

  func testEntryOfExactlyOneHourIsBelieved() {
    XCTAssertEqual(scan([entry(100, .automotive), entry(160, .walking)]).candidates, [trip(100, 160)])
    XCTAssertEqual(scan([entry(100, .automotive), entry(160 + 1.0 / 60, .walking)]).candidates, [], "one second more")
  }

  /// The rest of a trip that detection caught only partly is not recovered (docs/DECISIONS.md).
  func testRestOfAPartlyRecordedTripIsDropped() {
    let found = scan([
      entry(20, .automotive), entry(55, .stationary), entry(57, .automotive), entry(90, .walking),
    ]).candidates
    XCTAssertEqual(found, [trip(20, 90)])
    XCTAssertEqual(MissedTripFinder.excluding(found, known: [trip(20, 40)]), [])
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

  // MARK: Ledger

  func testScanStartsAtTheMarkAtMostSevenDaysBack() {
    XCTAssertEqual(MissedTripLedger(mark: at(-60)).scanStart(now: t0), at(-60))
    XCTAssertEqual(MissedTripLedger(mark: t0).scanStart(now: t0), t0)
    XCTAssertEqual(MissedTripLedger(mark: at(-30 * 24 * 60)).scanStart(now: t0), at(-7 * 24 * 60))
  }

  func testClockSetBackAsksForAReset() {
    XCTAssertNil(MissedTripLedger(mark: at(1)).scanStart(now: t0))
  }

  func testDeletedTripStaysDeletedWithoutSkippingUnscannedDays() {
    let history = [entry(10, .automotive), entry(30, .walking), entry(200, .automotive), entry(220, .walking)]
    var ledger = MissedTripLedger(mark: at(0))
    ledger.addDeleted(trip(200, 218), now: at(600))
    XCTAssertEqual(ledger.scanStart(now: at(600)), at(0), "a deletion does not move the mark")
    let found = scan(history).candidates
    XCTAssertEqual(found, [trip(10, 30), trip(200, 220)])
    XCTAssertEqual(MissedTripFinder.excluding(found, known: ledger.deleted), [trip(10, 30)])
  }

  func testDeletedTripsAreForgottenAfterSevenDays() {
    let week = 7.0 * 24 * 60
    var ledger = MissedTripLedger(mark: at(0), deleted: [trip(0, 20)])
    ledger.addDeleted(trip(week, week + 10), now: at(week + 29))
    XCTAssertEqual(ledger.deleted, [trip(0, 20), trip(week, week + 10)], "kept while the margin reaches the scan window")
    ledger.prune(now: at(week + 31))
    XCTAssertEqual(ledger.deleted, [trip(week, week + 10)])
  }

  /// The engine prunes and saves whenever it loads the ledger, also when no scan follows
  /// (motion permission not asked yet).
  func testPruneReportsWhetherTheLedgerChanged() {
    let week = 7.0 * 24 * 60
    var ledger = MissedTripLedger(mark: at(0), deleted: [trip(0, 20), trip(500, 520)])
    XCTAssertFalse(ledger.prune(now: at(600)))
    XCTAssertTrue(ledger.prune(now: at(week + 31)))
    XCTAssertEqual(ledger, MissedTripLedger(mark: at(0), deleted: [trip(500, 520)]), "the mark stays")
    XCTAssertFalse(ledger.prune(now: at(week + 31)))
  }

  func testScanInterval() {
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: nil, now: t0))
    XCTAssertFalse(MissedTripFinder.isScanDue(lastRun: at(-9.9), now: t0))
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: at(-10), now: t0))
    XCTAssertTrue(MissedTripFinder.isScanDue(lastRun: at(60), now: t0), "clock set back")
  }
}
