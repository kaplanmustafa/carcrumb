import XCTest
@testable import CarCrumbDetection

// Generation bookkeeping of the MAYBE_PARKED sensors (altimeter, pedometer): a reading queued
// by an earlier session is dropped (security / review finding 5, pedometer: 21 Dec 2026).
// Runs only on macOS CI (`swift test`).
final class SensorSessionTests: XCTestCase {
  func testStaleSessionIsIgnored() throws {
    var session = SensorSession()
    XCTAssertFalse(session.accepts(0), "not running")
    let first = try XCTUnwrap(session.start())
    XCTAssertTrue(session.accepts(first))
    XCTAssertNil(session.start(), "idempotent start keeps the session")
    XCTAssertTrue(session.stop())
    XCTAssertFalse(session.accepts(first), "late callback after stop")
    let second = try XCTUnwrap(session.start())
    XCTAssertNotEqual(first, second)
    XCTAssertFalse(session.accepts(first), "queued callback of the previous session")
    XCTAssertTrue(session.accepts(second))
    XCTAssertTrue(session.stop())
    XCTAssertFalse(session.stop(), "idempotent stop")
  }
}
