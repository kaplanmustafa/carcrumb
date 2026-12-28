import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

/// "Karar günlüğü" on disk (`Application Support/CarCrumb/decision-log.json`, protected, not
/// backed up) and in memory. While the file cannot be read (before the first unlock) entries
/// collect in memory and are added to the old ones later; the unread file is never overwritten.
/// A failed write is silent and repeated with the next one. Called only on the engine queue.
public final class DecisionLogFile {
  public static let fileName = "decision-log.json"

  private let directoryProvider: () throws -> URL
  private var log = DecisionLog()
  /// The old entries are in `log` (or there are none): the file may be overwritten.
  private var isLoaded = false
  private var needsSave = false

  public convenience init() {
    self.init(directoryProvider: { try ProtectedFiles.directory("CarCrumb") })
  }

  /// Tests pass a temporary directory.
  public init(directoryProvider: @escaping () throws -> URL) {
    self.directoryProvider = directoryProvider
  }

  /// Memory only; follow with `saveIfNeeded`.
  public func append(_ entries: [DecisionLogEntry], now: Date) {
    guard !entries.isEmpty else { return }
    log.append(entries, now: now)
    needsSave = true
  }

  /// Does not touch the disk when there is nothing new.
  public func saveIfNeeded(now: Date) {
    guard needsSave else { return }
    loadIfNeeded(now: now)
    guard isLoaded else { return }
    do {
      try ProtectedFiles.writeAtomically(JSONEncoder().encode(log), to: fileURL())
      needsSave = false
    } catch {}
  }

  /// Applies the 7 day limit also when nothing new is written.
  public func prune(now: Date) {
    loadIfNeeded(now: now)
    if log.prune(now: now) { needsSave = true }
    saveIfNeeded(now: now)
  }

  /// Newest written first.
  public func entries(now: Date) -> [DecisionLogEntry] {
    prune(now: now)
    return log.entries.reversed()
  }

  /// "Geçmişi sil". If the file cannot be removed this throws, but its entries are not read
  /// again by this process: the next write replaces them.
  public func deleteAll() throws {
    log = DecisionLog()
    isLoaded = true
    needsSave = false
    let url = try fileURL()
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try FileManager.default.removeItem(at: url)
  }

  private func loadIfNeeded(now: Date) {
    guard !isLoaded else { return }
    var stored = DecisionLog()
    do {
      let data = try Data(contentsOf: fileURL())
      stored = (try? JSONDecoder().decode(DecisionLog.self, from: data)) ?? stored // damaged: start over
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      // No file yet.
    } catch {
      return // locked: try again later
    }
    stored.append(log.entries, now: now)
    log = stored
    isLoaded = true
  }

  private func fileURL() throws -> URL {
    try directoryProvider().appendingPathComponent(Self.fileName)
  }
}
