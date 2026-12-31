import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// Manual edits (docs/DECISIONS.md "Manuel düzeltmeler"): confirm / unconfirm, manual park,
// delete, split, merge. Same scenarios against both stores; SQLite-only checks (bytes on
// disk, migration v2 → v3) below. Synthetic coordinates only (41.0±0.1 / -40.0±0.1).
// Runs on macOS CI (`swift test`).

enum ManualEditFixtures {
  /// A closed trip starting at `start` (s after t0), ending 600 s later, with an optional
  /// route (timestamps must lie inside the trip) and an optional automatic park at its end.
  @discardableResult
  static func trip(
    _ store: DetectionStore, at start: TimeInterval, route: [RoutePoint] = [],
    status: TripStatus = .confirmed, park: (Confidence, Double)? = nil
  ) throws -> Int64 {
    let id = try store.beginTrip(startedAt: StoreFixtures.date(start))
    if !route.isEmpty { try store.appendRoutePoints(route, tripID: id, maxPoints: 5000) }
    try store.endTrip(tripID: id, status: status, endedAt: StoreFixtures.date(start + 600))
    if let park {
      try store.saveParking(StoreFixtures.park(start + 600, park.0, lat: park.1), tripID: id)
    }
    return id
  }

  /// `count` points 100 m apart going north from `north0` metres, 10 s apart from `start`.
  static func route(_ count: Int, north0: Double = 0, from start: TimeInterval) -> [RoutePoint] {
    (0..<count).map { RouteFixtures.point(north: north0 + Double($0) * 100, at: start + Double($0) * 10) }
  }
}

enum ManualEditScenarios {
  typealias F = ManualEditFixtures

  // MARK: Confirm / unconfirm

  static func confirmUncertainWritesNoPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, park: (.high, 41.02))
    let b = try F.trip(store, at: 1000, status: .uncertain)
    let result = try store.setTripConfirmed(tripID: b, confirmed: true)
    XCTAssertEqual(result.tripID, b, file: file, line: line)
    XCTAssertFalse(result.currentParkingChanged, "no retroactive park", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == b }?.status, .confirmed, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [a], file: file, line: line)
    // Same status again: no-op.
    XCTAssertFalse(try store.setTripConfirmed(tripID: b, confirmed: true).currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == b }?.status, .confirmed, file: file, line: line)
  }

  static func unconfirmDeletesParkAndCurrentFallsBack(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, park: (.high, 41.02))
    let b = try F.trip(store, at: 1000, park: (.low, 41.03))
    XCTAssertEqual(try store.lastParking()?.tripID, b, file: file, line: line)

    let result = try store.setTripConfirmed(tripID: b, confirmed: false)
    XCTAssertTrue(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, a, "the previous park is current again", file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.latitude, 41.02, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == b }?.status, .uncertain, file: file, line: line)
    // Rule 1 holds for the now uncertain trip.
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(1600, .high), tripID: b), .rejectedUncertainTrip, file: file, line: line)
    // Re-confirming does not bring the park back.
    try store.setTripConfirmed(tripID: b, confirmed: true)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [a], file: file, line: line)

    // Unconfirm a non-current trip: current park unchanged.
    let c = try F.trip(store, at: 2000, park: (.high, 41.04))
    XCTAssertFalse(try store.setTripConfirmed(tripID: a, confirmed: false).currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [c], file: file, line: line)
    // Last park gone: no current park.
    let last = try store.setTripConfirmed(tripID: c, confirmed: false)
    XCTAssertTrue(last.currentParkingChanged, file: file, line: line)
    XCTAssertNil(last.currentParking, file: file, line: line)
    XCTAssertNil(try store.lastParking(), file: file, line: line)
  }

  static func confirmRefusals(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let open = try store.beginTrip(startedAt: StoreFixtures.date(0))
    XCTAssertThrowsError(try store.setTripConfirmed(tripID: open, confirmed: false), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripOpen, file: file, line: line)
    }
    XCTAssertNil(try store.trips(limit: 1).first?.status, "open trip untouched", file: file, line: line)
    XCTAssertThrowsError(try store.setTripConfirmed(tripID: 999_999, confirmed: true), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripNotFound, file: file, line: line)
    }
  }

  // MARK: Manual park

  static func manualParkReplacesTripParkAndWins(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, park: (.low, 41.02))
    let result = try store.setManualParking(latitude: 41.05, longitude: -39.95, now: StoreFixtures.date(5000))
    XCTAssertEqual(result.tripID, a, "attached to the newest closed trip", file: file, line: line)
    XCTAssertTrue(result.currentParkingChanged, file: file, line: line)
    let manual = try XCTUnwrap(try store.lastParking(), file: file, line: line)
    XCTAssertEqual(result.currentParking, manual, file: file, line: line)
    XCTAssertEqual(manual.source, .manual, file: file, line: line)
    XCTAssertEqual(manual.confidence, .high, file: file, line: line)
    XCTAssertEqual(manual.latitude, 41.05, file: file, line: line)
    XCTAssertEqual(manual.longitude, -39.95, file: file, line: line)
    XCTAssertEqual(manual.accuracy, ManualEdits.manualAccuracy, file: file, line: line)
    XCTAssertEqual(manual.parkedAt, StoreFixtures.date(5000), file: file, line: line)
    XCTAssertEqual(manual.tripID, a, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().count, 1, "the wrong automatic point is replaced, not kept", file: file, line: line)

    // No automatic park of the same trip replaces it, neither low nor high (rule 5).
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .low, lat: 41.06), tripID: a), .keptManual, file: file, line: line)
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high, lat: 41.06), tripID: a), .keptManual, file: file, line: line)
    // A trip-less low park that is not newer is rejected too (rule 3: manual is high).
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(4000, .low, lat: 41.06), tripID: nil), .keptHigherConfidence,
                   file: file, line: line)
    XCTAssertEqual(try store.lastParking(), manual, file: file, line: line)
    // A second manual correction replaces the first one.
    try store.setManualParking(latitude: 41.07, longitude: -39.96, now: StoreFixtures.date(5100))
    XCTAssertEqual(try store.recentParkings().map(\.latitude), [41.07], file: file, line: line)

    // The next trip's park (even low) becomes current; the manual one stays as an alternative.
    let b = try F.trip(store, at: 6000, park: (.low, 41.08))
    XCTAssertEqual(try store.lastParking()?.tripID, b, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.source), [.auto, .manual], file: file, line: line)
    // Keep last 3 applies: two more trips prune the manual park.
    try F.trip(store, at: 7000, park: (.high, 41.09))
    try F.trip(store, at: 8000, park: (.high, 41.091))
    XCTAssertFalse(try store.recentParkings().contains { $0.source == .manual }, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().count, ParkingPolicy.keepCount, file: file, line: line)
  }

  /// "Karar günlüğü": metres between the automatic park and the user's pin. 0.0001° N = 11.1 m.
  static func manualParkReportsTheCorrection(_ make: () throws -> DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    func pin(_ store: DetectionStore, lat: Double, at: TimeInterval = 1000) throws -> Double? {
      try store.setManualParking(latitude: lat, longitude: -39.99, now: StoreFixtures.date(at)).correctedMeters
    }
    let store = try make()
    XCTAssertNil(try pin(store, lat: 41.02), "no park before", file: file, line: line)
    try F.trip(store, at: 2000, park: (.high, 41.02))
    XCTAssertEqual(try XCTUnwrap(try pin(store, lat: 41.0201, at: 3000), file: file, line: line), 11.1, accuracy: 0.1, file: file, line: line)
    XCTAssertNil(try pin(store, lat: 41.0202, at: 3100), "the old park is the user's own", file: file, line: line)

    let far = try make()
    try F.trip(far, at: 0, park: (.high, 41.02))
    XCTAssertNil(try pin(far, lat: 41.03), "1.1 km: another place", file: file, line: line)
    let limit = try make()
    try F.trip(limit, at: 0, park: (.high, 41.02))
    XCTAssertNotNil(try pin(limit, lat: 41.0244), "489 m", file: file, line: line)
    let beyond = try make()
    try F.trip(beyond, at: 0, park: (.high, 41.02))
    XCTAssertNil(try pin(beyond, lat: 41.0246), "512 m", file: file, line: line)

    // The newest trip's own park was missed: the old park is an earlier trip's.
    for status in [TripStatus.confirmed, .uncertain] {
      let missing = try make()
      try F.trip(missing, at: 0, park: (.high, 41.02))
      try F.trip(missing, at: 2000, status: status)
      XCTAssertNil(try pin(missing, lat: 41.0201, at: 3000), "\(status)", file: file, line: line)
    }

    // After 12 h the pin is attached to no trip, but it still corrects the same park.
    let late = try make()
    try F.trip(late, at: 0, park: (.high, 41.02))
    XCTAssertNotNil(try pin(late, lat: 41.0201, at: 13 * 3600), file: file, line: line)

    let unlinked = try make()
    try F.trip(unlinked, at: 0, status: .uncertain, park: (.low, 41.02))
    XCTAssertEqual(try XCTUnwrap(try pin(unlinked, lat: 41.0201), file: file, line: line), 11.1, accuracy: 0.1, file: file, line: line)
  }

  static func manualParkTripChoiceAndRefusals(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    // No trip at all: stored without trip.
    let none = try store.setManualParking(latitude: 41.01, longitude: -40.01, now: StoreFixtures.date(100))
    XCTAssertNil(none.tripID, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.source, .manual, file: file, line: line)
    // Newest trip uncertain: no trip (an uncertain trip has no park).
    try F.trip(store, at: 1000, status: .uncertain)
    let uncertain = try store.setManualParking(latitude: 41.02, longitude: -40.02, now: StoreFixtures.date(2000))
    XCTAssertNil(uncertain.tripID, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.latitude, 41.02, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().count, 2, file: file, line: line)

    // Invalid coordinates: nothing written.
    for (lat, lon) in [(Double.nan, -40.0), (41.0, .infinity), (90.5, -40.0), (41.0, -180.5), (-91, 0)] {
      XCTAssertThrowsError(try store.setManualParking(latitude: lat, longitude: lon, now: StoreFixtures.date(3000)),
                           file: file, line: line) {
        XCTAssertEqual($0 as? ManualEditError, .invalidCoordinate, file: file, line: line)
      }
    }
    // Newest trip open (a trip in progress): refused.
    _ = try store.beginTrip(startedAt: StoreFixtures.date(4000))
    XCTAssertThrowsError(try store.setManualParking(latitude: 41.03, longitude: -40.03, now: StoreFixtures.date(4100)),
                         file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripOpen, file: file, line: line)
    }
    XCTAssertEqual(try store.recentParkings().count, 2, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.latitude, 41.02, file: file, line: line)
  }

  // MARK: Delete

  static func deleteTripRemovesEverythingAndCurrentFallsBack(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, route: F.route(3, from: 0), park: (.high, 41.02))
    let b = try F.trip(store, at: 1000, route: F.route(3, north0: 1000, from: 1000), park: (.low, 41.03))

    let result = try store.deleteTrip(tripID: b)
    XCTAssertEqual(result.tripID, b, file: file, line: line)
    XCTAssertTrue(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, a, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [a], file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: b), [], file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [a], "the park is deleted, not detached", file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: a).count, 3, "other trips untouched", file: file, line: line)

    XCTAssertThrowsError(try store.deleteTrip(tripID: b), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripNotFound, file: file, line: line)
    }
    // Deleting a trip whose park is not current keeps the current park.
    let c = try F.trip(store, at: 2000, park: (.high, 41.04))
    XCTAssertFalse(try store.deleteTrip(tripID: a).currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, c, file: file, line: line)
    // Last park gone.
    let last = try store.deleteTrip(tripID: c)
    XCTAssertTrue(last.currentParkingChanged, file: file, line: line)
    XCTAssertNil(last.currentParking, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).count, 0, file: file, line: line)

    // Open trip: refused, route kept.
    let open = try store.beginTrip(startedAt: StoreFixtures.date(3000))
    try store.appendRoutePoints(F.route(2, from: 3000), tripID: open, maxPoints: 5000)
    XCTAssertThrowsError(try store.deleteTrip(tripID: open), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripOpen, file: file, line: line)
    }
    XCTAssertEqual(try store.tripRoute(tripID: open).count, 2, file: file, line: line)
    // Ids are never reused after a delete.
    XCTAssertGreaterThan(try store.beginTrip(startedAt: StoreFixtures.date(4000)), open, file: file, line: line)
  }

  // MARK: Split

  static func splitMovesPointsDistanceAndPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let route = F.route(6, from: 0) // 500 m, t = 0...50 s
    let trip = try F.trip(store, at: 0, route: route, park: (.high, 41.02))
    let later = try F.trip(store, at: 1000, park: (.low, 41.03)) // a newer trip, listed first
    let parkBefore = try store.lastParking()

    let result = try store.splitTrip(tripID: trip, pointIndex: 2)
    let second = try XCTUnwrap(result.tripID, file: file, line: line)
    XCTAssertGreaterThan(second, later, "new AUTOINCREMENT id", file: file, line: line)
    XCTAssertFalse(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.lastParking(), parkBefore, file: file, line: line)

    // List order: the second part right after the first, below the newer trip.
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [later, second, trip], file: file, line: line)
    let trips = try store.trips(limit: 10)
    let p1 = try XCTUnwrap(trips.first { $0.id == trip }, file: file, line: line)
    let p2 = try XCTUnwrap(trips.first { $0.id == second }, file: file, line: line)
    XCTAssertEqual(p1.startedAt, StoreFixtures.date(0), file: file, line: line)
    XCTAssertEqual(p1.endedAt, route[2].timestamp, file: file, line: line)
    XCTAssertEqual(p2.startedAt, route[2].timestamp, file: file, line: line)
    XCTAssertEqual(p2.detectedAt, route[2].timestamp, file: file, line: line)
    XCTAssertEqual(p2.endedAt, StoreFixtures.date(600), file: file, line: line)
    XCTAssertLessThanOrEqual(p1.startedAt, p1.detectedAt, file: file, line: line)
    XCTAssertEqual(p1.status, .confirmed, file: file, line: line)
    XCTAssertEqual(p2.status, .confirmed, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(p1.distanceMeters, file: file, line: line), 200, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(p2.distanceMeters, file: file, line: line), 300, accuracy: 0.01, file: file, line: line)
    // Routes: the split point is in both parts.
    XCTAssertEqual(try store.tripRoute(tripID: trip), Array(route[0...2]), file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: second), Array(route[2...]), file: file, line: line)
    // Park: with the second part.
    let parks = try store.recentParkings()
    XCTAssertEqual(parks.first { $0.latitude == 41.02 }?.tripID, second, file: file, line: line)

    // Splitting the second part again keeps the order and the totals.
    let third = try XCTUnwrap(try store.splitTrip(tripID: second, pointIndex: 1).tripID, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [later, third, second, trip], file: file, line: line)
    let total = try store.trips(limit: 10).filter { $0.id != later }.compactMap(\.distanceMeters).reduce(0, +)
    XCTAssertEqual(total, 500, accuracy: 0.01, "distance total kept", file: file, line: line)
    XCTAssertEqual(try store.recentParkings().first { $0.latitude == 41.02 }?.tripID, third, file: file, line: line)
  }

  static func splitRefusals(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try F.trip(store, at: 0, route: F.route(4, from: 0), park: (.high, 41.02))
    for index in [0, 3, 4, -1, 1000] {
      XCTAssertThrowsError(try store.splitTrip(tripID: trip, pointIndex: index), "index \(index)", file: file, line: line) {
        XCTAssertEqual($0 as? ManualEditError, .invalidSplitPoint, file: file, line: line)
      }
    }
    let short = try F.trip(store, at: 1000, route: F.route(2, from: 1000))
    XCTAssertThrowsError(try store.splitTrip(tripID: short, pointIndex: 1), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .invalidSplitPoint, file: file, line: line)
    }
    let bare = try F.trip(store, at: 2000)
    XCTAssertThrowsError(try store.splitTrip(tripID: bare, pointIndex: 1), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .invalidSplitPoint, file: file, line: line)
    }
    XCTAssertThrowsError(try store.splitTrip(tripID: 999_999, pointIndex: 1), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripNotFound, file: file, line: line)
    }
    let open = try store.beginTrip(startedAt: StoreFixtures.date(3000))
    try store.appendRoutePoints(F.route(4, from: 3000), tripID: open, maxPoints: 5000)
    XCTAssertThrowsError(try store.splitTrip(tripID: open, pointIndex: 1), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripOpen, file: file, line: line)
    }
    // Nothing changed by the refusals.
    XCTAssertEqual(try store.trips(limit: 10).count, 4, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: trip).count, 4, file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, trip, file: file, line: line)
  }

  static func splitUncertainKeepsStatusInBothParts(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try F.trip(store, at: 0, route: F.route(5, from: 0), status: .uncertain)
    let second = try XCTUnwrap(try store.splitTrip(tripID: trip, pointIndex: 2).tripID, file: file, line: line)
    let statuses = try store.trips(limit: 10).map(\.status)
    XCTAssertEqual(statuses, [.uncertain, .uncertain], file: file, line: line)
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(600, .high), tripID: second), .rejectedUncertainTrip, file: file, line: line)
  }

  // MARK: Merge

  static func mergeJoinsRoutesDistanceAndKeepsLaterPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let routeA = F.route(3, from: 0) // 0...200 m
    let routeB = F.route(3, north0: 1000, from: 1000) // 1000...1200 m
    let a = try F.trip(store, at: 0, route: routeA, park: (.high, 41.02))
    let b = try F.trip(store, at: 1000, route: routeB, park: (.low, 41.03))
    let currentBefore = try store.lastParking()

    // Argument order does not matter.
    let result = try store.mergeTrips(b, a)
    XCTAssertEqual(result.tripID, b, "the later trip's row is kept", file: file, line: line)
    XCTAssertFalse(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(try store.lastParking(), currentBefore, file: file, line: line)
    let trips = try store.trips(limit: 10)
    XCTAssertEqual(trips.map(\.id), [b], file: file, line: line)
    let merged = try XCTUnwrap(trips.first, file: file, line: line)
    XCTAssertEqual(merged.startedAt, StoreFixtures.date(0), file: file, line: line)
    XCTAssertEqual(merged.detectedAt, StoreFixtures.date(0), file: file, line: line)
    XCTAssertEqual(merged.endedAt, StoreFixtures.date(1600), file: file, line: line)
    XCTAssertEqual(merged.status, .confirmed, file: file, line: line)
    // 200 + 200 + the 800 m gap between the trips.
    XCTAssertEqual(try XCTUnwrap(merged.distanceMeters, file: file, line: line), 1200, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: b), routeA + routeB, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: a), [], file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [b], "the park in between is deleted", file: file, line: line)
  }

  static func mergeAdjacencyAndRefusals(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try F.trip(store, at: 0, park: (.high, 41.02))
    let b = try F.trip(store, at: 1000)
    let c = try F.trip(store, at: 2000)
    for (x, y) in [(a, c), (c, a), (b, b)] {
      XCTAssertThrowsError(try store.mergeTrips(x, y), file: file, line: line) {
        XCTAssertEqual($0 as? ManualEditError, .tripsNotAdjacent, file: file, line: line)
      }
    }
    XCTAssertThrowsError(try store.mergeTrips(a, 999_999), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripNotFound, file: file, line: line)
    }
    let open = try store.beginTrip(startedAt: StoreFixtures.date(3000))
    XCTAssertThrowsError(try store.mergeTrips(c, open), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripOpen, file: file, line: line)
    }
    XCTAssertEqual(try store.trips(limit: 10).count, 4, "nothing changed", file: file, line: line)
    // After deleting b, a and c are adjacent.
    try store.deleteTrip(tripID: b)
    XCTAssertEqual(try store.mergeTrips(a, c).tripID, c, file: file, line: line)
    // An open trip in between blocks a merge of the trips around it.
    let d = try F.trip(store, at: 4000)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [d, open, c], file: file, line: line)
    XCTAssertThrowsError(try store.mergeTrips(c, d), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripsNotAdjacent, file: file, line: line)
    }
  }

  static func mergeWithUncertainIsUncertainWithoutPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let older = try F.trip(store, at: 0, park: (.high, 41.01))
    let a = try F.trip(store, at: 1000, park: (.high, 41.02))
    let b = try F.trip(store, at: 2000, status: .uncertain)
    let result = try store.mergeTrips(a, b)
    XCTAssertTrue(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, older, "a's park is gone; the older one is current", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == b }?.status, .uncertain, file: file, line: line)

    // Uncertain first, confirmed (with park) second: the second's park is deleted too.
    let c = try F.trip(store, at: 3000, park: (.high, 41.03))
    let r2 = try store.mergeTrips(b, c)
    XCTAssertEqual(r2.tripID, c, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == c }?.status, .uncertain, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [older], file: file, line: line)
  }

  /// Split then merge back: same route (the duplicated split point is dropped) and distance.
  static func splitThenMergeRoundTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let route = F.route(6, from: 0)
    let trip = try F.trip(store, at: 0, route: route, park: (.high, 41.02))
    let second = try XCTUnwrap(try store.splitTrip(tripID: trip, pointIndex: 3).tripID, file: file, line: line)
    XCTAssertEqual(try store.mergeTrips(trip, second).tripID, second, file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: second), route, file: file, line: line)
    let merged = try XCTUnwrap(try store.trips(limit: 10).first, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).count, 1, file: file, line: line)
    XCTAssertEqual(try XCTUnwrap(merged.distanceMeters, file: file, line: line), 500, accuracy: 0.01, file: file, line: line)
    XCTAssertEqual(merged.startedAt, StoreFixtures.date(0), file: file, line: line)
    XCTAssertEqual(merged.endedAt, StoreFixtures.date(600), file: file, line: line)
    XCTAssertEqual(try store.lastParking()?.tripID, second, file: file, line: line)

    // A split part next to a newer trip: only the true neighbour merges.
    let later = try F.trip(store, at: 1000, route: F.route(3, north0: 2000, from: 1000))
    let tail = try XCTUnwrap(try store.splitTrip(tripID: second, pointIndex: 2).tripID, file: file, line: line)
    XCTAssertThrowsError(try store.mergeTrips(second, later), file: file, line: line) {
      XCTAssertEqual($0 as? ManualEditError, .tripsNotAdjacent, file: file, line: line)
    }
    XCTAssertEqual(try store.mergeTrips(tail, later).tripID, later, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).map(\.id), [later, second], file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try confirmUncertainWritesNoPark(make())
    try unconfirmDeletesParkAndCurrentFallsBack(make())
    try confirmRefusals(make())
    try manualParkReplacesTripParkAndWins(make())
    try manualParkTripChoiceAndRefusals(make())
    try manualParkReportsTheCorrection(make)
    try deleteTripRemovesEverythingAndCurrentFallsBack(make())
    try splitMovesPointsDistanceAndPark(make())
    try splitRefusals(make())
    try splitUncertainKeepsStatusInBothParts(make())
    try mergeJoinsRoutesDistanceAndKeepsLaterPark(make())
    try mergeAdjacencyAndRefusals(make())
    try mergeWithUncertainIsUncertainWithoutPark(make())
    try splitThenMergeRoundTrip(make())
  }
}

final class InMemoryManualEditTests: XCTestCase {
  func testSameManualEditRulesAsSQLiteStore() throws {
    try ManualEditScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBManualEditTests: TemporaryDirectoryTestCase {
  private func fresh() -> DetectionStore {
    let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return GRDBDetectionStore(directoryProvider: { dir })
  }

  func testConfirmUncertainWritesNoPark() throws { try ManualEditScenarios.confirmUncertainWritesNoPark(fresh()) }
  func testUnconfirmDeletesParkAndCurrentFallsBack() throws { try ManualEditScenarios.unconfirmDeletesParkAndCurrentFallsBack(fresh()) }
  func testConfirmRefusals() throws { try ManualEditScenarios.confirmRefusals(fresh()) }
  func testManualParkReplacesTripParkAndWins() throws { try ManualEditScenarios.manualParkReplacesTripParkAndWins(fresh()) }
  func testManualParkReportsTheCorrection() throws { try ManualEditScenarios.manualParkReportsTheCorrection(fresh) }
  func testManualParkTripChoiceAndRefusals() throws { try ManualEditScenarios.manualParkTripChoiceAndRefusals(fresh()) }
  func testDeleteTrip() throws { try ManualEditScenarios.deleteTripRemovesEverythingAndCurrentFallsBack(fresh()) }
  func testSplit() throws { try ManualEditScenarios.splitMovesPointsDistanceAndPark(fresh()) }
  func testSplitRefusals() throws { try ManualEditScenarios.splitRefusals(fresh()) }
  func testSplitUncertain() throws { try ManualEditScenarios.splitUncertainKeepsStatusInBothParts(fresh()) }
  func testMerge() throws { try ManualEditScenarios.mergeJoinsRoutesDistanceAndKeepsLaterPark(fresh()) }
  func testMergeAdjacencyAndRefusals() throws { try ManualEditScenarios.mergeAdjacencyAndRefusals(fresh()) }
  func testMergeWithUncertain() throws { try ManualEditScenarios.mergeWithUncertainIsUncertainWithoutPark(fresh()) }
  func testSplitThenMergeRoundTrip() throws { try ManualEditScenarios.splitThenMergeRoundTrip(fresh()) }

  // MARK: Bytes on disk

  private static func bytes(of value: Double) -> Data {
    var bits = value.bitPattern.bigEndian // SQLite stores REAL big-endian
    return Data(bytes: &bits, count: 8)
  }

  private func assertAbsentOnDisk(_ values: [Double], file: StaticString = #filePath, line: UInt = #line) throws {
    let main = try Data(contentsOf: directory.appendingPathComponent(GRDBDetectionStore.fileName))
    let walURL = directory.appendingPathComponent(GRDBDetectionStore.fileName + "-wal")
    let wal = FileManager.default.fileExists(atPath: walURL.path) ? try Data(contentsOf: walURL) : Data()
    for value in values {
      XCTAssertNil(main.range(of: Self.bytes(of: value)), "deleted coordinate left in the database file", file: file, line: line)
      XCTAssertNil(wal.range(of: Self.bytes(of: value)), "deleted coordinate left in the WAL", file: file, line: line)
    }
  }

  /// "Tek yolculuğu silme": no route or park coordinate of the deleted trip remains in the
  /// database file or the WAL; the other trip's data is still there.
  func testDeletedTripLeavesNoCoordinatesOnDisk() throws {
    let store = makeStore()
    let keptRoute = (0..<5).map {
      RoutePoint(latitude: 41.0311 + Double($0) * 0.0004, longitude: -39.9811, accuracy: 6, timestamp: StoreFixtures.date(Double($0) * 10))
    }
    let kept = try ManualEditFixtures.trip(store, at: 0, route: keptRoute, park: (.high, 41.0399))
    let route = (0..<40).map {
      RoutePoint(latitude: 41.0712 + Double($0) * 0.0003, longitude: -39.9387 - Double($0) * 0.0002,
                 accuracy: 7, timestamp: StoreFixtures.date(1000 + Double($0) * 5))
    }
    let deleted = try ManualEditFixtures.trip(store, at: 1000, route: route, park: (.low, 41.0866))
    try store.deleteTrip(tripID: deleted)

    try assertAbsentOnDisk(route.flatMap { [$0.latitude, $0.longitude] } + [41.0866])
    let main = try Data(contentsOf: directory.appendingPathComponent(GRDBDetectionStore.fileName))
    XCTAssertNotNil(main.range(of: Self.bytes(of: keptRoute[2].latitude)), "control: kept data is on disk")
    XCTAssertEqual(try store.lastParking()?.tripID, kept)
  }

  /// "Benim aracım değildi" and merge delete parks: their coordinates go from disk as well.
  func testUnconfirmAndMergeLeaveNoParkCoordinatesOnDisk() throws {
    let store = makeStore()
    let a = try ManualEditFixtures.trip(store, at: 0, park: (.high, 41.0123))
    let b = try ManualEditFixtures.trip(store, at: 1000, park: (.high, 41.0456))
    let c = try ManualEditFixtures.trip(store, at: 2000, park: (.high, 41.0789))
    try store.setTripConfirmed(tripID: c, confirmed: false)
    try store.mergeTrips(a, b) // a's park (the one in between) is deleted
    XCTAssertEqual(try store.recentParkings().map(\.latitude), [41.0456])
    try assertAbsentOnDisk([41.0123, 41.0789])
  }

  /// A refused edit rolls back: nothing of a half-done edit is visible.
  func testRefusedEditWritesNothing() throws {
    let store = makeStore()
    let a = try ManualEditFixtures.trip(store, at: 0, route: ManualEditFixtures.route(4, from: 0), park: (.high, 41.02))
    let before = try (store.trips(limit: 10), store.recentParkings(), store.tripRoute(tripID: a))
    XCTAssertThrowsError(try store.splitTrip(tripID: a, pointIndex: 3))
    XCTAssertThrowsError(try store.mergeTrips(a, a))
    XCTAssertEqual(try store.trips(limit: 10), before.0)
    XCTAssertEqual(try store.recentParkings(), before.1)
    XCTAssertEqual(try store.tripRoute(tripID: a), before.2)
  }

  func testManualEditsWhileLockedThrowUnavailableAndAreNotBuffered() throws {
    struct Locked: Error {}
    let store = GRDBDetectionStore(directoryProvider: { throw Locked() })
    XCTAssertThrowsError(try store.setManualParking(latitude: 41.0, longitude: -40.0, now: StoreFixtures.date(0))) {
      XCTAssertEqual($0 as? StoreError, .unavailable)
    }
    XCTAssertThrowsError(try store.deleteTrip(tripID: 1)) { XCTAssertEqual($0 as? StoreError, .unavailable) }
    XCTAssertEqual(store.pendingWriteCount, 0)
    // Coordinate validation comes first (no database needed to refuse it).
    XCTAssertThrowsError(try store.setManualParking(latitude: .nan, longitude: -40.0, now: StoreFixtures.date(0))) {
      XCTAssertEqual($0 as? ManualEditError, .invalidCoordinate)
    }
  }

  // MARK: Schema v3

  func testSchemaV3Columns() throws {
    let store = makeStore()
    try store.setManualParking(latitude: 41.0, longitude: -40.0, now: StoreFixtures.date(0))
    try store.read { db in
      let source = try XCTUnwrap(try db.columns(in: "parkings").first { $0.name == "source" })
      XCTAssertTrue(source.isNotNull)
      XCTAssertEqual(source.defaultValueSQL, "'auto'")
      XCTAssertEqual(try String.fetchOne(db, sql: "SELECT source FROM parkings"), "manual")
      XCTAssertNotNil(try db.columns(in: "trips").first { $0.name == "listOrder" })
    }
    // The CHECK constraint rejects anything else (second connection: the store has no raw write).
    let other = try DatabaseQueue(path: directory.appendingPathComponent(GRDBDetectionStore.fileName).path)
    XCTAssertThrowsError(try other.write { db in
      try db.execute(sql: "UPDATE parkings SET source = 'other'")
    })
    try other.close()
    XCTAssertEqual(try store.lastParking()?.source, .manual)
  }

  /// A database written by the v2 build: v3 is applied, every park is 'auto', every trip
  /// keeps its place in the list, and the new edits work on the old rows.
  func testMigrationV2ToV3KeepsData() throws {
    let path = directory.appendingPathComponent(GRDBDetectionStore.fileName).path
    let old = try DatabaseQueue(path: path, configuration: GRDBDetectionStore.configuration())
    try StoreSchema.migrator.migrate(old, upTo: "v2_trip_points")
    try old.write { db in
      XCTAssertFalse(try db.columns(in: "parkings").contains { $0.name == "source" })
      for (start, lat) in [(0.0, 41.03), (1000.0, 41.04)] {
        try db.execute(
          sql: "INSERT INTO trips (startedAt, detectedAt, endedAt, status, distanceMeters) VALUES (?, ?, ?, 'confirmed', 100)",
          arguments: [StoreFixtures.date(start), StoreFixtures.date(start), StoreFixtures.date(start + 600)])
        let trip = db.lastInsertedRowID
        try db.execute(
          sql: """
            INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt)
            VALUES (?, ?, -39.97, 6, 'low', ?, ?)
            """,
          arguments: [trip, lat, StoreFixtures.date(start + 600), StoreFixtures.date(start + 595)])
      }
    }
    try old.close()

    let store = makeStore()
    let trips = try store.trips(limit: 10)
    XCTAssertEqual(trips.map(\.id), [2, 1], "old rows keep write order")
    XCTAssertEqual(try store.recentParkings().map(\.source), [.auto, .auto])
    try store.read { db in
      XCTAssertEqual(try StoreSchema.migrator.appliedIdentifiers(db), ["v1_trips_parkings", "v2_trip_points", "v3_manual_edits", "v4_manual_trips", "v5_car_devices", "v6_parking_note", "v7_pending_park_note"])
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trips WHERE listOrder IS NOT NULL"), 0)
    }
    // Edits on migrated rows.
    let manual = try store.setManualParking(latitude: 41.05, longitude: -39.95, now: StoreFixtures.date(5000))
    XCTAssertEqual(manual.tripID, 2)
    XCTAssertEqual(try store.recentParkings().map(\.source), [.manual, .auto])
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(1600, .high), tripID: 2), .keptManual)
    XCTAssertEqual(try store.mergeTrips(1, 2).tripID, 2)
    XCTAssertEqual(try XCTUnwrap(try store.trips(limit: 1).first?.distanceMeters), 200, accuracy: 0.01)
  }
}

// MARK: - Pure rules

final class ManualEditRuleTests: XCTestCase {
  private func stored(_ id: Int64, _ confidence: Confidence, trip: Int64?, source: ParkingSource) -> StoredParking {
    StoredParking(id: id, tripID: trip, point: StoreFixtures.park(100, confidence), source: source)
  }

  func testPolicyRule5ManualBeatsAutomaticOfTheSameTrip() {
    let decide = ParkingPolicy.decision
    let manualPoint = ManualEdits.manualParkPoint(latitude: 41.0, longitude: -40.0, at: StoreFixtures.date(200))
    let manualStored = stored(1, .high, trip: 7, source: .manual)
    XCTAssertEqual(decide(StoreFixtures.park(300, .high), .auto, 7, .confirmed, manualStored, manualStored), .reject(.keptManual))
    XCTAssertEqual(decide(StoreFixtures.park(300, .low), .auto, 7, .confirmed, manualStored, manualStored), .reject(.keptManual))
    // Manual replaces any park of the trip, also a high automatic one, and another manual one.
    XCTAssertEqual(decide(manualPoint, .manual, 7, .confirmed, stored(1, .high, trip: 7, source: .auto), nil), .replace(existingID: 1))
    XCTAssertEqual(decide(manualPoint, .manual, 7, .confirmed, manualStored, manualStored), .replace(existingID: 1))
    // Another trip's park is inserted (newer write → current).
    XCTAssertEqual(decide(StoreFixtures.park(300, .low), .auto, 8, .confirmed, nil, manualStored), .insert)
    // Rule 1 still first.
    XCTAssertEqual(decide(manualPoint, .manual, 7, .uncertain, nil, nil), .reject(.rejectedUncertainTrip))
    // `decide` is the automatic case.
    XCTAssertEqual(
      ParkingPolicy.decide(StoreFixtures.park(300, .high), tripID: 7, tripStatus: .confirmed, sameTrip: manualStored, latestHigh: nil),
      .reject(.keptManual))
  }

  func testManualParkPoint() {
    let p = ManualEdits.manualParkPoint(latitude: 41.01, longitude: -40.02, at: StoreFixtures.date(5))
    XCTAssertEqual(p.confidence, .high)
    XCTAssertEqual(p.parkedAt, StoreFixtures.date(5))
    XCTAssertEqual(p.location.timestamp, StoreFixtures.date(5))
    XCTAssertEqual(p.location.accuracy, 0)
  }

  func testValidateCoordinate() {
    XCTAssertNoThrow(try ManualEdits.validateCoordinate(latitude: 90, longitude: -180))
    XCTAssertNoThrow(try ManualEdits.validateCoordinate(latitude: 41.0, longitude: -40.0))
    for (lat, lon) in [(Double.nan, 0.0), (0, .nan), (.infinity, 0), (0, -.infinity), (90.0001, 0), (0, 180.0001)] {
      XCTAssertThrowsError(try ManualEdits.validateCoordinate(latitude: lat, longitude: lon))
    }
  }

  func testManualParkingTripChoice() {
    let closed = StoredTrip(id: 4, startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(0),
                            endedAt: StoreFixtures.date(600), status: .confirmed)
    var uncertain = closed
    uncertain.status = .uncertain
    var open = closed
    open.status = nil
    open.endedAt = nil
    XCTAssertEqual(try ManualEdits.manualParkingTrip(newest: closed, now: StoreFixtures.date(600)).get(), 4)
    XCTAssertEqual(try ManualEdits.manualParkingTrip(newest: uncertain, now: StoreFixtures.date(600)).get(), nil)
    XCTAssertEqual(try ManualEdits.manualParkingTrip(newest: nil, now: StoreFixtures.date(600)).get(), nil)
    XCTAssertEqual(ManualEdits.manualParkingTrip(newest: open, now: StoreFixtures.date(600)), .failure(.tripOpen))
  }

  func testSplitPlanDistributesTheStoredTotal() throws {
    let route = ManualEditFixtures.route(5, from: 10) // 400 m polyline
    // Accumulated total larger than the polyline (route was thinned on a curvy road).
    let trip = StoredTrip(id: 1, startedAt: StoreFixtures.date(0), detectedAt: StoreFixtures.date(5),
                          endedAt: StoreFixtures.date(600), status: .confirmed, distanceMeters: 800)
    let plan = try ManualEdits.splitPlan(trip: trip, route: route, index: 1)
    XCTAssertEqual(try XCTUnwrap(plan.firstDistance), 200, accuracy: 0.01) // 1/4 of 800
    XCTAssertEqual(try XCTUnwrap(plan.secondDistance), 600, accuracy: 0.01)
    XCTAssertEqual(plan.splitAt, route[1].timestamp)
    XCTAssertEqual(plan.firstDetectedAt, StoreFixtures.date(5))
  }

  func testSplitPlanClampsTheSplitTimeIntoTheTrip() throws {
    // Clock jumped: the point's fix time lies after the trip end.
    var route = ManualEditFixtures.route(3, from: 0)
    route[1].timestamp = StoreFixtures.date(9_999)
    let trip = StoredTrip(id: 1, startedAt: StoreFixtures.date(100), detectedAt: StoreFixtures.date(100),
                          endedAt: StoreFixtures.date(600), status: .confirmed)
    let plan = try ManualEdits.splitPlan(trip: trip, route: route, index: 1)
    XCTAssertEqual(plan.splitAt, StoreFixtures.date(600))
    route[1].timestamp = StoreFixtures.date(0) // before the start
    XCTAssertEqual(try ManualEdits.splitPlan(trip: trip, route: route, index: 1).splitAt, StoreFixtures.date(100))
    XCTAssertEqual(try ManualEdits.splitPlan(trip: trip, route: route, index: 1).firstDetectedAt, StoreFixtures.date(100))
  }

  func testMergedStatusAndDistance() {
    XCTAssertEqual(ManualEdits.mergedStatus(.confirmed, .confirmed), .confirmed)
    XCTAssertEqual(ManualEdits.mergedStatus(.confirmed, .uncertain), .uncertain)
    XCTAssertEqual(ManualEdits.mergedStatus(.uncertain, .confirmed), .uncertain)
    XCTAssertEqual(ManualEdits.mergedStatus(.recovered, .uncertain), .uncertain)
    XCTAssertEqual(ManualEdits.mergedStatus(.recovered, .confirmed), .recovered)
    let a = RouteFixtures.point(north: 0, at: 0)
    let b = RouteFixtures.point(north: 300, at: 100)
    XCTAssertNil(ManualEdits.mergedDistance(first: nil, second: nil, firstLast: nil, secondFirst: nil))
    XCTAssertEqual(ManualEdits.mergedDistance(first: 100, second: nil, firstLast: nil, secondFirst: b), 100)
    XCTAssertEqual(try XCTUnwrap(ManualEdits.mergedDistance(first: 100, second: 50, firstLast: a, secondFirst: b)), 450, accuracy: 0.01)
  }

  func testMergedRouteDropsOnlyAnExactDuplicateHead() {
    let r = ManualEditFixtures.route(4, from: 0)
    XCTAssertEqual(ManualEdits.mergedRoute(Array(r[0...1]), Array(r[1...])), r)
    XCTAssertEqual(ManualEdits.mergedRoute(Array(r[0...1]), Array(r[2...])), r)
    XCTAssertEqual(ManualEdits.mergedRoute([], r), r)
  }

  func testListKeyAfter() {
    XCTAssertEqual(ManualEdits.listKeyAfter(3, next: 4), 3.5)
    XCTAssertEqual(ManualEdits.listKeyAfter(3, next: 3.5), 3.25)
    XCTAssertEqual(ManualEdits.listKeyAfter(7, next: nil), 7.5)
    XCTAssertEqual(ManualEdits.listKeyAfter(7, next: 7), 7.5, "no key above: half a step")
  }
}
