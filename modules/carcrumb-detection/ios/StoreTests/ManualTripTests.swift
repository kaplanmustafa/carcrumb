import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// Konumsuz mod araçları (docs/DECISIONS.md, 29 Nov 2026): "Yolculuk ekle" (`addManualTrip`,
// trips.source = 'manual') and the manual park binding ("Elle park bağı": 12 h rule, explicit
// trip). Same scenarios against both stores; SQLite-only checks (migration v3 → v4, NULL list
// key, locked database) below; pure rules at the end. Synthetic coordinates only
// (41.0±0.1 / -40.0±0.1). Runs on macOS CI (`swift test`).

enum ManualTripScenarios {
  typealias F = ManualEditFixtures
  static let now = StoreFixtures.date(100_000)
  static let hours12: TimeInterval = 12 * 3600

  @discardableResult
  static func add(
    _ store: DetectionStore, _ start: TimeInterval, _ end: TimeInterval, distance: Double? = nil, now: Date = ManualTripScenarios.now
  ) throws -> Int64 {
    let result = try store.addManualTrip(
      startedAt: StoreFixtures.date(start), endedAt: StoreFixtures.date(end), distanceMeters: distance, now: now)
    return try XCTUnwrap(result.tripID)
  }

  static func expect(
    _ expected: ManualEditError, file: StaticString, line: UInt, _ body: () throws -> Void
  ) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, expected, file: file, line: line)
    }
  }

  // MARK: Add

  static func addWritesClosedConfirmedManualTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    // Empty store: no park before or after.
    let first = try store.addManualTrip(
      startedAt: StoreFixtures.date(1000), endedAt: StoreFixtures.date(2800), distanceMeters: 12_345, now: now)
    let m = try XCTUnwrap(first.tripID, file: file, line: line)
    XCTAssertNil(first.currentParking, file: file, line: line)
    XCTAssertFalse(first.currentParkingChanged, file: file, line: line)
    let trip = try XCTUnwrap(try store.trips(limit: 10).first, file: file, line: line)
    XCTAssertEqual(trip.id, m, file: file, line: line)
    XCTAssertEqual(trip.source, .manual, file: file, line: line)
    XCTAssertEqual(trip.status, .confirmed, file: file, line: line)
    XCTAssertEqual(trip.startedAt, StoreFixtures.date(1000), file: file, line: line)
    XCTAssertEqual(trip.detectedAt, StoreFixtures.date(1000), "detectedAt = startedAt", file: file, line: line)
    XCTAssertEqual(trip.endedAt, StoreFixtures.date(2800), file: file, line: line)
    XCTAssertEqual(trip.distanceMeters, 12_345, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: m), [], "no route", file: file, line: line)
    XCTAssertEqual(try store.routeThinCount(tripID: m), 0, file: file, line: line)
    XCTAssertNil(try store.lastParking(), "no park", file: file, line: line)

    // With a current park: unchanged, nothing pruned or replaced.
    let a = try F.trip(store, at: 5000, park: (.high, 41.02))
    let parks = try store.recentParkings()
    let second = try store.addManualTrip(
      startedAt: StoreFixtures.date(7000), endedAt: StoreFixtures.date(7600), distanceMeters: nil, now: now)
    XCTAssertFalse(second.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(second.currentParking, parks.first, file: file, line: line)
    XCTAssertEqual(try store.recentParkings(), parks, file: file, line: line)
    let added = try XCTUnwrap(try store.trips(limit: 10).first { $0.id == second.tripID }, file: file, line: line)
    XCTAssertNil(added.distanceMeters, "distance is optional", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == a }?.source, .auto, file: file, line: line)
    XCTAssertGreaterThan(try XCTUnwrap(second.tripID, file: file, line: line), a, "ids keep increasing", file: file, line: line)
  }

  static func addValidation(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let d = StoreFixtures.date
    let invalid: [(Date, Date, Double?)] = [
      (d(1000), d(1000), nil), // end == start
      (d(1000), d(900), nil), // end before start
      (d(99_900), d(100_061), nil), // end more than 60 s after now
      (d(0), d(86_401), nil), // longer than 24 h
      (d(1000), d(1600), -1),
      (d(1000), d(1600), .nan),
      (d(1000), d(1600), .infinity),
      (d(1000), d(1600), 2_000_000.5),
      (Date(timeIntervalSince1970: .nan), d(1600), nil),
      (d(1000), Date(timeIntervalSince1970: .infinity), nil),
      (Date(timeIntervalSince1970: -.infinity), d(1600), nil),
      (Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 600), nil), // before 2000
    ]
    for (start, end, distance) in invalid {
      expect(.invalidTime, file: file, line: line) {
        _ = try store.addManualTrip(startedAt: start, endedAt: end, distanceMeters: distance, now: now)
      }
    }
    XCTAssertEqual(try store.trips(limit: 10).count, 0, "nothing written", file: file, line: line)

    // Boundaries are accepted.
    try add(store, 99_940, 100_060, distance: 2_000_000) // end exactly now + 60 s; 2000 km
    try add(store, 10_000, 96_400) // exactly 24 h
    try add(store, 1000, 2000, distance: 0)
    XCTAssertEqual(try store.trips(limit: 10).count, 3, file: file, line: line)
  }

  static func addRefusedWhileTripOpen(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0)
    _ = try store.beginTrip(startedAt: StoreFixtures.date(50_000))
    let before = try store.trips(limit: 10)
    // Far from the open trip and overlapping it: the open trip wins (checked first).
    expect(.tripOpen, file: file, line: line) { _ = try add(store, 10_000, 10_600) }
    expect(.tripOpen, file: file, line: line) { _ = try add(store, 49_000, 51_000) }
    XCTAssertEqual(try store.trips(limit: 10), before, file: file, line: line)
  }

  static func addOverlap(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 1000) // [1000, 1600]
    try F.trip(store, at: 5000) // [5000, 5600]
    for (start, end) in [(1500.0, 2000.0), (500.0, 1100.0), (900.0, 1700.0), (1100.0, 1200.0), (1000.0, 1600.0), (500.0, 6000.0)] {
      expect(.tripOverlap, file: file, line: line) { _ = try add(store, start, end) }
    }
    XCTAssertEqual(try store.trips(limit: 10).count, 2, "nothing written", file: file, line: line)
    // Touching endpoints are fine on both sides.
    try add(store, 1600, 2000)
    try add(store, 4000, 5000)
    // Manual trips count as well.
    expect(.tripOverlap, file: file, line: line) { _ = try add(store, 1700, 1900) }
    try add(store, 2000, 4000) // fills the gap exactly
    XCTAssertEqual(try store.trips(limit: 10).count, 5, file: file, line: line)
  }

  /// Placement by start time: oldest, in the middle (twice in the same gap), newest, between
  /// the newest automatic trip and a newer manual one; a later automatic trip is on top.
  static func addListPlacement(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let m0 = try add(store, 60_000, 60_600) // the first trip ever
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [m0], file: file, line: line)
    try store.deleteTrip(tripID: m0)

    let a = try F.trip(store, at: 10_000)
    let b = try F.trip(store, at: 20_000)
    let c = try F.trip(store, at: 30_000)
    let m1 = try add(store, 1000, 1600) // oldest
    let m2 = try add(store, 15_000, 15_600) // between a and b
    let m3 = try add(store, 16_000, 16_600) // after m2, before b
    let m4 = try add(store, 40_000, 40_600) // newest
    let m5 = try add(store, 35_000, 35_600) // between c and m4
    let id = try store.beginTrip(startedAt: StoreFixtures.date(50_000))
    try store.endTrip(tripID: id, status: .confirmed, endedAt: StoreFixtures.date(50_600))
    XCTAssertEqual(try store.trips(limit: 20).map(\.id), [id, m4, m5, c, b, m3, m2, a, m1], file: file, line: line)
    // Same start as an existing trip cannot happen (overlap); one before the oldest again.
    let m6 = try add(store, 100, 900)
    XCTAssertEqual(try store.trips(limit: 20).last?.id, m6, file: file, line: line)
    // Adjacency follows the list: a and b are not adjacent any more (manual trips between).
    expect(.tripsNotAdjacent, file: file, line: line) { _ = try store.mergeTrips(a, b) }
  }

  // MARK: Manual park binding ("Elle park bağı")

  static func parkBindingTwelveHours(_ make: () -> DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    // Exactly 12 h after the end: still bound (replaces the trip's automatic park).
    let s1 = make()
    let a1 = try F.trip(s1, at: 0, park: (.low, 41.02)) // ends at 600
    let bound = try s1.setManualParking(latitude: 41.05, longitude: -39.95, now: StoreFixtures.date(600 + hours12))
    XCTAssertEqual(bound.tripID, a1, file: file, line: line)
    XCTAssertEqual(try s1.recentParkings().map(\.tripID), [a1], file: file, line: line)
    XCTAssertEqual(try s1.recentParkings().map(\.source), [.manual], file: file, line: line)

    // One second later: no trip; the old trip's park is kept as it was.
    let s2 = make()
    let a2 = try F.trip(s2, at: 0, park: (.low, 41.02))
    let free = try s2.setManualParking(latitude: 41.05, longitude: -39.95, now: StoreFixtures.date(601 + hours12))
    XCTAssertNil(free.tripID, file: file, line: line)
    XCTAssertTrue(free.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try s2.recentParkings().map(\.tripID), [nil, a2], file: file, line: line)
    XCTAssertEqual(try s2.recentParkings().map(\.source), [.manual, .auto], file: file, line: line)
    XCTAssertEqual(try s2.recentParkings().last?.latitude, 41.02, file: file, line: line)

    // A recent manual trip is a normal binding target.
    let s3 = make()
    let m = try add(s3, 1000, 1600)
    XCTAssertEqual(try s3.setManualParking(latitude: 41.03, longitude: -40.0, now: StoreFixtures.date(1600 + 3600)).tripID, m,
                   file: file, line: line)
  }

  static func parkBindingExplicitTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, park: (.high, 41.02))
    let m = try add(store, 2000, 2600)
    let late = StoreFixtures.date(2600 + 4 * hours12) // far beyond 12 h: no time limit here
    let result = try store.setManualParking(latitude: 41.05, longitude: -39.95, tripID: m, now: late)
    XCTAssertEqual(result.tripID, m, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, m, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [m, a], "the older trip's park stays", file: file, line: line)
    // Again for the same trip: replaces its manual park.
    try store.setManualParking(latitude: 41.06, longitude: -39.95, tripID: m, now: late)
    XCTAssertEqual(try store.recentParkings().map(\.latitude), [41.06, 41.02], file: file, line: line)

    let parks = try store.recentParkings()
    expect(.notNewestTrip, file: file, line: line) {
      _ = try store.setManualParking(latitude: 41.07, longitude: -40.0, tripID: a, now: late)
    }
    expect(.tripNotFound, file: file, line: line) {
      _ = try store.setManualParking(latitude: 41.07, longitude: -40.0, tripID: 999_999, now: late)
    }
    expect(.invalidCoordinate, file: file, line: line) {
      _ = try store.setManualParking(latitude: .nan, longitude: -40.0, tripID: m, now: late)
    }
    // Newest trip uncertain: neither it nor the trip before it.
    let u = try F.trip(store, at: 10_000, status: .uncertain)
    expect(.notNewestTrip, file: file, line: line) {
      _ = try store.setManualParking(latitude: 41.07, longitude: -40.0, tripID: u, now: late)
    }
    expect(.notNewestTrip, file: file, line: line) {
      _ = try store.setManualParking(latitude: 41.07, longitude: -40.0, tripID: m, now: late)
    }
    // Open trip named: refused as open.
    let open = try store.beginTrip(startedAt: StoreFixtures.date(20_000))
    expect(.tripOpen, file: file, line: line) {
      _ = try store.setManualParking(latitude: 41.07, longitude: -40.0, tripID: open, now: late)
    }
    XCTAssertEqual(try store.recentParkings(), parks, "refusals write nothing", file: file, line: line)
  }

  // MARK: Edits on manual trips

  static func manualTripEdits(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(4, from: 0), park: (.high, 41.02))
    let m = try add(store, 1000, 1600, distance: 5000)
    let b = try F.trip(store, at: 2000, route: F.route(4, north0: 1000, from: 2000), park: (.low, 41.03))
    let before = try (store.trips(limit: 10), store.recentParkings())

    expect(.manualTrip, file: file, line: line) { _ = try store.splitTrip(tripID: m, pointIndex: 1) }
    expect(.manualTrip, file: file, line: line) { _ = try store.mergeTrips(a, m) }
    expect(.manualTrip, file: file, line: line) { _ = try store.mergeTrips(m, a) }
    expect(.manualTrip, file: file, line: line) { _ = try store.mergeTrips(m, b) }
    expect(.manualTrip, file: file, line: line) { _ = try store.mergeTrips(b, m) }
    expect(.manualTrip, file: file, line: line) { _ = try store.setTripConfirmed(tripID: m, confirmed: false) }
    XCTAssertEqual(try store.trips(limit: 10), before.0, file: file, line: line)
    XCTAssertEqual(try store.recentParkings(), before.1, file: file, line: line)
    // Confirming an (always confirmed) manual trip is a no-op.
    let confirm = try store.setTripConfirmed(tripID: m, confirmed: true)
    XCTAssertFalse(confirm.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10), before.0, file: file, line: line)

    // Delete works; the automatic neighbours are adjacent again and can be merged.
    let deleted = try store.deleteTrip(tripID: m)
    XCTAssertEqual(deleted.tripID, m, file: file, line: line)
    XCTAssertFalse(deleted.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [b, a], file: file, line: line)
    XCTAssertEqual(try store.mergeTrips(a, b).tripID, b, file: file, line: line)

    // A manual trip's manual park goes with it.
    let m2 = try add(store, 10_000, 10_600)
    try store.setManualParking(latitude: 41.05, longitude: -39.95, tripID: m2, now: now)
    XCTAssertEqual(try store.lastParking()?.tripID, m2, file: file, line: line)
    let gone = try store.deleteTrip(tripID: m2)
    XCTAssertTrue(gone.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(gone.currentParking?.tripID, b, "falls back to the previous park", file: file, line: line)
  }

  // MARK: Retention / history deletion

  static func retentionAndDeleteAllCoverManualTrips(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(3, from: 0))
    let m = try add(store, 1000, 1600, distance: 800)
    // Retention deletes routes only: the manual trip (no route) keeps its row and distance.
    XCTAssertEqual(try store.purgeExpiredRoutes(olderThan: StoreFixtures.date(1_000_000)), 3, file: file, line: line)
    let trips = try store.trips(limit: 10)
    XCTAssertEqual(trips.map(\.id), [m, a], file: file, line: line)
    XCTAssertEqual(trips.first?.distanceMeters, 800, file: file, line: line)
    XCTAssertEqual(trips.first?.source, .manual, file: file, line: line)
    XCTAssertEqual(try store.purgeExpiredRoutes(olderThan: StoreFixtures.date(1_000_000)), 0, file: file, line: line)

    try store.setManualParking(latitude: 41.05, longitude: -39.95, tripID: m, now: now)
    try store.deleteAllHistory()
    XCTAssertEqual(try store.trips(limit: 10).count, 0, file: file, line: line)
    XCTAssertNil(try store.lastParking(), file: file, line: line)
    // Ids are not reused after "Geçmişi sil".
    XCTAssertGreaterThan(try add(store, 1000, 1600), m, file: file, line: line)
  }

  static func runAll(_ make: () -> DetectionStore) throws {
    try addWritesClosedConfirmedManualTrip(make())
    try addValidation(make())
    try addRefusedWhileTripOpen(make())
    try addOverlap(make())
    try addListPlacement(make())
    try parkBindingTwelveHours(make)
    try parkBindingExplicitTrip(make())
    try manualTripEdits(make())
    try retentionAndDeleteAllCoverManualTrips(make())
  }
}

final class InMemoryManualTripTests: XCTestCase {
  func testSameManualTripRulesAsSQLiteStore() throws {
    try ManualTripScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBManualTripTests: TemporaryDirectoryTestCase {
  private func fresh() -> DetectionStore {
    let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return GRDBDetectionStore(directoryProvider: { dir })
  }

  func testAdd() throws { try ManualTripScenarios.addWritesClosedConfirmedManualTrip(fresh()) }
  func testAddValidation() throws { try ManualTripScenarios.addValidation(fresh()) }
  func testAddRefusedWhileTripOpen() throws { try ManualTripScenarios.addRefusedWhileTripOpen(fresh()) }
  func testAddOverlap() throws { try ManualTripScenarios.addOverlap(fresh()) }
  func testAddListPlacement() throws { try ManualTripScenarios.addListPlacement(fresh()) }
  func testParkBindingTwelveHours() throws { try ManualTripScenarios.parkBindingTwelveHours { fresh() } }
  func testParkBindingExplicitTrip() throws { try ManualTripScenarios.parkBindingExplicitTrip(fresh()) }
  func testManualTripEdits() throws { try ManualTripScenarios.manualTripEdits(fresh()) }
  func testRetentionAndDeleteAll() throws { try ManualTripScenarios.retentionAndDeleteAllCoverManualTrips(fresh()) }

  /// List keys on disk: NULL for the newest (its id is the key), explicit otherwise.
  func testListOrderColumn() throws {
    let store = makeStore()
    let m0 = try ManualTripScenarios.add(store, 50_000, 50_600) // first trip: NULL
    let m1 = try ManualTripScenarios.add(store, 1000, 1600) // before the oldest: key - 1
    let m2 = try ManualTripScenarios.add(store, 60_000, 60_600) // newest: NULL
    let m3 = try ManualTripScenarios.add(store, 55_000, 55_600) // between m0 and m2
    try store.read { db in
      func key(_ id: Int64) throws -> Double? {
        try Double.fetchOne(db, sql: "SELECT listOrder FROM trips WHERE id = ?", arguments: [id])
      }
      XCTAssertNil(try key(m0))
      XCTAssertEqual(try key(m1), Double(m0) - 1)
      XCTAssertNil(try key(m2))
      XCTAssertEqual(try key(m3), (Double(m0) + Double(m2)) / 2)
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trips WHERE source = 'manual'"), 4)
    }
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [m2, m3, m0, m1])
  }

  func testAddWhileLockedThrowsUnavailableAndIsNotBuffered() throws {
    struct Locked: Error {}
    let store = GRDBDetectionStore(directoryProvider: { throw Locked() })
    XCTAssertThrowsError(try ManualTripScenarios.add(store, 1000, 1600)) {
      XCTAssertEqual($0 as? StoreError, .unavailable)
    }
    XCTAssertThrowsError(try store.setManualParking(latitude: 41.0, longitude: -40.0, tripID: 1, now: StoreFixtures.date(0))) {
      XCTAssertEqual($0 as? StoreError, .unavailable)
    }
    XCTAssertEqual(store.pendingWriteCount, 0)
    // Time validation comes first (no database needed to refuse it).
    XCTAssertThrowsError(try ManualTripScenarios.add(store, 1000, 900)) {
      XCTAssertEqual($0 as? ManualEditError, .invalidTime)
    }
  }

  func testSchemaV4Column() throws {
    let store = makeStore()
    try ManualTripScenarios.add(store, 1000, 1600)
    try store.read { db in
      let source = try XCTUnwrap(try db.columns(in: "trips").first { $0.name == "source" })
      XCTAssertTrue(source.isNotNull)
      XCTAssertEqual(source.defaultValueSQL, "'auto'")
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT source FROM trips"), "manual")
    }
    // The CHECK constraint rejects anything else (second connection: the store has no raw write).
    let other = try DatabaseQueue(path: directory.appendingPathComponent(GRDBDetectionStore.fileName).path)
    XCTAssertThrowsError(try other.write { db in
      try db.execute(sql: "UPDATE trips SET source = 'other'")
    })
    try other.close()
    XCTAssertEqual(try store.trips(limit: 1).first?.source, .manual)
  }

  /// A database written by the v3 build: v4 is applied, every trip is 'auto' and keeps its
  /// place in the list (incl. a split part's explicit key), and manual trips fit in.
  func testMigrationV3ToV4KeepsData() throws {
    let path = directory.appendingPathComponent(GRDBDetectionStore.fileName).path
    let old = try DatabaseQueue(path: path, configuration: GRDBDetectionStore.configuration())
    try StoreSchema.migrator.migrate(old, upTo: "v3_manual_edits")
    try old.write { db in
      XCTAssertFalse(try db.columns(in: "trips").contains { $0.name == "source" })
      // 1: [0, 600], 2: [2000, 2600], 3: split part of 1 listed right after it (key 1.5).
      for (start, key) in [(0.0, nil), (2000.0, nil), (300.0, 1.5)] as [(Double, Double?)] {
        try db.execute(
          sql: """
            INSERT INTO trips (startedAt, detectedAt, endedAt, status, distanceMeters, listOrder)
            VALUES (?, ?, ?, 'confirmed', 100, ?)
            """,
          arguments: [StoreFixtures.date(start), StoreFixtures.date(start), StoreFixtures.date(start + 300), key])
      }
      try db.execute(
        sql: """
          INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt, source)
          VALUES (2, 41.03, -39.97, 6, 'high', ?, ?, 'auto')
          """,
        arguments: [StoreFixtures.date(2300), StoreFixtures.date(2295)])
    }
    try old.close()

    let store = makeStore()
    let trips = try store.trips(limit: 10)
    XCTAssertEqual(trips.map(\.id), [2, 3, 1], "old rows keep list order")
    XCTAssertEqual(trips.map(\.source), [.auto, .auto, .auto])
    XCTAssertEqual(try store.lastParking()?.tripID, 2)
    try store.read { db in
      XCTAssertEqual(
        try StoreSchema.migrator.appliedIdentifiers(db),
        ["v1_trips_parkings", "v2_trip_points", "v3_manual_edits", "v4_manual_trips", "v5_car_devices", "v6_parking_note", "v7_pending_park_note"])
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trips WHERE source = 'auto'"), 3)
    }
    // A manual trip between the split part (ends 600) and trip 2.
    let m = try ManualTripScenarios.add(store, 1000, 1600)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [2, m, 3, 1])
    XCTAssertEqual(try store.mergeTrips(1, 3).tripID, 3, "old edits still work")
  }
}

// MARK: - Pure rules

final class ManualTripRuleTests: XCTestCase {
  private let now = StoreFixtures.date(100_000)

  private func trip(_ id: Int64, _ start: TimeInterval, _ end: TimeInterval?, _ status: StoredTripStatus? = .confirmed) -> StoredTrip {
    StoredTrip(id: id, startedAt: StoreFixtures.date(start), detectedAt: StoreFixtures.date(start),
               endedAt: end.map(StoreFixtures.date), status: end == nil ? nil : status)
  }

  private func valid(_ start: Date, _ end: Date, _ distance: Double? = nil) -> Bool {
    (try? ManualEdits.validateManualTrip(startedAt: start, endedAt: end, distanceMeters: distance, now: now)) != nil
  }

  func testValidateManualTrip() {
    let d = StoreFixtures.date
    XCTAssertTrue(valid(d(1000), d(1001)))
    XCTAssertTrue(valid(d(99_000), d(100_060)), "end may be up to 60 s after now")
    XCTAssertFalse(valid(d(99_000), d(100_060.001)))
    XCTAssertTrue(valid(d(0), d(86_400)), "exactly 24 h")
    XCTAssertFalse(valid(d(0), d(86_400.001)))
    XCTAssertFalse(valid(d(1000), d(1000)), "end must be after start")
    XCTAssertFalse(valid(d(1000), d(999)))
    XCTAssertTrue(valid(d(1000), d(1600), 0))
    XCTAssertTrue(valid(d(1000), d(1600), 2_000_000))
    XCTAssertFalse(valid(d(1000), d(1600), 2_000_000.001))
    XCTAssertFalse(valid(d(1000), d(1600), -0.001))
    XCTAssertFalse(valid(d(1000), d(1600), .nan))
    XCTAssertFalse(valid(d(1000), d(1600), .infinity))
    XCTAssertFalse(valid(Date(timeIntervalSince1970: .nan), d(1600)))
    XCTAssertFalse(valid(d(1000), Date(timeIntervalSince1970: .nan)))
    XCTAssertFalse(valid(Date(timeIntervalSince1970: -.infinity), d(1600)))
    XCTAssertTrue(valid(ManualEdits.earliestManualTripStart, ManualEdits.earliestManualTripStart.addingTimeInterval(60)))
    XCTAssertFalse(valid(ManualEdits.earliestManualTripStart.addingTimeInterval(-1), ManualEdits.earliestManualTripStart))
    XCTAssertThrowsError(try ManualEdits.validateManualTrip(startedAt: d(1), endedAt: d(0), distanceMeters: nil, now: now)) {
      XCTAssertEqual($0 as? ManualEditError, .invalidTime)
    }
  }

  func testOverlaps() {
    let closed = trip(1, 1000, 1600)
    let d = StoreFixtures.date
    func overlaps(_ s: TimeInterval, _ e: TimeInterval, _ t: StoredTrip, now: Date? = nil) -> Bool {
      ManualEdits.overlaps(start: d(s), end: d(e), with: t, now: now ?? self.now)
    }
    XCTAssertTrue(overlaps(1500, 2000, closed))
    XCTAssertTrue(overlaps(500, 1100, closed))
    XCTAssertTrue(overlaps(1100, 1200, closed))
    XCTAssertTrue(overlaps(0, 5000, closed))
    XCTAssertFalse(overlaps(1600, 2000, closed), "touching end")
    XCTAssertFalse(overlaps(500, 1000, closed), "touching start")
    XCTAssertFalse(overlaps(2000, 3000, closed))
    // Open trip: runs until now.
    let open = trip(2, 50_000, nil)
    XCTAssertTrue(overlaps(60_000, 60_600, open))
    XCTAssertTrue(overlaps(49_000, 50_001, open))
    XCTAssertFalse(overlaps(49_000, 50_000, open), "touching the open trip's start")
    XCTAssertFalse(overlaps(100_000, 100_050, open), "touching now")
    // Open trip "started" after now (clock jump): an instant at its start.
    XCTAssertFalse(overlaps(40_000, 45_000, open, now: d(10_000)))
    XCTAssertTrue(overlaps(49_000, 51_000, open, now: d(10_000)))
  }

  func testManualTripListKey() {
    let key = ManualEdits.manualTripListKey
    XCTAssertNil(key(nil, false, nil, nil), "first trip ever: NULL (its id)")
    XCTAssertEqual(key(nil, false, nil, 3), 2, "before the oldest")
    XCTAssertEqual(key(nil, false, nil, -1.5), -2.5)
    XCTAssertNil(key(7, true, nil, 1), "after the newest: NULL (its new id is the highest)")
    XCTAssertEqual(key(3, false, 4, 1), 3.5)
    XCTAssertEqual(key(3, false, 3.5, 1), 3.25)
  }

  func testManualParkingTripTwelveHourWindow() {
    let closed = trip(4, 0, 600)
    let end = StoreFixtures.date(600)
    let window = ManualEdits.manualParkingBindWindow
    XCTAssertEqual(window, 12 * 3600)
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: closed, now: end), .success(4))
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: closed, now: end.addingTimeInterval(window)), .success(4), "exactly 12 h")
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: closed, now: end.addingTimeInterval(window + 0.001)), .success(nil))
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: closed, now: end.addingTimeInterval(-3600)), .success(4),
                   "end after now (clock jump) binds")
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: trip(4, 0, 600, .uncertain), now: end), .success(nil))
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: trip(4, 0, 600, .recovered), now: end), .success(nil), "not confirmed")
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: trip(4, 0, nil), now: end), .failure(.tripOpen))
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: nil, now: end), .success(nil))
  }

  func testManualParkingTripRequested() {
    let newest = trip(5, 2000, 2600)
    let older = trip(4, 0, 600)
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: newest, newest: newest), .success(5))
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: older, newest: newest), .failure(.notNewestTrip))
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: nil, newest: newest), .failure(.tripNotFound))
    let uncertain = trip(6, 3000, 3600, .uncertain)
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: uncertain, newest: uncertain), .failure(.notNewestTrip))
    let open = trip(7, 4000, nil)
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: open, newest: open), .failure(.tripOpen))
    XCTAssertEqual(ManualEdits.manualParkingTrip(requested: newest, newest: open), .failure(.notNewestTrip))
  }

  func testStoredTripDecodesWithoutSource() throws {
    // A row / JSON without the v4 column is 'auto'.
    let json = #"{"id":1,"startedAt":0,"detectedAt":0}"#.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(StoredTrip.self, from: json)
    XCTAssertEqual(decoded.source, .auto)
    XCTAssertEqual(StoredTrip(id: 1, startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(0)).source, .auto)
  }
}
