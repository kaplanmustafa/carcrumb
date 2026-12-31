import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// "Otopark notu" (docs/DECISIONS.md): same scenarios against both stores, then the pure rules
// and the migration v5 → v6. Synthetic coordinates only (41.0±0.1 / -40.0±0.1).
// Runs on macOS CI (`swift test`).

enum ParkingNoteScenarios {
  typealias F = ManualEditFixtures

  static func newestPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws -> StoredParking {
    try XCTUnwrap(try store.lastParking(), file: file, line: line)
  }

  static func setChangeAndRemove(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, park: (.high, 41.02))
    let before = try newestPark(store)
    XCTAssertNil(before.note, file: file, line: line)

    try store.setParkingNote(parkingID: before.id, note: "  B2,\r\nmavi kolon \n")
    var expected = before
    expected.note = "B2, mavi kolon"
    XCTAssertEqual(try store.lastParking(), expected, "only the note changes", file: file, line: line)
    XCTAssertEqual(try store.geofenceParking(), expected, file: file, line: line)

    try store.setParkingNote(parkingID: before.id, note: "Kat -3")
    XCTAssertEqual(try store.lastParking()?.note, "Kat -3", file: file, line: line)
    for empty in [nil, "", " \n\t "] as [String?] {
      try store.setParkingNote(parkingID: before.id, note: "x")
      try store.setParkingNote(parkingID: before.id, note: empty)
      XCTAssertEqual(try store.lastParking(), before, file: file, line: line)
    }
  }

  static func refusalsChangeNothing(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, park: (.high, 41.02))
    let id = try newestPark(store).id
    let longest = String(repeating: "ş", count: ParkingNote.maxLength)
    try store.setParkingNote(parkingID: id, note: longest + " ")
    XCTAssertEqual(try store.lastParking()?.note, longest, "the limit counts after trimming", file: file, line: line)

    XCTAssertThrowsError(try store.setParkingNote(parkingID: id, note: longest + "a"), file: file, line: line) {
      XCTAssertEqual($0 as? ParkingNoteError, .tooLong, file: file, line: line)
    }
    for note in ["B2", nil] as [String?] {
      XCTAssertThrowsError(try store.setParkingNote(parkingID: 999_999, note: note), file: file, line: line) {
        XCTAssertEqual($0 as? ParkingNoteError, .parkingNotFound, file: file, line: line)
      }
    }
    XCTAssertEqual(try store.lastParking()?.note, longest, file: file, line: line)
  }

  /// 0.0001° N = 11.1 m.
  static func pinOnTheSameParkTakesTheNote(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, park: (.low, 41.02))
    try store.setParkingNote(parkingID: try newestPark(store).id, note: "B2")
    let first = try store.setManualParking(latitude: 41.0201, longitude: -39.99, now: StoreFixtures.date(1000))
    XCTAssertEqual(first.currentParking?.note, "B2", "also in the result", file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.note), ["B2"], file: file, line: line)
    // The user's own pin corrected again.
    let second = try store.setManualParking(latitude: 41.0202, longitude: -39.99, now: StoreFixtures.date(1100))
    XCTAssertEqual(second.currentParking?.note, "B2", file: file, line: line)
    XCTAssertNil(second.correctedMeters, "that rule is still for automatic parks only", file: file, line: line)
    // The old id is gone.
    let old = try XCTUnwrap(first.currentParking?.id, file: file, line: line)
    XCTAssertThrowsError(try store.setParkingNote(parkingID: old, note: "x"), file: file, line: line) {
      XCTAssertEqual($0 as? ParkingNoteError, .parkingNotFound, file: file, line: line)
    }
  }

  /// The pin of an uncertain trip's park has no trip, so the old row stays as an alternative.
  static func noteIsMovedNotCopied(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, status: .uncertain, park: (.low, 41.02))
    try store.setParkingNote(parkingID: try newestPark(store).id, note: "B2")
    try store.setManualParking(latitude: 41.0201, longitude: -39.99, now: StoreFixtures.date(1000))
    XCTAssertEqual(try store.recentParkings().map(\.source), [.manual, .auto], file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.note), ["B2", nil], file: file, line: line)
    // That pin corrected again: still the same park.
    try store.setManualParking(latitude: 41.0202, longitude: -39.99, now: StoreFixtures.date(1100))
    XCTAssertEqual(try store.recentParkings().map(\.note), ["B2", nil, nil], file: file, line: line)
    // A trip after it, its own park missed: the note stays with the old pin.
    try F.trip(store, at: 2000, status: .uncertain)
    try store.setManualParking(latitude: 41.0201, longitude: -39.99, now: StoreFixtures.date(3000))
    XCTAssertEqual(try store.recentParkings().map(\.note), [nil, "B2", nil], file: file, line: line)
  }

  static func anotherParkHasNoNote(_ make: () throws -> DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    // 1.1 km away: another place.
    let far = try make()
    try F.trip(far, at: 0, park: (.high, 41.02))
    try far.setParkingNote(parkingID: try newestPark(far).id, note: "B2")
    try far.setManualParking(latitude: 41.03, longitude: -39.99, now: StoreFixtures.date(1000))
    XCTAssertEqual(try far.recentParkings().map(\.note), [nil], file: file, line: line)

    // The newest trip's own park was missed: the note stays with the earlier trip's park.
    let missed = try make()
    try F.trip(missed, at: 0, park: (.high, 41.02))
    try missed.setParkingNote(parkingID: try newestPark(missed).id, note: "B2")
    try F.trip(missed, at: 2000)
    try missed.setManualParking(latitude: 41.0201, longitude: -39.99, now: StoreFixtures.date(3000))
    XCTAssertEqual(try missed.recentParkings().map(\.note), [nil, "B2"], file: file, line: line)

    // The next trip's automatic park, even at the same spot.
    let next = try make()
    try F.trip(next, at: 0, park: (.high, 41.02))
    try next.setParkingNote(parkingID: try newestPark(next).id, note: "B2")
    try F.trip(next, at: 2000, park: (.high, 41.02))
    XCTAssertEqual(try next.recentParkings().map(\.note), [nil, "B2"], file: file, line: line)
  }

  /// The automatic park of a trip written again is the same park.
  static func rewrittenAutomaticParkKeepsTheNote(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try F.trip(store, at: 0, park: (.low, 41.02))
    let old = try newestPark(store)
    try store.setParkingNote(parkingID: old.id, note: "B2")
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high, lat: 41.03), tripID: trip), .replaced, file: file, line: line)
    let new = try newestPark(store)
    XCTAssertNotEqual(new.id, old.id, file: file, line: line)
    XCTAssertEqual(new.latitude, 41.03, file: file, line: line)
    XCTAssertEqual(new.note, "B2", file: file, line: line)
    XCTAssertEqual(try store.recentParkings().count, 1, file: file, line: line)
  }

  static func splitAndMergeKeepTheNoteOfTheParkThatStays(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try F.trip(store, at: 0, route: F.route(5, from: 0), park: (.high, 41.02))
    let park = try newestPark(store)
    try store.setParkingNote(parkingID: park.id, note: "B2")
    let second = try XCTUnwrap(try store.splitTrip(tripID: trip, pointIndex: 2).tripID, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, second, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.id, park.id, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.note, "B2", file: file, line: line)
    try store.mergeTrips(trip, second)
    XCTAssertEqual(try store.lastParking()?.note, "B2", file: file, line: line)
    try store.deleteTrip(tripID: second)
    XCTAssertEqual(try store.recentParkings(), [], file: file, line: line)
  }

  static func pinThenConfirmKeepsTheNote(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try F.trip(store, at: 0, status: .uncertain, park: (.low, 41.02))
    try store.setParkingNote(parkingID: try newestPark(store).id, note: "B2")
    try store.setManualParking(latitude: 41.0201, longitude: -39.99, now: StoreFixtures.date(1000))
    try store.setTripConfirmed(tripID: trip, confirmed: true)
    try store.setManualParking(latitude: 41.0202, longitude: -39.99, now: StoreFixtures.date(1100))
    XCTAssertEqual(try store.recentParkings().first?.note, "B2", file: file, line: line)
    XCTAssertEqual(try store.recentParkings().filter { $0.note != nil }.count, 1, file: file, line: line)
  }

  static func deleteAndMergeWithTwoNotes(_ make: () throws -> DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    func two() throws -> (DetectionStore, Int64, Int64) {
      let store = try make()
      let a = try F.trip(store, at: 0, park: (.high, 41.02))
      try store.setParkingNote(parkingID: try newestPark(store).id, note: "A")
      let b = try F.trip(store, at: 1000, park: (.high, 41.03))
      try store.setParkingNote(parkingID: try newestPark(store).id, note: "B")
      return (store, a, b)
    }
    let (deleted, _, newest) = try two()
    try deleted.deleteTrip(tripID: newest)
    XCTAssertEqual(try deleted.recentParkings().map(\.note), ["A"], file: file, line: line)
    let (merged, a, b) = try two()
    try merged.mergeTrips(a, b)
    XCTAssertEqual(try merged.recentParkings().map(\.note), ["B"], file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try setChangeAndRemove(make())
    try refusalsChangeNothing(make())
    try pinOnTheSameParkTakesTheNote(make())
    try noteIsMovedNotCopied(make())
    try anotherParkHasNoNote(make)
    try rewrittenAutomaticParkKeepsTheNote(make())
    try splitAndMergeKeepTheNoteOfTheParkThatStays(make())
    try pinThenConfirmKeepsTheNote(make())
    try deleteAndMergeWithTwoNotes(make)
  }
}

final class InMemoryParkingNoteTests: XCTestCase {
  func testSameNoteRulesAsSQLiteStore() throws {
    try ParkingNoteScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBParkingNoteTests: TemporaryDirectoryTestCase {
  private func fresh() throws -> DetectionStore {
    let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return GRDBDetectionStore(directoryProvider: { dir })
  }

  func testNoteRules() throws {
    try ParkingNoteScenarios.runAll(fresh)
  }

  func testLockedDatabaseIsUnavailable() {
    struct Locked: Error {}
    let store = GRDBDetectionStore(directoryProvider: { throw Locked() })
    XCTAssertThrowsError(try store.setParkingNote(parkingID: 1, note: "B2")) {
      XCTAssertEqual($0 as? StoreError, .unavailable)
    }
    XCTAssertThrowsError(try store.setParkingNote(parkingID: 1, note: String(repeating: "a", count: 81))) {
      XCTAssertEqual($0 as? ParkingNoteError, .tooLong)
    }
  }

  func testMigrationV5ToV6LeavesOldParksWithoutNote() throws {
    let path = directory.appendingPathComponent(GRDBDetectionStore.fileName).path
    let old = try DatabaseQueue(path: path, configuration: GRDBDetectionStore.configuration())
    try StoreSchema.migrator.migrate(old, upTo: "v5_car_devices")
    try old.write { db in
      XCTAssertFalse(try db.columns(in: "parkings").contains { $0.name == "note" })
      try db.execute(
        sql: """
          INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt, source)
          VALUES (NULL, 41.02, -39.98, 6, 'high', ?, ?, 'auto')
          """,
        arguments: [StoreFixtures.date(600), StoreFixtures.date(595)])
    }
    try old.close()

    let store = makeStore()
    let park = try XCTUnwrap(try store.lastParking())
    XCTAssertEqual(park.latitude, 41.02)
    XCTAssertNil(park.note)
    try store.setParkingNote(parkingID: park.id, note: "B2")
    XCTAssertEqual(try makeStore().lastParking()?.note, "B2", "persistent")
  }

  /// The CHECK constraint behind the rule (second connection: the store has no raw write).
  func testColumnRefusesEmptyAndTooLongText() throws {
    let store = makeStore()
    try store.setManualParking(latitude: 41.0, longitude: -40.0, now: StoreFixtures.date(0))
    let other = try DatabaseQueue(path: directory.appendingPathComponent(GRDBDetectionStore.fileName).path)
    for bad in ["", String(repeating: "a", count: 81)] {
      XCTAssertThrowsError(try other.write { db in
        try db.execute(sql: "UPDATE parkings SET note = ?", arguments: [bad])
      })
    }
    try other.close()
    XCTAssertNil(try store.lastParking()?.note)
  }
}

final class ParkingNoteRuleTests: XCTestCase {
  func testNormalize() throws {
    XCTAssertNil(try ParkingNote.normalize(nil))
    XCTAssertNil(try ParkingNote.normalize(" \u{00A0}\r\n"))
    XCTAssertEqual(try ParkingNote.normalize("a\nb\r\nc\rd\u{2028}e"), "a b c d e")
    XCTAssertEqual(try ParkingNote.normalize("a\n\nb"), "a  b", "inner spaces are the user's")
    XCTAssertEqual(try ParkingNote.normalize("\u{0}B2"), "B2")
  }

  /// Code points like SQLite's length(), not visible characters.
  func testLengthCountsScalars() throws {
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}" // one character, 5 scalars
    XCTAssertEqual(try ParkingNote.normalize(String(repeating: family, count: 16)), String(repeating: family, count: 16))
    XCTAssertThrowsError(try ParkingNote.normalize(String(repeating: family, count: 16) + "a")) {
      XCTAssertEqual($0 as? ParkingNoteError, .tooLong)
    }
  }
}
