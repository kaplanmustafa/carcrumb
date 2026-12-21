import Foundation

/// Decisions of the sensor recording switch ("Saha sensör kaydı", docs/DECISIONS.md,
/// 21 Dec 2026), kept free of UserDefaults / FileManager so they are covered by `swift test`.
/// `Engine/TraceRecorder.swift` wires it to UserDefaults and Application Support/traces.
///
/// - The switch is the end of the recording window (`enabledUntilKey`, seconds since 1970) or
///   nothing (off). No value = not recording.
/// - Switching on records for `duration` (7 days; switching on again restarts the 7 days).
/// - An expired window reads as off; `isRecording` also removes the key (files are kept).
/// - Switching off removes the key and deletes every trace (`removeAll`). The key is removed
///   first, so the switch is off even if the deletion fails (the error is rethrown).
/// - Retention (`prune`): files last modified more than `retention` (14 days) ago are
///   deleted, whether recording is on or not.
public struct TraceRecordingSwitch {
  public static let enabledUntilKey = "carcrumb.traceRecording.enabledUntil"
  public static let duration: TimeInterval = 7 * 24 * 3600
  public static let retention: TimeInterval = 14 * 24 * 3600

  /// The persisted switch (UserDefaults in the app).
  public struct Store {
    public var read: () -> Double?
    public var write: (Double?) -> Void

    public init(read: @escaping () -> Double?, write: @escaping (Double?) -> Void) {
      self.read = read
      self.write = write
    }
  }

  /// The trace directory (Application Support/traces in the app). `list` returns [] when the
  /// directory does not exist; `removeAll` removes the whole directory (no-op if missing).
  public struct Files {
    public var list: () -> [(name: String, modified: Date?)]
    public var remove: (String) throws -> Void
    public var removeAll: () throws -> Void

    public init(
      list: @escaping () -> [(name: String, modified: Date?)],
      remove: @escaping (String) throws -> Void,
      removeAll: @escaping () throws -> Void
    ) {
      self.list = list
      self.remove = remove
      self.removeAll = removeAll
    }
  }

  public let store: Store
  public let files: Files

  public init(store: Store, files: Files) {
    self.store = store
    self.files = files
  }

  /// End of the window as stored (nil = off, or a value that is not a finite number).
  public var enabledUntil: Date? {
    guard let seconds = store.read(), seconds.isFinite else { return nil }
    return Date(timeIntervalSince1970: seconds)
  }

  /// Read-only status (any thread): an expired window reads as off.
  public func status(now: Date) -> (enabled: Bool, until: Date?) {
    guard let until = enabledUntil, until > now else { return (false, nil) }
    return (true, until)
  }

  /// true while switched on and not expired. An expired (or invalid) value is removed.
  @discardableResult
  public func isRecording(now: Date) -> Bool {
    if let until = enabledUntil, until > now { return true }
    if store.read() != nil { store.write(nil) }
    return false
  }

  /// On: returns the new end of the window. Off: removes the key, then deletes every trace
  /// (rethrows a deletion failure; the switch is off anyway) and returns nil.
  @discardableResult
  public func setEnabled(_ enabled: Bool, now: Date) throws -> Date? {
    if enabled {
      let until = now.addingTimeInterval(Self.duration)
      store.write(until.timeIntervalSince1970)
      return until
    }
    store.write(nil)
    try files.removeAll()
    return nil
  }

  /// Deletes files older than `retention`; returns the names deleted. A file whose
  /// modification date is unknown is kept; a failed removal is skipped (retried next time).
  @discardableResult
  public func prune(now: Date) -> [String] {
    var removed: [String] = []
    for file in files.list() {
      guard let modified = file.modified, now.timeIntervalSince(modified) > Self.retention else { continue }
      if (try? files.remove(file.name)) != nil { removed.append(file.name) }
    }
    return removed
  }
}
