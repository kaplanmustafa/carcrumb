import XCTest
@testable import CarCrumbDetection

/// "Bekleme çemberi" (docs/DECISIONS.md, 28 Dec 2026). Synthetic coordinates only.
final class RestGeofencePolicyTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  /// `north` metres north of the synthetic origin.
  private func sample(north: Double = 0, accuracy: Double = 20, speed: Double = 0, age: TimeInterval = 10) -> LocationSample {
    LocationSample(
      latitude: 41.0 + north / 111_195, longitude: -40.0, accuracy: accuracy, speed: speed,
      timestamp: now.addingTimeInterval(-age))
  }

  private func radius(
    _ candidate: LocationSample, _ source: RestGeofencePolicy.Source, resting: Bool = true,
    park: LocationSample? = nil, last: Date? = nil
  ) -> Double? {
    RestGeofencePolicy.radius(
      isResting: resting, candidate: candidate, source: source, lastPark: park,
      lastGPSSessionPlacement: last, now: now)
  }

  func testNewInstallWithoutParkGetsACircleFromEverySource() {
    for source in [RestGeofencePolicy.Source.visitArrival, .gpsSessionEnd, .appOpen] {
      XCTAssertEqual(radius(sample(), source), 150, "\(source)")
    }
  }

  func testNeverWhileDrivingOrMaybeDriving() {
    XCTAssertNil(radius(sample(), .appOpen, resting: false))
    XCTAssertNil(radius(sample(), .visitArrival, resting: false))
  }

  func testRadiusFollowsAccuracyBetween150And300() {
    XCTAssertEqual(radius(sample(accuracy: 0), .appOpen), 150)
    XCTAssertEqual(radius(sample(accuracy: 50), .appOpen), 150)
    XCTAssertEqual(radius(sample(accuracy: 80), .appOpen), 180)
    XCTAssertEqual(radius(sample(accuracy: 200), .visitArrival), 300)
  }

  func testAccuracyLimits() {
    XCTAssertNil(radius(sample(accuracy: 100.5), .appOpen))
    XCTAssertNil(radius(sample(accuracy: 100.5), .gpsSessionEnd))
    XCTAssertNotNil(radius(sample(accuracy: 100.5), .visitArrival))
    XCTAssertNil(radius(sample(accuracy: 200.5), .visitArrival))
    for source in [RestGeofencePolicy.Source.visitArrival, .gpsSessionEnd, .appOpen] {
      XCTAssertNil(radius(sample(accuracy: -1), source), "invalid accuracy")
      XCTAssertNil(radius(sample(accuracy: .nan), source))
    }
  }

  func testAgeLimitExceptForVisits() {
    XCTAssertNotNil(radius(sample(age: 120), .appOpen))
    XCTAssertNil(radius(sample(age: 121), .appOpen))
    XCTAssertNil(radius(sample(age: 121), .gpsSessionEnd))
    XCTAssertNil(radius(sample(age: -121), .appOpen), "dated in the future")
    XCTAssertNotNil(radius(sample(age: 3 * 3600), .visitArrival), "arrival date is old by nature")
  }

  func testNearTheParkTheParkGeofenceIsEnough() {
    let park = sample(age: 86_400)
    XCTAssertNil(radius(sample(north: 990), .appOpen, park: park))
    XCTAssertEqual(radius(sample(north: 1_010), .appOpen, park: park), 150, "missed park: the old circle is far away")
    XCTAssertNil(radius(sample(north: 990), .visitArrival, park: park))
    XCTAssertNil(radius(sample(north: 990), .gpsSessionEnd, park: park))
  }

  func testGPSSessionEndNeedsAKnownStandstill() {
    XCTAssertNotNil(radius(sample(speed: 0.69), .gpsSessionEnd))
    XCTAssertNil(radius(sample(speed: 0.7), .gpsSessionEnd))
    XCTAssertNil(radius(sample(speed: 1.3), .gpsSessionEnd), "walking")
    XCTAssertNil(radius(sample(speed: -1), .gpsSessionEnd), "unknown speed")
    XCTAssertNotNil(radius(sample(speed: -1), .appOpen), "speed is only required after a GPS session")
  }

  func testNoChainOfCirclesWhileWalking() {
    let last = now.addingTimeInterval(-14 * 60)
    XCTAssertNil(radius(sample(), .gpsSessionEnd, last: last))
    XCTAssertNotNil(radius(sample(), .gpsSessionEnd, last: now.addingTimeInterval(-15 * 60)))
    XCTAssertNotNil(radius(sample(), .appOpen, last: last), "the interval only limits GPS sessions")
    XCTAssertNotNil(radius(sample(), .visitArrival, last: last))
  }

  func testClockSetBackDoesNotLockOut() {
    XCTAssertNotNil(radius(sample(), .gpsSessionEnd, last: now.addingTimeInterval(86_400)))
  }
}
