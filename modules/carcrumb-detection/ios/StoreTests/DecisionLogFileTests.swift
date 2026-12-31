import Foundation
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

/// "Karar günlüğü" file and the store results it is fed with.
final class DecisionLogFileTests: TemporaryDirectoryTestCase {
  private struct Locked: Error {}
  private final class Box { var locked = true }

  private let now = StoreFixtures.date(1_000)
  private var fileURL: URL { directory.appendingPathComponent(DecisionLogFile.fileName) }

  private func makeFile(_ box: Box? = nil) -> DecisionLogFile {
    let dir = directory!
    return DecisionLogFile(directoryProvider: {
      if box?.locked == true { throw Locked() }
      return dir
    })
  }

  private func entry(_ offset: TimeInterval, _ code: DecisionLogCode) -> DecisionLogEntry {
    DecisionLogEntry(at: StoreFixtures.date(offset), code: code)
  }

  private func write(_ entries: [DecisionLogEntry]) {
    let file = makeFile()
    file.append(entries, now: now)
    file.saveIfNeeded(now: now)
  }

  func testNoFileThenNewestFirstAcrossProcesses() {
    XCTAssertEqual(makeFile().entries(now: now), [])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "reading writes nothing")
    write([entry(0, .engineStarted), entry(1, .wakeVisit)])
    write([entry(2, .drivingStarted)])
    XCTAssertEqual(makeFile().entries(now: now).map(\.code), [.drivingStarted, .wakeVisit, .engineStarted])
  }

  func testDamagedFileStartsOver() throws {
    try Data("not json".utf8).write(to: fileURL)
    write([entry(0, .engineStarted)])
    XCTAssertEqual(makeFile().entries(now: now).map(\.code), [.engineStarted])
  }

  func testWhileLockedEntriesWaitAndTheOldFileIsKept() {
    write([entry(0, .engineStarted)])
    let box = Box()
    let file = makeFile(box)
    file.append([entry(1, .wakeVisit)], now: now)
    file.saveIfNeeded(now: now)
    XCTAssertEqual(file.entries(now: now).map(\.code), [.wakeVisit])
    XCTAssertEqual(makeFile().entries(now: now).map(\.code), [.engineStarted], "not overwritten")
    box.locked = false
    file.saveIfNeeded(now: now)
    XCTAssertEqual(makeFile().entries(now: now).map(\.code), [.wakeVisit, .engineStarted])
  }

  func testNothingNewWritesNothing() throws {
    let file = makeFile()
    file.append([entry(0, .engineStarted)], now: now)
    file.saveIfNeeded(now: now)
    try FileManager.default.removeItem(at: fileURL)
    file.saveIfNeeded(now: now)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
  }

  func testDeleteEmptiesMemoryAndFile() throws {
    write([entry(0, .engineStarted)])
    let file = makeFile() // not loaded yet
    file.append([entry(1, .wakeVisit)], now: now)
    try file.deleteAll()
    XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    file.saveIfNeeded(now: now)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "nothing pending comes back")
    XCTAssertEqual(file.entries(now: now), [])
    try file.deleteAll() // no file: no error
  }

  func testFailedDeleteThrowsAndOldEntriesDoNotComeBack() {
    write([entry(0, .engineStarted)])
    let box = Box()
    let file = makeFile(box)
    XCTAssertThrowsError(try file.deleteAll())
    box.locked = false
    XCTAssertEqual(file.entries(now: now), [])
    file.append([entry(1, .wakeVisit)], now: now)
    file.saveIfNeeded(now: now)
    XCTAssertEqual(makeFile().entries(now: now).map(\.code), [.wakeVisit])
  }

  // MARK: Store results

  func testResultCodes() {
    XCTAssertEqual(StoreWriteResult.trip(.confirmed, written: true).logCode, .tripSavedConfirmed)
    XCTAssertEqual(StoreWriteResult.trip(.uncertain, written: true).logCode, .tripSavedUncertain)
    XCTAssertEqual(StoreWriteResult.trip(.confirmed, written: false).logCode, .storeFailed)
    XCTAssertEqual(StoreWriteResult.parking(.high, unlinked: false, outcome: .inserted, accuracy: 8).logCode, .parkSavedHigh)
    XCTAssertEqual(StoreWriteResult.parking(.low, unlinked: false, outcome: .replaced, accuracy: 8).logCode, .parkSavedLow)
    XCTAssertEqual(StoreWriteResult.parking(.low, unlinked: true, outcome: .inserted, accuracy: 8).logCode, .parkSavedUnlinked)
    XCTAssertEqual(StoreWriteResult.parking(.low, unlinked: false, outcome: .keptHigherConfidence, accuracy: 8).logCode, .parkNotSaved)
    XCTAssertEqual(StoreWriteResult.parking(.high, unlinked: false, outcome: nil, accuracy: 8).logCode, .storeFailed)
  }

  func testOnlyAWrittenParkHasItsGPSError() {
    func value(_ outcome: ParkingWriteOutcome?, _ accuracy: Double) -> Double? {
      StoreWriteResult.parking(.high, unlinked: false, outcome: outcome, accuracy: accuracy).logValue
    }
    XCTAssertEqual(value(.inserted, 8), 8)
    XCTAssertEqual(value(.replaced, 8), 8)
    XCTAssertNil(value(.keptManual, 8))
    XCTAssertNil(value(nil, 8))
    XCTAssertNil(value(.inserted, -1), "invalid accuracy")
    XCTAssertNil(StoreWriteResult.trip(.confirmed, written: true).logValue)
  }

  func testDeferredWritesAreReportedAtTheReplayInOrder() throws {
    let box = Box()
    let dir = directory!
    let store = GRDBDetectionStore(directoryProvider: {
      if box.locked { throw Locked() }
      return dir
    })
    var results: [StoreWriteResult] = []
    store.setDeferredWriteHandler { results.append($0) }
    let linked = try store.saveClosedTrip(
      startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(0), endedAt: StoreFixtures.date(600), status: .confirmed)
    XCTAssertThrowsError(try store.saveParking(StoreFixtures.park(600, .high), tripID: linked))
    let uncertain = try store.saveClosedTrip(
      startedAt: StoreFixtures.date(1_000), detectedAt: StoreFixtures.date(1_000), endedAt: StoreFixtures.date(1_600), status: .uncertain)
    XCTAssertThrowsError(try store.saveParking(StoreFixtures.park(1_600, .low), tripID: uncertain))
    XCTAssertEqual(results, [])

    box.locked = false
    _ = try store.lastParking()
    XCTAssertEqual(results.map(\.logCode), [.tripSavedConfirmed, .parkSavedHigh, .tripSavedUncertain, .parkSavedUnlinked])
    XCTAssertEqual(results.map(\.logValue), [nil, 8, nil, 8])
    // Live writes are not reported here.
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(2_000))
    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(2_600))
    XCTAssertEqual(results.count, 4)
  }
}
