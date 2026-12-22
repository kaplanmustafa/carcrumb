import Foundation
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// "Başlangıç noktası" route seeding and "Park bildirimi" policy / setting (docs/DECISIONS.md,
// 22 Dec 2026). Synthetic coordinates only (41.0±0.1 / -40.0±0.1). Runs on macOS CI.

enum RouteStartScenarios {
  /// The departure park, 900 m south of the first fix (41.0 / -40.0).
  static let park = LocationSample(latitude: 41.0 - 900 / RouteFixtures.metresPerDegreeLat, longitude: -40.0,
                                   accuracy: 5, speed: 0, timestamp: StoreFixtures.date(-1))

  /// The trip distance includes the park → first fix leg.
  static func distanceIncludesLeg(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(-1))
    var s = RouteSampler()
    s.begin(tripID: trip)
    XCTAssertTrue(s.seedStart(park), file: file, line: line)
    for i in 0..<4 { s.offer(RouteFixtures.sample(north: Double(i) * 100, at: Double(i) * 10), driving: true) }
    try store.appendRoutePoints(s.takePending(), tripID: trip, maxPoints: 5000)
    try store.endTrip(tripID: trip, status: .confirmed, endedAt: StoreFixtures.date(600))
    let distance = try XCTUnwrap(try store.trips(limit: 1).first?.distanceMeters, file: file, line: line)
    XCTAssertEqual(distance, 900 + 300, accuracy: 0.5, "900 m leg from the park + 300 m driven", file: file, line: line)
    XCTAssertEqual(try store.tripRoute(tripID: trip).first, RoutePoint(park), "start pin = the park", file: file, line: line)
  }
}

final class RouteStartSeedTests: XCTestCase {
  let park = RouteStartScenarios.park

  private func sampler() -> RouteSampler {
    var s = RouteSampler()
    s.begin(tripID: 1)
    return s
  }

  func testSeedIsTheFirstPointDespiteStandstillSpeed() {
    var s = sampler()
    XCTAssertTrue(s.seedStart(park), "a park (speed 0) bypasses the vehicle-speed rule")
    XCTAssertTrue(s.offer(RouteFixtures.sample(north: 0, at: 0), driving: true), "confirming fix follows")
    XCTAssertEqual(s.pending, [RoutePoint(park), RouteFixtures.point(north: 0, at: 0)])
  }

  func testSeedOnlyAsFirstPointOfABegunTrip() {
    var none = RouteSampler()
    XCTAssertFalse(none.seedStart(park), "no trip row")
    var s = sampler()
    XCTAssertTrue(s.offer(RouteFixtures.sample(north: 0, at: 0), driving: true))
    XCTAssertFalse(s.seedStart(park), "never in the middle of a route")
    XCTAssertEqual(s.pending.count, 1)
  }

  func testSeedClampsMissingAccuracyAndRejectsInvalidCoordinates() {
    var s = sampler()
    var manual = park
    manual.accuracy = -1
    XCTAssertTrue(s.seedStart(manual))
    XCTAssertEqual(s.pending.first?.accuracy, 0, "stored accuracy must be >= 0 (schema CHECK)")
    var bad = sampler()
    var invalid = park
    invalid.latitude = .nan
    XCTAssertFalse(bad.seedStart(invalid))
  }

  func testDistanceIncludesTheLegFromThePark() throws {
    try RouteStartScenarios.distanceIncludesLeg(InMemoryDetectionStore())
  }
}

final class GRDBRouteStartSeedTests: TemporaryDirectoryTestCase {
  func testDistanceIncludesTheLegFromThePark() throws {
    try RouteStartScenarios.distanceIncludesLeg(makeStore())
  }
}

final class ParkNotificationPolicyTests: XCTestCase {
  let high = StoreFixtures.park(0, .high)
  let low = StoreFixtures.park(0, .low)

  func testTitleByConfidenceAndNoLocationInText() throws {
    let h = try XCTUnwrap(ParkNotificationPolicy.content(for: high, outcome: .inserted, splitting: false, enabled: true))
    XCTAssertEqual(h.title, "Park yerin kaydedildi")
    let l = try XCTUnwrap(ParkNotificationPolicy.content(for: low, outcome: .replaced, splitting: false, enabled: true))
    XCTAssertEqual(l.title, "Olası park kaydedildi")
    for content in [h, l] {
      XCTAssertEqual(content.body, "Aracına dönerken yerini CarCrumb'da görebilirsin.")
      let text = content.title + content.body
      XCTAssertFalse(text.contains("41"), "no coordinates on the lock screen")
      XCTAssertFalse(text.contains("39"))
    }
  }

  func testOnlyForAStoredParkOutsideASplitWhenEnabled() {
    XCTAssertNil(ParkNotificationPolicy.content(for: high, outcome: .inserted, splitting: false, enabled: false), "setting off")
    XCTAssertNil(ParkNotificationPolicy.content(for: high, outcome: .inserted, splitting: true, enabled: true),
                 "short-stop split: the next trip already began")
    for kept in [ParkingWriteOutcome.keptHigherConfidence, .keptManual, .rejectedUncertainTrip, .notKept] {
      XCTAssertNil(ParkNotificationPolicy.content(for: low, outcome: kept, splitting: false, enabled: true), kept.rawValue)
    }
    XCTAssertNil(ParkNotificationPolicy.content(for: high, outcome: nil, splitting: false, enabled: true), "not written")
  }

  func testAuthorization() {
    XCTAssertTrue(ParkNotificationPolicy.canPost(authorization: "authorized"))
    XCTAssertTrue(ParkNotificationPolicy.canPost(authorization: "provisional"))
    XCTAssertFalse(ParkNotificationPolicy.canPost(authorization: "notDetermined"), "never asked from the background")
    XCTAssertFalse(ParkNotificationPolicy.canPost(authorization: "denied"))
  }

  func testSettingDefaultsToOnAndPersists() throws {
    let suite = "carcrumb.tests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = ParkNotificationSettings(defaults: defaults)
    XCTAssertTrue(settings.enabled, "default on")
    settings.enabled = false
    XCTAssertFalse(ParkNotificationSettings(defaults: defaults).enabled)
    settings.enabled = true
    XCTAssertTrue(ParkNotificationSettings(defaults: defaults).enabled)
  }
}

/// Wake-only geofence at an unlinked / low park (docs/DECISIONS.md "Bağlantısız park",
/// 22 Aralık 2026, kullanıcı kararı): the newest park owns the single geofence; what is shown
/// and the confidence rules do not change; "Geçmişi sil" removes it.
enum WakeGeofenceScenarios {
  static func run(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: car, status: .confirmed, endedAt: StoreFixtures.date(600))
    try store.saveParking(StoreFixtures.park(600, .high, lat: 41.02), tripID: car)
    let bus = try store.beginTrip(startedAt: StoreFixtures.date(1000))
    try store.endTrip(tripID: bus, status: .uncertain, endedAt: StoreFixtures.date(1600))
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(1600, .low, lat: 41.03), tripID: bus), .inserted, file: file, line: line)

    // Wake source: the newest (unlinked, low) park.
    XCTAssertEqual(try store.geofenceParking()?.tripID, bus, file: file, line: line)
    // Display unchanged: newest park current, shown as unlinked; the high car park stays as
    // the alternative.
    let current = try XCTUnwrap(try store.lastParking(), file: file, line: line)
    XCTAssertEqual(current.tripID, bus, file: file, line: line)
    XCTAssertTrue(current.unlinked, file: file, line: line)
    XCTAssertEqual(current.confidence, .low, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [bus, car], file: file, line: line)
    XCTAssertEqual(try store.recentParkings().last?.confidence, .high, file: file, line: line)

    // "Düşük güvenli park yüksek güvenlinin üzerine yazılmaz": same trip, low after high.
    let next = try store.beginTrip(startedAt: StoreFixtures.date(2000))
    try store.endTrip(tripID: next, status: .confirmed, endedAt: StoreFixtures.date(2600))
    try store.saveParking(StoreFixtures.park(2600, .high, lat: 41.04), tripID: next)
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(2610, .low, lat: 41.05), tripID: next),
                   .keptHigherConfidence, file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.latitude, 41.04, "the kept high park owns it", file: file, line: line)

    // "Geçmişi sil": no park, no geofence park (the engine also removes the CLMonitor condition).
    try store.deleteAllHistory()
    XCTAssertNil(try store.geofenceParking(), file: file, line: line)
    XCTAssertNil(try store.lastParking(), file: file, line: line)
  }
}

final class WakeGeofenceTests: XCTestCase {
  func testInMemory() throws { try WakeGeofenceScenarios.run(InMemoryDetectionStore()) }
}

final class GRDBWakeGeofenceTests: TemporaryDirectoryTestCase {
  func testGRDB() throws { try WakeGeofenceScenarios.run(makeStore()) }
}
