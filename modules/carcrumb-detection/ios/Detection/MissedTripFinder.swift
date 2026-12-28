import Foundation

// "Kurtarma" (docs/DECISIONS.md, 28 Dec 2026): trips the app slept through, found later in the
// Core Motion history. Pure (no CoreMotion, no clock); the engine runs the query and the store
// writes the result (`DetectionStore.saveRecoveredTrips`). Dates and activities only, never
// coordinates.

/// One Core Motion history entry; it lasts until the next entry starts. Unlike `ActivitySpan`
/// it keeps the confidence, and low-confidence entries of every kind are kept, so a low
/// "walking" entry still ends the automotive entry before it.
public struct MotionHistoryEntry: Equatable, Sendable {
  public var start: Date
  public var activity: MotionActivity
  public var lowConfidence: Bool

  public init(start: Date, activity: MotionActivity, lowConfidence: Bool = false) {
    self.start = start
    self.activity = activity
    self.lowConfidence = lowConfidence
  }
}

public struct TripInterval: Equatable, Sendable {
  public var start: Date
  public var end: Date

  public init(start: Date, end: Date) {
    self.start = start
    self.end = end
  }
}

public enum MissedTripFinder {
  /// A piece needs this much automotive time in total ...
  public static let minAutomotive: TimeInterval = 5 * 60
  /// ... of which this much with medium / high confidence.
  public static let minConfident: TimeInterval = 3 * 60
  /// A longer interruption splits pieces (red lights and short stops do not).
  public static let maxInterruption: TimeInterval = 5 * 60
  /// Margin on both sides when comparing with recorded trips.
  public static let overlapMargin: TimeInterval = 10 * 60
  /// A piece that ended this recently may still go on, or live detection may still write it.
  public static let settleTime: TimeInterval = 30 * 60
  /// A single automotive entry longer than this is not believed and counts as an interruption.
  /// An entry has no end of its own: when the phone is off (or logged nothing) after the last
  /// automotive entry, it seems to last until the next one, hours later. Real drives produce a
  /// new entry at every stop or confidence change. The error is on the safe side: a missed
  /// motorway trip with one unbroken entry over an hour is not recovered, instead of a ten
  /// minute drive shown as an overnight one.
  public static let maxEntryDuration: TimeInterval = 60 * 60
  /// At most one history query per interval (engine start and every time the app opens).
  public static let scanInterval: TimeInterval = 10 * 60

  public struct Scan: Equatable, Sendable {
    /// Settled candidates, oldest first. Not yet compared with the recorded trips.
    public var candidates: [TripInterval]
    /// Where the next scan starts once the candidates are written: at most `now` -
    /// `settleTime`, and never past the start of a piece that still has to be looked at.
    public var nextMark: Date
  }

  /// - Parameters:
  ///   - history: entries of the query, any order; an entry may begin before `from`.
  ///   - from: the mark; nothing before it is used.
  ///   - now: end of the query.
  public static func scan(history: [MotionHistoryEntry], from: Date, now: Date) -> Scan {
    struct Piece { var start: Date; var end: Date; var automotive: TimeInterval; var confident: TimeInterval }
    let entries = history.filter { $0.start < now }.sorted { $0.start < $1.start }
    var pieces: [Piece] = []
    for (i, entry) in entries.enumerated() where entry.activity == .automotive {
      let end = i + 1 < entries.count ? entries[i + 1].start : now
      guard end.timeIntervalSince(entry.start) <= maxEntryDuration else { continue }
      let start = max(entry.start, from)
      let duration = end.timeIntervalSince(start)
      guard duration > 0 else { continue }
      let confident = entry.lowConfidence ? 0 : duration
      if let last = pieces.last, start.timeIntervalSince(last.end) <= maxInterruption {
        pieces[pieces.count - 1].end = end
        pieces[pieces.count - 1].automotive += duration
        pieces[pieces.count - 1].confident += confident
      } else {
        pieces.append(Piece(start: start, end: end, automotive: duration, confident: confident))
      }
    }

    let settledBefore = now.addingTimeInterval(-settleTime)
    var settled = pieces.count
    while settled > 0 {
      let piece = pieces[settled - 1]
      // A settled piece within the overlap margin of an unsettled one waits for it: written
      // alone, it would later block its neighbour as an "overlapping recorded trip".
      let touchesUnsettled = settled < pieces.count
        && pieces[settled].start.timeIntervalSince(piece.end) < overlapMargin
      guard piece.end > settledBefore || touchesUnsettled else { break }
      settled -= 1
    }
    let unsettledStart = settled < pieces.count ? pieces[settled].start : settledBefore
    return Scan(
      candidates: pieces[..<settled]
        .filter { $0.automotive >= minAutomotive && $0.confident >= minConfident }
        .map { TripInterval(start: $0.start, end: $0.end) },
      nextMark: max(from, min(settledBefore, unsettledStart)))
  }

  /// Candidates that do not overlap a recorded trip, `overlapMargin` included. The store calls
  /// it inside its write transaction, so the answer cannot be stale.
  public static func excluding(_ candidates: [TripInterval], known: [TripInterval]) -> [TripInterval] {
    candidates.filter { candidate in
      !known.contains {
        candidate.start < $0.end.addingTimeInterval(overlapMargin)
          && $0.start.addingTimeInterval(-overlapMargin) < candidate.end
      }
    }
  }

  /// Due when it never ran, the interval has passed, or the clock was set back.
  public static func isScanDue(lastRun: Date?, now: Date) -> Bool {
    guard let lastRun else { return true }
    let elapsed = now.timeIntervalSince(lastRun)
    return elapsed < 0 || elapsed >= scanInterval
  }
}

/// The mark: motion before it is never read again. It keeps motion from before the first run
/// out, and deleted trips from coming back.
public enum MissedTripMark {
  /// Core Motion keeps about 7 days.
  public static let maxLookback: TimeInterval = 7 * 24 * 3600
  /// A deleted trip's motion can go on a little after its recorded end.
  public static let deletionMargin: TimeInterval = 10 * 60

  public enum Plan: Equatable, Sendable {
    /// First run, or a mark far in the future (clock set back since): store `now`, no scan.
    case reset
    /// The mark was just moved up to `deletionMargin` ahead by a deletion: nothing to scan yet.
    case wait
    case scan(from: Date)
  }

  public static func plan(mark: Date?, now: Date) -> Plan {
    guard let mark, mark <= now.addingTimeInterval(deletionMargin) else { return .reset }
    guard mark < now else { return .wait }
    return .scan(from: max(mark, now.addingTimeInterval(-maxLookback)))
  }

  /// Mark after deleting a trip that ended at `endedAt`: past its end, never moved back, and
  /// never more than `deletionMargin` ahead of `now` because of this trip (a wrong clock).
  public static func afterDeletingTrip(mark: Date?, endedAt: Date, now: Date) -> Date {
    let pastTrip = min(endedAt, now).addingTimeInterval(deletionMargin)
    return max(mark ?? now, pastTrip)
  }
}

/// The mark in `UserDefaults`: one date, no coordinates.
public final class MissedTripSettings: @unchecked Sendable {
  public static let markKey = "carcrumb.missedTrips.scannedUntil"

  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public var mark: Date? {
    get { defaults.object(forKey: Self.markKey) as? Date }
    set { defaults.set(newValue, forKey: Self.markKey) }
  }
}
