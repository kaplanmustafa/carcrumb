import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// "Otopark notu" before the park is written (docs/DECISIONS.md): same scenarios against both
// stores, then the deferred writes and the migration v6 → v7. Synthetic coordinates only
// (41.0±0.1 / -40.0±0.1). Runs on macOS CI (`swift test`).

enum PendingParkNoteScenarios {
  /// An open trip that is being parked, with a waiting note.
  static func waiting(_ store: DetectionStore, at start: TimeInterval = 0, note: String = "B2") throws -> Int64 {
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(start))
    try store.setTripParkingNote(tripID: trip, note: note, beingParked: true)
    return trip
  }

  static func pending(_ store: DetectionStore, _ trip: Int64) throws -> String? {
    try store.trips(limit: 100).first { $0.id == trip }?.pendingParkNote
  }

  static func movesToThePark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store, note: " B2,\nmavi ")
    XCTAssertEqual(try pending(store, trip), "B2, mavi", file: file, line: line)
    XCTAssertNil(try store.lastParking(), file: file, line: line)
    try store.setTripParkingNote(tripID: trip, note: "B3", beingParked: true)

    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600), parkFollows: true)
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high), tripID: trip), .inserted, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.note, "B3", file: file, line: line)
    XCTAssertNil(try pending(store, trip), file: file, line: line)

    // From now on the trip's note is the park's, whatever the state.
    try store.setTripParkingNote(tripID: trip, note: "B4", beingParked: false)
    XCTAssertEqual(try store.lastParking()?.note, "B4", file: file, line: line)
    try store.setTripParkingNote(tripID: trip, note: "B5", beingParked: true)
    XCTAssertEqual(try store.lastParking()?.note, "B5", file: file, line: line)
    XCTAssertNil(try pending(store, trip), file: file, line: line)
    try store.setTripParkingNote(tripID: trip, note: nil, beingParked: false)
    XCTAssertNil(try store.lastParking()?.note, file: file, line: line)

    // The next trip's park starts without one.
    let next = try store.beginTrip(startedAt: StoreFixtures.date(1000))
    try store.endTrip(tripID: next, status: .confirmed, endedAt: StoreFixtures.date(1600), parkFollows: true)
    try store.saveParking(StoreFixtures.park(1600, .high), tripID: next)
    XCTAssertNil(try store.lastParking()?.note, file: file, line: line)
  }

  static func isRemovedWithNullOrClear(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store)
    for empty in [nil, "", " \n "] as [String?] {
      try store.setTripParkingNote(tripID: trip, note: "B2", beingParked: true)
      try store.setTripParkingNote(tripID: trip, note: empty, beingParked: true)
      XCTAssertNil(try pending(store, trip), file: file, line: line)
    }
    try store.setTripParkingNote(tripID: trip, note: "B2", beingParked: true)
    try store.clearPendingParkNote(tripID: trip)
    XCTAssertNil(try pending(store, trip), file: file, line: line)
    XCTAssertNil(try store.trips(limit: 1).first?.status, "still open", file: file, line: line)
    try store.clearPendingParkNote(tripID: 999_999) // unknown: no-op
  }

  static func endWithoutParkDropsIt(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store)
    try store.endTrip(tripID: trip, status: .uncertain, endedAt: StoreFixtures.date(600))
    XCTAssertNil(try pending(store, trip), file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 1).first?.status, .uncertain, file: file, line: line)
  }

  static func rejectedParkDropsIt(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store)
    try store.endTrip(tripID: trip, status: .uncertain, endedAt: StoreFixtures.date(600), parkFollows: true)
    XCTAssertEqual(
      try store.saveParking(StoreFixtures.park(600, .high), tripID: trip), .rejectedUncertainTrip, file: file, line: line)
    XCTAssertNil(try pending(store, trip), file: file, line: line)
    XCTAssertNil(try store.lastParking(), file: file, line: line)
  }

  static func refusals(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let closed = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: closed, status: .confirmed, endedAt: StoreFixtures.date(600))
    let trip = try waiting(store, at: 1000)
    for (id, beingParked) in [(trip, false), (closed, true), (closed, false), (999_999, true)] as [(Int64, Bool)] {
      for note in ["x", nil] as [String?] {
        XCTAssertThrowsError(try store.setTripParkingNote(tripID: id, note: note, beingParked: beingParked), file: file, line: line) {
          XCTAssertEqual($0 as? ParkingNoteError, .parkingNotFound, file: file, line: line)
        }
      }
    }
    let long = String(repeating: "a", count: ParkingNote.maxLength + 1)
    XCTAssertThrowsError(try store.setTripParkingNote(tripID: trip, note: long, beingParked: true), file: file, line: line) {
      XCTAssertEqual($0 as? ParkingNoteError, .tooLong, file: file, line: line)
    }
    XCTAssertEqual(try pending(store, trip), "B2", file: file, line: line)
    XCTAssertNil(try pending(store, closed), file: file, line: line)
  }

  /// "Kısa durak": the closed trip's park takes the note, the trip that begins has none.
  static func splitGivesItToTheStop(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store)
    try store.endTrip(tripID: trip, status: .uncertain, endedAt: StoreFixtures.date(600), parkFollows: true)
    try store.saveParking(StoreFixtures.park(600, .low), tripID: trip)
    let next = try store.beginTrip(startedAt: StoreFixtures.date(840))
    XCTAssertEqual(try store.lastParking()?.note, "B2", file: file, line: line)
    XCTAssertNil(try pending(store, trip), file: file, line: line)
    XCTAssertNil(try pending(store, next), file: file, line: line)
  }

  static func launchHousekeeping(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let orphan = try waiting(store)
    // Closed, but the process died before the park was written.
    let halfway = try waiting(store, at: 1000)
    try store.endTrip(tripID: halfway, status: .confirmed, endedAt: StoreFixtures.date(1600), parkFollows: true)
    let current = try waiting(store, at: 2000)
    try store.abandonOpenTrips(except: current)
    XCTAssertNil(try pending(store, orphan), file: file, line: line)
    XCTAssertNil(try pending(store, halfway), file: file, line: line)
    XCTAssertEqual(try pending(store, current), "B2", file: file, line: line)
    try store.abandonOpenTrips(except: nil)
    XCTAssertNil(try pending(store, current), file: file, line: line)
  }

  static func historyDeletionRemovesIt(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try waiting(store)
    try store.deleteAllHistory()
    XCTAssertTrue(try store.trips(limit: 10).isEmpty, file: file, line: line)
    XCTAssertThrowsError(try store.setTripParkingNote(tripID: trip, note: "x", beingParked: true), file: file, line: line)
    try store.saveParking(StoreFixtures.park(600, .high), tripID: trip)
    XCTAssertNil(try store.lastParking()?.note, file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try movesToThePark(make())
    try isRemovedWithNullOrClear(make())
    try endWithoutParkDropsIt(make())
    try rejectedParkDropsIt(make())
    try refusals(make())
    try splitGivesItToTheStop(make())
    try launchHousekeeping(make())
    try historyDeletionRemovesIt(make())
  }
}

final class InMemoryPendingParkNoteTests: XCTestCase {
  func testSameRulesAsSQLiteStore() throws {
    try PendingParkNoteScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBPendingParkNoteTests: TemporaryDirectoryTestCase {
  private typealias S = PendingParkNoteScenarios
  private var databasePath: String { directory.appendingPathComponent(GRDBDetectionStore.fileName).path }

  func testRules() throws {
    let root = directory!
    try S.runAll {
      let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      return GRDBDetectionStore(directoryProvider: { dir })
    }
  }

  /// Opens a trip with a waiting note, then relaunches with a locked database.
  private func relaunchLocked(_ writes: (DetectionStore, Int64) throws -> Void) throws -> (GRDBDetectionStore, Int64) {
    struct Locked: Error {}
    let trip = try S.waiting(makeStore())
    var locked = true
    let dir = directory!
    let store = GRDBDetectionStore(directoryProvider: {
      if locked { throw Locked() }
      return dir
    })
    XCTAssertThrowsError(try store.setTripParkingNote(tripID: trip, note: "x", beingParked: true)) {
      XCTAssertEqual($0 as? StoreError, .unavailable, "never buffered")
    }
    XCTAssertEqual(store.pendingWriteCount, 0)
    try writes(store, trip)
    XCTAssertGreaterThan(store.pendingWriteCount, 0)
    locked = false
    return (store, trip)
  }

  func testDeferredParkTakesTheNote() throws {
    let (store, trip) = try relaunchLocked { store, trip in
      XCTAssertThrowsError(try store.endTrip(
        tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600), parkFollows: true))
      XCTAssertThrowsError(try store.saveParking(StoreFixtures.park(600, .high), tripID: trip))
    }
    XCTAssertEqual(try store.lastParking()?.note, "B2")
    XCTAssertNil(try S.pending(store, trip))
  }

  func testDeferredEndWithoutParkAndDeferredClearDropTheNote() throws {
    let (ended, first) = try relaunchLocked { store, trip in
      XCTAssertThrowsError(try store.endTrip(tripID: trip, status: .uncertain, endedAt: StoreFixtures.date(600)))
    }
    XCTAssertNil(try S.pending(ended, first))

    let (cleared, second) = try relaunchLocked { store, trip in
      XCTAssertThrowsError(try store.clearPendingParkNote(tripID: trip))
      XCTAssertThrowsError(try store.endTrip(
        tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600), parkFollows: true))
      XCTAssertThrowsError(try store.saveParking(StoreFixtures.park(600, .high), tripID: trip))
    }
    XCTAssertEqual(try cleared.lastParking()?.tripID, second)
    XCTAssertNil(try cleared.lastParking()?.note)
    XCTAssertNil(try S.pending(cleared, second))
  }

  /// A whole trip written later has a provisional id; it never had a note.
  func testProvisionalTripHasNoNote() throws {
    struct Locked: Error {}
    var locked = true
    let dir = directory!
    let store = GRDBDetectionStore(directoryProvider: {
      if locked { throw Locked() }
      return dir
    })
    let provisional = try store.saveClosedTrip(
      startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(0), endedAt: StoreFixtures.date(600), status: .confirmed)
    XCTAssertThrowsError(try store.saveParking(StoreFixtures.park(600, .high), tripID: provisional))
    locked = false
    let park = try XCTUnwrap(try store.lastParking())
    XCTAssertNotNil(park.tripID)
    XCTAssertNil(park.note)
  }

  /// The API cannot make a trip with both notes; the rule still holds: the waiting one wins.
  func testWaitingNoteWinsOverTheReplacedParks() throws {
    let store = makeStore()
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.saveParking(StoreFixtures.park(500, .low), tripID: trip)
    try store.setTripParkingNote(tripID: trip, note: "old", beingParked: true)
    let other = try DatabaseQueue(path: databasePath)
    try other.write { db in try db.execute(sql: "UPDATE trips SET pendingParkNote = 'new'") }
    try other.close()
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high), tripID: trip), .replaced)
    XCTAssertEqual(try store.recentParkings().map(\.note), ["new"])
    XCTAssertNil(try S.pending(store, trip))
    // Without one the park's own note stays.
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(620, .high), tripID: trip), .replaced)
    XCTAssertEqual(try store.recentParkings().map(\.note), ["new"])
  }

  func testRemovedTextLeavesTheWAL() throws {
    let store = makeStore()
    let trip = try S.waiting(store)
    try store.clearPendingParkNote(tripID: trip)
    let wal = try FileManager.default.attributesOfItem(atPath: databasePath + "-wal")
    XCTAssertEqual((wal[.size] as? NSNumber)?.intValue, 0)
  }

  func testMigrationV6ToV7AndColumnCheck() throws {
    let old = try DatabaseQueue(path: databasePath, configuration: GRDBDetectionStore.configuration())
    try StoreSchema.migrator.migrate(old, upTo: "v6_parking_note")
    try old.write { db in
      XCTAssertFalse(try db.columns(in: "trips").contains { $0.name == "pendingParkNote" })
      try db.execute(
        sql: "INSERT INTO trips (startedAt, detectedAt) VALUES (?, ?)",
        arguments: [StoreFixtures.date(0), StoreFixtures.date(0)])
    }
    try old.close()

    let store = makeStore()
    let trip = try XCTUnwrap(try store.trips(limit: 1).first)
    XCTAssertNil(trip.pendingParkNote)
    try store.setTripParkingNote(tripID: trip.id, note: "B2", beingParked: true)
    XCTAssertEqual(try S.pending(makeStore(), trip.id), "B2", "persistent")

    let other = try DatabaseQueue(path: databasePath)
    for bad in ["", String(repeating: "a", count: 81)] {
      XCTAssertThrowsError(try other.write { db in
        try db.execute(sql: "UPDATE trips SET pendingParkNote = ?", arguments: [bad])
      })
    }
    try other.close()
  }
}
