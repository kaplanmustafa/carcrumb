import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// "Kurtarma" (docs/DECISIONS.md, 28 Dec 2026): `saveRecoveredTrips` and what the manual edits do
// with a recovered trip. Same scenarios against both stores. Synthetic coordinates only
// (41.0±0.1 / -40.0±0.1).

enum RecoveredTripScenarios {
  typealias F = ManualEditFixtures
  static let now = StoreFixtures.date(100_000)

  static func interval(_ start: TimeInterval, _ end: TimeInterval) -> TripInterval {
    TripInterval(start: StoreFixtures.date(start), end: StoreFixtures.date(end))
  }

  static func row(_ store: DetectionStore, _ id: Int64) throws -> StoredTrip {
    try XCTUnwrap(try store.trips(limit: 100).first { $0.id == id })
  }

  static func writesClosedRecoveredTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try F.trip(store, at: 0, park: (.high, 41.02))
    let parks = try store.recentParkings()
    let ids = try store.saveRecoveredTrips([interval(5000, 6000)], now: now)
    XCTAssertEqual(ids.count, 1, file: file, line: line)
    let trip = try row(store, ids[0])
    XCTAssertEqual(trip.status, .recovered, file: file, line: line)
    XCTAssertEqual(trip.source, .auto, file: file, line: line)
    XCTAssertEqual(trip.startedAt, StoreFixtures.date(5000), file: file, line: line)
    XCTAssertEqual(trip.detectedAt, StoreFixtures.date(5000), file: file, line: line)
    XCTAssertEqual(trip.endedAt, StoreFixtures.date(6000), file: file, line: line)
    XCTAssertNil(trip.distanceMeters, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: ids[0]), [], file: file, line: line)
    XCTAssertEqual(try store.recentParkings(), parks, "the current park is unchanged", file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.tripID, car, file: file, line: line)
    XCTAssertNil(try store.carDeviceSuggestion(), file: file, line: line)
  }

  static func neverTwiceAndNeverOverARecordedTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 10_000) // ends at 10 600
    let found = [interval(5000, 6000), interval(11_100, 12_000), interval(11_300, 12_500)]
    let ids = try store.saveRecoveredTrips(found, now: now)
    XCTAssertEqual(ids.count, 2, "only the one within 10 min of the recorded trip is refused", file: file, line: line)
    XCTAssertEqual(try store.saveRecoveredTrips(found, now: now), [], "a repeated scan adds nothing", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).count, 3, file: file, line: line)
  }

  static func neighboursOfOneScanAreBothWritten(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let ids = try store.saveRecoveredTrips([interval(6400, 7000), interval(5000, 6000)], now: now)
    XCTAssertEqual(ids.count, 2, "6:40 min apart: two pieces of the same scan", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.startedAt), [6400, 5000].map(StoreFixtures.date), file: file, line: line)
  }

  static func openTripAndInvalidIntervalsAreRefused(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(try store.saveRecoveredTrips([], now: now), [], file: file, line: line)
    XCTAssertEqual(try store.saveRecoveredTrips([interval(6000, 6000), interval(7000, 6500)], now: now), [], file: file, line: line)
    _ = try store.beginTrip(startedAt: StoreFixtures.date(20_000)) // lasts until now
    XCTAssertEqual(try store.saveRecoveredTrips([interval(50_000, 51_000)], now: now), [], file: file, line: line)
    XCTAssertEqual(try store.saveRecoveredTrips([interval(5000, 6000)], now: now).count, 1, file: file, line: line)
  }

  static func listedByStartTime(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 10_000)
    let b = try F.trip(store, at: 30_000)
    let ids = try store.saveRecoveredTrips(
      [interval(1000, 2000), interval(20_000, 21_000), interval(50_000, 51_000)], now: now)
    XCTAssertEqual(ids.count, 3, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [ids[2], b, ids[1], a, ids[0]], file: file, line: line)
    let next = try F.trip(store, at: 60_000)
    XCTAssertEqual(try store.trips(limit: 1).map(\.id), [next], file: file, line: line)
  }

  static func confirmUnconfirmDelete(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let ids = try store.saveRecoveredTrips([interval(5000, 6000), interval(20_000, 21_000)], now: now)
    let confirmed = try store.setTripConfirmed(tripID: ids[0], confirmed: true)
    XCTAssertEqual(try row(store, ids[0]).status, .confirmed, file: file, line: line)
    XCTAssertNil(confirmed.currentParking, "no park is invented", file: file, line: line)
    try store.setTripConfirmed(tripID: ids[1], confirmed: false)
    XCTAssertEqual(try row(store, ids[1]).status, .uncertain, file: file, line: line)

    let deleted = try store.deleteTrip(tripID: ids[0])
    XCTAssertEqual(deleted.deletedTrip, interval(5000, 6000), "remembered by the recovery ledger", file: file, line: line)
    XCTAssertFalse(deleted.deletedNewestTrip, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [ids[1]], file: file, line: line)
    XCTAssertTrue(try store.deleteTrip(tripID: ids[1]).deletedNewestTrip, file: file, line: line)
  }

  static func splitRefusedMergeKeepsRecovered(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let id = try XCTUnwrap(try store.saveRecoveredTrips([interval(5000, 6000)], now: now).first)
    XCTAssertThrowsError(try store.splitTrip(tripID: id, pointIndex: 1), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .invalidSplitPoint, file: file, line: line)
    }
    let next = try F.trip(store, at: 7000, park: (.high, 41.03))
    let merged = try store.mergeTrips(id, next)
    XCTAssertEqual(merged.tripID, next, file: file, line: line)
    let trip = try row(store, next)
    XCTAssertEqual(trip.status, .recovered, "out of statistics until confirmed", file: file, line: line)
    XCTAssertEqual(trip.startedAt, StoreFixtures.date(5000), file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, next, file: file, line: line)
  }

  /// Newest trip recovered, i.e. not confirmed: the user's pin is not bound to it, so a later
  /// "Benim aracım değildi" or delete cannot take the pin away.
  static func manualParkIsNotBoundToRecoveredTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let id = try XCTUnwrap(try store.saveRecoveredTrips([interval(95_000, 97_000)], now: now).first)
    let park = try store.setManualParking(latitude: 41.05, longitude: -40.02, now: now)
    XCTAssertNil(park.tripID, file: file, line: line)
    XCTAssertThrowsError(try store.setManualParking(latitude: 41.05, longitude: -40.02, tripID: id, now: now), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .notNewestTrip, file: file, line: line)
    }
    try store.setTripConfirmed(tripID: id, confirmed: false)
    try store.deleteTrip(tripID: id)
    XCTAssertEqual(try store.lastParking()?.latitude, 41.05, file: file, line: line)
  }

  static func deleteAllHistoryRemovesThem(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    _ = try store.saveRecoveredTrips([interval(5000, 6000)], now: now)
    try store.deleteAllHistory()
    XCTAssertEqual(try store.trips(limit: 10).count, 0, file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try writesClosedRecoveredTrip(make())
    try neverTwiceAndNeverOverARecordedTrip(make())
    try neighboursOfOneScanAreBothWritten(make())
    try openTripAndInvalidIntervalsAreRefused(make())
    try listedByStartTime(make())
    try confirmUnconfirmDelete(make())
    try splitRefusedMergeKeepsRecovered(make())
    try manualParkIsNotBoundToRecoveredTrip(make())
    try deleteAllHistoryRemovesThem(make())
  }
}

final class InMemoryRecoveredTripTests: XCTestCase {
  /// Scan, write, delete, scan again: nothing comes back although the mark did not move.
  func testDeletedRecoveredTripIsNotFoundByTheNextScan() throws {
    let store = InMemoryDetectionStore()
    let now = StoreFixtures.date(20_000)
    let history = [
      MotionHistoryEntry(start: StoreFixtures.date(5000), activity: .automotive, lowConfidence: false),
      MotionHistoryEntry(start: StoreFixtures.date(6000), activity: .walking, lowConfidence: false),
    ]
    var ledger = MissedTripLedger(mark: StoreFixtures.date(0))
    func scanAndSave() throws -> [Int64] {
      let from = try XCTUnwrap(ledger.scanStart(now: now))
      let found = MissedTripFinder.scan(history: history, from: from, now: now).candidates
      return try store.saveRecoveredTrips(MissedTripFinder.excluding(found, known: ledger.deleted), now: now)
    }
    let ids = try scanAndSave()
    XCTAssertEqual(ids.count, 1)
    let deleted = try store.deleteTrip(tripID: try XCTUnwrap(ids.first))
    ledger.addDeleted(try XCTUnwrap(deleted.deletedTrip), now: now)
    XCTAssertEqual(try scanAndSave(), [])
    XCTAssertEqual(try store.trips(limit: 10), [])
  }

  func testSameRulesAsSQLiteStore() throws {
    try RecoveredTripScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBRecoveredTripTests: TemporaryDirectoryTestCase {
  func testRules() throws {
    try RecoveredTripScenarios.runAll {
      let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return GRDBDetectionStore(directoryProvider: { dir })
    }
  }

  /// The engine keeps its mark when this throws, so nothing is lost and nothing is buffered.
  func testLockedDatabaseThrowsUnavailableAndIsNotBuffered() {
    struct Locked: Error {}
    let store = GRDBDetectionStore(directoryProvider: { throw Locked() })
    XCTAssertThrowsError(try store.saveRecoveredTrips(
      [RecoveredTripScenarios.interval(5000, 6000)], now: RecoveredTripScenarios.now)) {
      XCTAssertEqual($0 as? StoreError, .unavailable)
    }
    XCTAssertEqual(store.pendingWriteCount, 0)
  }
}
