import Foundation
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

/// "Kurtarma" ledger file: dates only. A missing file and an unreadable one must not be mixed
/// up: the first starts from now, the second must leave everything as it is.
final class MissedTripLedgerFileTests: TemporaryDirectoryTestCase {
  private func makeFile() -> MissedTripLedgerFile {
    let dir = directory!
    return MissedTripLedgerFile(directoryProvider: { dir })
  }

  private var fileURL: URL { directory.appendingPathComponent(MissedTripLedgerFile.fileName) }

  func testRoundTripAndDelete() throws {
    let file = makeFile()
    XCTAssertEqual(file.load(), .missing)
    let ledger = MissedTripLedger(
      mark: StoreFixtures.date(500), deleted: [TripInterval(start: StoreFixtures.date(0), end: StoreFixtures.date(100))])
    try file.save(ledger)
    XCTAssertEqual(makeFile().load(), .ledger(ledger))
    try file.delete()
    XCTAssertEqual(file.load(), .missing)
    try file.delete() // no file: no error
  }

  func testDamagedFileCountsAsMissing() throws {
    try Data("not json".utf8).write(to: fileURL)
    XCTAssertEqual(makeFile().load(), .missing)
  }

  func testUnreadableIsNotMissing() throws {
    struct Locked: Error {}
    XCTAssertEqual(MissedTripLedgerFile(directoryProvider: { throw Locked() }).load(), .unreadable)
    // A path that exists but cannot be read as a file.
    try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
    XCTAssertEqual(makeFile().load(), .unreadable)
  }
}
