import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

/// `MissedTripLedger` on disk (`Application Support/CarCrumb/missed-trips.json`): in the
/// protected directory that is excluded from backup, not in UserDefaults (which is backed up),
/// because it holds the times of deleted trips. Called only on the engine queue.
public final class MissedTripLedgerFile {
  public static let fileName = "missed-trips.json"

  public enum Content: Equatable, Sendable {
    /// No file yet (first run), or a damaged one: start from now.
    case missing
    /// Cannot be read right now (before the first unlock): change nothing, try again later.
    case unreadable
    case ledger(MissedTripLedger)
  }

  private let directoryProvider: () throws -> URL

  public convenience init() {
    self.init(directoryProvider: { try ProtectedFiles.directory("CarCrumb") })
  }

  /// Tests pass a temporary directory.
  public init(directoryProvider: @escaping () throws -> URL) {
    self.directoryProvider = directoryProvider
  }

  public func load() -> Content {
    let data: Data
    do {
      data = try Data(contentsOf: fileURL())
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return .missing
    } catch {
      return .unreadable
    }
    guard let ledger = try? JSONDecoder().decode(MissedTripLedger.self, from: data) else { return .missing }
    return .ledger(ledger)
  }

  public func save(_ ledger: MissedTripLedger) throws {
    try ProtectedFiles.writeAtomically(JSONEncoder().encode(ledger), to: fileURL())
  }

  /// No-op when there is no file.
  public func delete() throws {
    let url = try fileURL()
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try FileManager.default.removeItem(at: url)
  }

  private func fileURL() throws -> URL {
    try directoryProvider().appendingPathComponent(Self.fileName)
  }
}
