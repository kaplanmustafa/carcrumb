import XCTest
@testable import CarCrumbDetection

// "Saha sensör kaydı" switch and retention (docs/DECISIONS.md, 21 Dec 2026), security review
// S2: the pure rules behind Engine/TraceRecorder.swift with an in-memory store and directory.
// Runs only on macOS CI (`swift test`).
final class TraceRecordingSwitchTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let day: TimeInterval = 24 * 3600

  /// In-memory UserDefaults value and trace directory.
  final class Fake {
    var value: Double?
    var files: [String: Date?] = [:]
    var directoryExists = false
    var removeAllCalls = 0
    var failRemoveAll = false

    struct Failure: Error {}

    func makeSwitch() -> TraceRecordingSwitch {
      TraceRecordingSwitch(
        store: TraceRecordingSwitch.Store(read: { self.value }, write: { self.value = $0 }),
        files: TraceRecordingSwitch.Files(
          list: { self.files.map { (name: $0.key, modified: $0.value) }.sorted { $0.name < $1.name } },
          remove: { self.files[$0] = nil },
          removeAll: {
            self.removeAllCalls += 1
            if self.failRemoveAll { throw Failure() }
            self.files.removeAll()
            self.directoryExists = false
          }))
    }
  }

  func testNoKeyIsNotRecording() {
    let fake = Fake()
    let recording = fake.makeSwitch()
    XCTAssertFalse(recording.isRecording(now: now))
    XCTAssertFalse(recording.status(now: now).enabled)
    XCTAssertNil(recording.status(now: now).until)
    XCTAssertNil(fake.value, "nothing written")
  }

  func testEnableRecordsForSevenDays() throws {
    let fake = Fake()
    let recording = fake.makeSwitch()
    let until = try recording.setEnabled(true, now: now)
    XCTAssertEqual(until, now.addingTimeInterval(7 * day))
    XCTAssertEqual(fake.value, now.addingTimeInterval(7 * day).timeIntervalSince1970)
    XCTAssertTrue(recording.isRecording(now: now.addingTimeInterval(7 * day - 1)))
    XCTAssertEqual(recording.status(now: now).until, until)
    // Again: the 7 days restart.
    try recording.setEnabled(true, now: now.addingTimeInterval(3 * day))
    XCTAssertEqual(recording.enabledUntil, now.addingTimeInterval(10 * day))
    XCTAssertEqual(fake.removeAllCalls, 0, "switching on deletes nothing")
  }

  func testExpiredIsOffAndKeyRemovedFilesKept() throws {
    let fake = Fake()
    fake.files = ["trace-2027-01-15.jsonl": now]
    let recording = fake.makeSwitch()
    try recording.setEnabled(true, now: now)
    let later = now.addingTimeInterval(7 * day)
    XCTAssertFalse(recording.status(now: later).enabled, "status reads an expired window as off")
    XCTAssertNotNil(fake.value, "status never writes")
    XCTAssertFalse(recording.isRecording(now: later))
    XCTAssertNil(fake.value, "expired key removed")
    XCTAssertEqual(Array(fake.files.keys), ["trace-2027-01-15.jsonl"], "files kept for sharing")
  }

  func testInvalidValueIsOffAndRemoved() {
    let fake = Fake()
    fake.value = .nan
    let recording = fake.makeSwitch()
    XCTAssertNil(recording.enabledUntil)
    XCTAssertFalse(recording.isRecording(now: now))
    XCTAssertNil(fake.value)
  }

  func testDisableRemovesKeyAndDeletesDirectory() throws {
    let fake = Fake()
    fake.files = ["trace-a.jsonl": now, "trace-b.jsonl": now]
    fake.directoryExists = true
    let recording = fake.makeSwitch()
    try recording.setEnabled(true, now: now)
    XCTAssertNil(try recording.setEnabled(false, now: now))
    XCTAssertNil(fake.value)
    XCTAssertEqual(fake.removeAllCalls, 1)
    XCTAssertTrue(fake.files.isEmpty)
    XCTAssertFalse(fake.directoryExists)
  }

  func testDisableFailureStillSwitchesOff() throws {
    let fake = Fake()
    fake.failRemoveAll = true
    let recording = fake.makeSwitch()
    try recording.setEnabled(true, now: now)
    XCTAssertThrowsError(try recording.setEnabled(false, now: now))
    XCTAssertNil(fake.value, "the switch is off even though the deletion failed")
    XCTAssertFalse(recording.isRecording(now: now))
  }

  func testPruneDeletesFilesOlderThan14Days() {
    let fake = Fake()
    fake.files = [
      "old.jsonl": now.addingTimeInterval(-14 * day - 1),
      "edge.jsonl": now.addingTimeInterval(-14 * day), // exactly 14 days: kept
      "new.jsonl": now.addingTimeInterval(-day),
      "unknown.jsonl": nil, // no modification date: kept
    ]
    let removed = fake.makeSwitch().prune(now: now)
    XCTAssertEqual(removed, ["old.jsonl"])
    XCTAssertEqual(fake.files.keys.sorted(), ["edge.jsonl", "new.jsonl", "unknown.jsonl"])
  }

  func testPruneRunsWhetherRecordingOrNot() throws {
    let fake = Fake()
    let recording = fake.makeSwitch()
    try recording.setEnabled(true, now: now)
    fake.files = ["old.jsonl": now.addingTimeInterval(-20 * day)]
    XCTAssertEqual(recording.prune(now: now), ["old.jsonl"])
    XCTAssertTrue(recording.isRecording(now: now), "pruning never touches the switch")
  }
}
