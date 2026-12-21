import Foundation
import os

/// Sensor recording ("Saha sensör kaydı", docs/DECISIONS.md, 21 Dec 2026): every reducer
/// input (event + the `now` used) as JSON Lines in
/// `Application Support/traces/trace-YYYY-MM-DD.jsonl` (one file per local day, appended
/// across launches so a relaunch mid-drive stays in the same file).
///
/// Any build (debug and release), but only while switched on from the diagnostics screen
/// ("Sensör kaydı"): off by default; switching it on records for `TraceRecordingSettings.duration`
/// (7 days) and then it switches itself off. The switch lives in UserDefaults
/// (`TraceRecordingSettings`), so it also works in a background relaunch without JS.
/// Switching it off deletes the whole `traces/` directory; so does "Geçmişi sil"
/// (`deleteAll`). `TraceRecorder.status` is exposed to JS (`getTraceRecording`,
/// `diagnostics.engine.traceRecording`).
///
/// Retention (`prepare`, called when the engine starts): files older than `retention`
/// (14 days) are deleted, whether recording is on or not (an expired recording's files are
/// kept for sharing until then).
///
/// Privacy: traces contain raw coordinates and (route records) Bluetooth device ids and
/// names. They are never logged, never sent over the network, excluded from backup, protected
/// with `completeUntilFirstUserAuthentication`. Getting them off the phone is a manual user
/// action (share sheet); anything shared further goes through scripts/anonymize-trace.js.
///
/// Threading: `record*`, `prepare`, `setEnabled` and `deleteAll` are called only on the engine
/// queue. `status`, `listTraces` and `path` only read UserDefaults / the file system and may be
/// called from any thread.
final class TraceRecorder {
  static let directoryName = "traces"
  static let retention: TimeInterval = 14 * 24 * 3600

  private let settings = TraceRecordingSettings()
  /// Engine-queue copy of the switch (UserDefaults is the source of truth across launches).
  private var enabledUntil: Date?
  private let encoder = TraceFormat.makeEncoder()
  private var handle: FileHandle?
  private var currentDay: String?
  private let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()

  private static let log = os.Logger(subsystem: "app.carcrumb", category: "trace")

  /// Switch state for the bridge / diagnostics (any thread). An expired switch reads as off.
  static func status(now: Date) -> (enabled: Bool, until: Date?) {
    let until = TraceRecordingSettings().enabledUntil
    guard let until, until > now else { return (false, nil) }
    return (true, until)
  }

  /// Loads the switch and runs retention; see the type comment. Never creates the directory.
  func prepare(now: Date) {
    enabledUntil = settings.enabledUntil
    _ = isRecording(now: now) // switches an expired recording off
    guard let dir = Self.existingDirectory() else { return }
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
    for name in names {
      let url = dir.appendingPathComponent(name)
      let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
      if let modified, now.timeIntervalSince(modified) > Self.retention {
        try? fm.removeItem(at: url)
      }
    }
  }

  /// On: records until now + 7 days (switching on again restarts the 7 days). Off: stops and
  /// deletes every trace; throws if the directory could not be removed (the switch is off
  /// anyway).
  func setEnabled(_ enabled: Bool, now: Date) throws {
    if enabled {
      let until = now.addingTimeInterval(TraceRecordingSettings.duration)
      settings.enabledUntil = until
      enabledUntil = until
      Self.log.info("trace recording on (7 days)")
    } else {
      settings.enabledUntil = nil
      enabledUntil = nil
      Self.log.info("trace recording off")
      try deleteAll()
    }
  }

  /// true while switched on and not expired. Expiry switches it off (files are kept).
  private func isRecording(now: Date) -> Bool {
    guard let until = enabledUntil else { return false }
    if until > now { return true }
    enabledUntil = nil
    settings.enabledUntil = nil
    close()
    Self.log.info("trace recording expired")
    return false
  }

  func record(_ event: DetectionEvent, at now: Date) {
    guard isRecording(now: now) else { return }
    write(TraceRecord(time: now, event: event), at: now)
  }

  /// State restored at launch (or the current state when recording is switched on), so a
  /// field trace replays across a process relaunch.
  func recordRestore(_ persisted: PersistedDetectionState, at now: Date) {
    guard isRecording(now: now) else { return }
    write(TraceRecord(time: now, restore: persisted), at: now)
  }

  /// Audio route at a route change / GPS start (`route` record). Contains Bluetooth device
  /// ids and names, like the coordinates; removed by scripts/anonymize-trace.js.
  func recordRoute(_ route: AudioRouteTrace, at now: Date) {
    guard isRecording(now: now) else { return }
    write(TraceRecord(time: now, route: route), at: now)
  }

  /// Application Support/traces if it exists (no creation).
  private static func existingDirectory() -> URL? {
    guard let base = try? FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
    else { return nil }
    let dir = base.appendingPathComponent(directoryName, isDirectory: true)
    return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
  }

  func close() {
    try? handle?.close()
    handle = nil
    currentDay = nil
  }

  /// History deletion (docs/DECISIONS.md checklist) and switching recording off: closes the
  /// open file and removes the whole `traces/` directory. If recording is still on, the next
  /// recorded event recreates it.
  func deleteAll() throws {
    close()
    guard let dir = Self.existingDirectory() else { return }
    try FileManager.default.removeItem(at: dir)
  }

  private func write(_ record: TraceRecord, at now: Date) {
    do {
      let line = try TraceFormat.encodeLine(record, encoder: encoder)
      try fileHandle(for: now)?.write(contentsOf: line)
    } catch {
      // Drop the line; never let recording affect detection. Close so the next call reopens.
      try? handle?.close()
      handle = nil
      currentDay = nil
    }
  }

  private func fileHandle(for now: Date) throws -> FileHandle? {
    let day = dayFormatter.string(from: now)
    if day == currentDay, let handle { return handle }
    try? handle?.close()
    handle = nil

    let dir = try ProtectedFiles.directory(Self.directoryName)
    var url = dir.appendingPathComponent("trace-\(day).jsonl")
    if !FileManager.default.fileExists(atPath: url.path) {
      FileManager.default.createFile(
        atPath: url.path, contents: nil,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
      try ProtectedFiles.excludeFromBackup(&url)
    }
    let h = try FileHandle(forWritingTo: url)
    try h.seekToEnd()
    handle = h
    currentDay = day
    return h
  }

  // MARK: Bridge helpers

  /// File names (newest first); [] when there are none. Any build: traces recorded while the
  /// switch was on stay listable (and shareable) until deleted.
  static func listTraces() -> [String] {
    guard let dir = existingDirectory(),
          let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
    else { return [] }
    return names.filter { $0.hasSuffix(".jsonl") }.sorted(by: >)
  }

  /// Absolute path of a trace file, or nil. Rejects anything that is not a plain file name
  /// from `listTraces()` (no path traversal).
  static func path(of name: String) -> String? {
    guard listTraces().contains(name), let dir = existingDirectory() else { return nil }
    return dir.appendingPathComponent(name).path
  }
}

/// The recording switch in UserDefaults: the end of the recording window, or nothing (off).
struct TraceRecordingSettings {
  static let enabledUntilKey = "carcrumb.traceRecording.enabledUntil"
  static let duration: TimeInterval = 7 * 24 * 3600

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var enabledUntil: Date? {
    get {
      guard let seconds = defaults.object(forKey: Self.enabledUntilKey) as? Double, seconds.isFinite else { return nil }
      return Date(timeIntervalSince1970: seconds)
    }
    nonmutating set {
      if let newValue {
        defaults.set(newValue.timeIntervalSince1970, forKey: Self.enabledUntilKey)
      } else {
        defaults.removeObject(forKey: Self.enabledUntilKey)
      }
    }
  }
}
