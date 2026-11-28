import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// QA edge cases for manual edits (docs/DECISIONS.md "Manuel düzeltmeler"). Same scenarios
// against both stores. Runs only on macOS CI (`swift test`). Synthetic coordinates only
// (ManualEditFixtures / RouteFixtures: 41.0 / -40.0 + metres north).

enum ManualEditEdgeScenarios {
  typealias F = ManualEditFixtures

  /// Split, then split the FIRST part again: the newest piece goes between the first part and
  /// the earlier second part, all below a newer trip. Totals and the park stay put.
  static func splitFirstPartAgain(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let route = F.route(7, from: 0) // 600 m
    let a = try F.trip(store, at: 0, route: route, park: (.high, 41.02))
    let later = try F.trip(store, at: 1000, park: (.low, 41.03))

    let a2 = try XCTUnwrap(try store.splitTrip(tripID: a, pointIndex: 4).tripID, file: file, line: line) // a: 0...4, a2: 4...6
    let a1b = try XCTUnwrap(try store.splitTrip(tripID: a, pointIndex: 2).tripID, file: file, line: line) // a: 0...2, a1b: 2...4
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [later, a2, a1b, a], "chronological, newest first", file: file, line: line)

    XCTAssertEqual(try store.tripRoute(tripID: a), Array(route[0...2]), file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: a1b), Array(route[2...4]), file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: a2), Array(route[4...]), file: file, line: line)
    let trips = try store.trips(limit: 10)
    let total = trips.filter { $0.id != later }.compactMap(\.distanceMeters).reduce(0, +)
    XCTAssertEqual(total, 600, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().first { $0.latitude == 41.02 }?.tripID, a2, "park stays with the last part",
                   file: file, line: line)
    // Times are contiguous: a ends where a1b starts, a1b ends where a2 starts.
    let byID = Dictionary(uniqueKeysWithValues: trips.map { ($0.id, $0) })
    XCTAssertEqual(byID[a]?.endedAt, byID[a1b]?.startedAt, file: file, line: line)
    XCTAssertEqual(byID[a1b]?.endedAt, byID[a2]?.startedAt, file: file, line: line)

    // Only true neighbours merge: a + a2 is refused (a1b is between them).
    XCTAssertThrowsError(try store.mergeTrips(a, a2), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripsNotAdjacent, file: file, line: line)
    }
    XCTAssertEqual(try store.mergeTrips(a1b, a2).tripID, a2, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [later, a2, a], file: file, line: line)
  }

  /// Splitting the newest trip, then a manual park: the park is attached to the newest part in
  /// LIST order (the second part, which holds the automatic park) and replaces that park.
  static func manualParkAfterSplitAttachesToLastPart(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(5, from: 0), park: (.low, 41.02))
    let a2 = try XCTUnwrap(try store.splitTrip(tripID: a, pointIndex: 2).tripID, file: file, line: line)
    let result = try store.setManualParking(latitude: 41.04, longitude: -40.0, now: StoreFixtures.date(5000))
    XCTAssertEqual(result.tripID, a2, file: file, line: line)
    let parks = try store.recentParkings()
    XCTAssertEqual(parks.count, 1, "the wrong automatic point of that part is replaced", file: file, line: line)
    XCTAssertEqual(parks.first?.source, .manual, file: file, line: line)
    // A late automatic high park for the same part does not replace it (rule 5).
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high, lat: 41.05), tripID: a2), .keptManual, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.latitude, 41.04, file: file, line: line)
  }

  /// Retention purged the routes: a split is refused (no inner point), a merge still works and
  /// keeps the stored distances (no bridge segment without route points).
  static func editsOnPurgedRoutes(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(5, from: 0)) // 400 m
    let b = try F.trip(store, at: 1000, route: F.route(4, north0: 2000, from: 1000), park: (.high, 41.03)) // 300 m
    XCTAssertEqual(try store.purgeExpiredRoutes(olderThan: StoreFixtures.date(10_000)), 9, file: file, line: line)

    XCTAssertThrowsError(try store.splitTrip(tripID: a, pointIndex: 2), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .invalidSplitPoint, file: file, line: line)
    }
    let merged = try store.mergeTrips(a, b)
    XCTAssertEqual(merged.tripID, b, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: b), [], file: file, line: line)
    let trip = try XCTUnwrap(try store.trips(limit: 10).first, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).count, 1, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(trip.distanceMeters, file: file, line: line), 700, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(trip.startedAt, StoreFixtures.date(0), file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, b, "the later park stays", file: file, line: line)
  }

  /// Merge where only one side still has a route (the other purged): the route is the kept
  /// side's, the distance the sum of both stored distances.
  static func mergeOneSidePurged(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(5, from: 0)) // 400 m, ends at 600
    let bRoute = F.route(4, north0: 2000, from: 20_000)
    let b = try F.trip(store, at: 20_000, route: bRoute) // 300 m, ends at 20 600
    XCTAssertEqual(try store.purgeExpiredRoutes(olderThan: StoreFixtures.date(10_000)), 5, "only a", file: file, line: line)
    XCTAssertEqual(try store.mergeTrips(b, a).tripID, b, "argument order does not matter", file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: b), bRoute, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(try store.trips(limit: 1).first?.distanceMeters, file: file, line: line), 700, accuracy: 0.01,
                   file: file, line: line)
  }

  /// deleteAllHistory after splits: no list key survives; new trips list by id and a new split
  /// lands between its original and the next trip.
  static func listOrderAfterDeleteAll(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let old = try F.trip(store, at: 0, route: F.route(5, from: 0))
    try F.trip(store, at: 1000)
    try store.splitTrip(tripID: old, pointIndex: 2)
    try store.deleteAllHistory()
    XCTAssertEqual(try store.trips(limit: 10).count, 0, file: file, line: line)

    let x = try F.trip(store, at: 2000, route: F.route(5, from: 2000))
    let y = try F.trip(store, at: 3000)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [y, x], file: file, line: line)
    let x2 = try XCTUnwrap(try store.splitTrip(tripID: x, pointIndex: 2).tripID, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [y, x2, x], file: file, line: line)
    let z = try F.trip(store, at: 4000)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [z, y, x2, x], "a new trip is above every split part", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 2).map(\.id), [z, y], "limit applies in list order", file: file, line: line)
  }

  /// Deleting the trip between two others makes them neighbours; merging bridges the gap
  /// with the straight segment between the routes (the stretch of the deleted trip).
  static func mergeAcrossDeletedTripBridgesDistance(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(3, from: 0)) // 0–200 m: 200 m
    let gap = try F.trip(store, at: 1000, route: F.route(3, north0: 300, from: 1000))
    let c = try F.trip(store, at: 2000, route: F.route(3, north0: 1000, from: 2000)) // 1000–1200 m: 200 m
    XCTAssertThrowsError(try store.mergeTrips(a, c), file: file, line: line)
    try store.deleteTrip(tripID: gap)
    XCTAssertEqual(try store.mergeTrips(a, c).tripID, c, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(try store.trips(limit: 1).first?.distanceMeters, file: file, line: line), 1200, accuracy: 0.01,
                   "200 + 800 bridge + 200", file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: c).count, 6, file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try splitFirstPartAgain(make())
    try manualParkAfterSplitAttachesToLastPart(make())
    try editsOnPurgedRoutes(make())
    try mergeOneSidePurged(make())
    try listOrderAfterDeleteAll(make())
    try mergeAcrossDeletedTripBridgesDistance(make())
  }
}

final class InMemoryManualEditEdgeTests: XCTestCase {
  func testSameEdgeCasesAsSQLiteStore() throws {
    try ManualEditEdgeScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBManualEditEdgeTests: TemporaryDirectoryTestCase {
  private func fresh() -> DetectionStore {
    let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return GRDBDetectionStore(directoryProvider: { dir })
  }

  func testSplitFirstPartAgain() throws { try ManualEditEdgeScenarios.splitFirstPartAgain(fresh()) }
  func testManualParkAfterSplit() throws { try ManualEditEdgeScenarios.manualParkAfterSplitAttachesToLastPart(fresh()) }
  func testEditsOnPurgedRoutes() throws { try ManualEditEdgeScenarios.editsOnPurgedRoutes(fresh()) }
  func testMergeOneSidePurged() throws { try ManualEditEdgeScenarios.mergeOneSidePurged(fresh()) }
  func testListOrderAfterDeleteAll() throws { try ManualEditEdgeScenarios.listOrderAfterDeleteAll(fresh()) }
  func testMergeAcrossDeletedTrip() throws { try ManualEditEdgeScenarios.mergeAcrossDeletedTripBridgesDistance(fresh()) }

  /// The list key survives a relaunch (schema column, not memory).
  func testSplitOrderSurvivesRelaunch() throws {
    var store: GRDBDetectionStore? = makeStore()
    let a = try ManualEditFixtures.trip(store!, at: 0, route: ManualEditFixtures.route(5, from: 0))
    let later = try ManualEditFixtures.trip(store!, at: 1000)
    let a2 = try XCTUnwrap(try store!.splitTrip(tripID: a, pointIndex: 2).tripID)
    store = nil
    XCTAssertEqual(try makeStore().trips(limit: 10).map(\.id), [later, a2, a])
  }
}
