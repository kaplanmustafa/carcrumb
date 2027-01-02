import XCTest
@testable import CarCrumbDetection

/// First significant-change fix with the app on screen. Synthetic coordinates only.
final class OpenAppWakeRuleTests: XCTestCase {
  private func fix(north: Double = 0, accuracy: Double = 65, speed: Double = -1) -> LocationSample {
    LocationSample(
      latitude: 41.0 + north / 111_195, longitude: -40.0, accuracy: accuracy, speed: speed,
      timestamp: Date(timeIntervalSince1970: 1_790_000_000))
  }

  private var circle: OpenAppWakeRule.Circle { .init(center: fix(accuracy: 5), radius: 150) }

  func testInsideAWatchedCircleDoesNotWake() {
    XCTAssertFalse(OpenAppWakeRule.wakes(fix(north: 100), circles: [circle]))
    XCTAssertFalse(OpenAppWakeRule.wakes(fix(north: 210), circles: [circle])) // within the accuracy
    let far = OpenAppWakeRule.Circle(center: fix(north: 5_000), radius: 150)
    XCTAssertFalse(OpenAppWakeRule.wakes(fix(), circles: [far, circle])) // either circle is enough
  }

  func testOutsideOrWithoutACircleWakes() {
    XCTAssertTrue(OpenAppWakeRule.wakes(fix(north: 230), circles: [circle]))
    XCTAssertTrue(OpenAppWakeRule.wakes(fix(), circles: []))
  }

  func testOnlyTheFirstMinuteCountsAsTheAnswerToTheStart() {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    for (seconds, expected) in [(0.0, true), (60, true), (61, false), (-1, false)] {
      XCTAssertEqual(OpenAppWakeRule.isStartAnswer(startedAt: start, now: start.addingTimeInterval(seconds)), expected)
    }
  }

  func testDoubtfulOrFastFixWakes() {
    XCTAssertTrue(OpenAppWakeRule.wakes(fix(accuracy: 501), circles: [circle]))
    XCTAssertTrue(OpenAppWakeRule.wakes(fix(accuracy: -1), circles: [circle]))
    XCTAssertTrue(OpenAppWakeRule.wakes(fix(speed: 8), circles: [circle]))
  }
}
