import Foundation

/// Measures how far the car went down (negative) or up between the last good GPS fix (the car
/// park entrance) and the place where it stopped (docs/DECISIONS.md "Kat tahmini"). Only for the
/// "Karar günlüğü" (`parkElevation`): the detection never reads it.
///
/// value = altitude at the walking start - altitude at the last good fix up to then.
///
/// It keeps the recent history instead of a snapshot per stop, because the walking start is
/// often reported late: whatever comes after it (the user on the stairs, fixes outside) cannot
/// change the value, and a stop that turns out to be none (back to the same trip) leaves nothing
/// behind. The engine resets it when a GPS session starts or ends (CMAltimeter then starts from a
/// new zero). Memory only: after a relaunch it is empty.
///
/// Pure, no coordinates are kept (only the time of a fix). Not thread-safe (engine queue).
public struct ParkElevationTracker: Sendable {
  /// Longer than any MAYBE_PARKED (`maybeParkedTimeout`) plus a late walking report.
  static let window: TimeInterval = 30 * 60
  /// A reading stands for a moment at most this long after it (CMAltimeter sends about 1 / s).
  static let maxReadingGap: TimeInterval = 5
  /// Bound per list if the readings come faster than expected.
  static let maxEntries = 3600

  private struct Entry: Sendable {
    var at: Date
    /// nil: a good fix without a reading at that moment.
    var meters: Double?
  }

  /// Both oldest first, times never going back.
  private var readings: [Entry] = []
  private var goodFixes: [Entry] = []

  public init() {}

  var entryCount: Int { readings.count + goodFixes.count }

  public mutating func reset() {
    readings.removeAll()
    goodFixes.removeAll()
  }

  /// A short stop ("Kısa durak") began the next trip in the same GPS session: the fixes belong
  /// to the old one, the altimeter goes on.
  public mutating func beginNextTrip() {
    goodFixes.removeAll()
  }

  /// Relative altitude in metres; any zero, as long as it stays the same until `reset`.
  public mutating func addReading(_ meters: Double, at time: Date) {
    guard meters.isFinite else { return }
    if let last = readings.last, time < last.at {
      // A small step back is skipped. The clock was set back: the times no longer compare.
      guard last.at.timeIntervalSince(time) > Self.maxReadingGap else { return }
      reset()
    }
    Self.append(Entry(at: time, meters: meters), to: &readings)
  }

  /// Fixes with an accuracy outside 0...`goodAccuracy` are ignored.
  public mutating func addFix(_ fix: LocationSample, goodAccuracy: Double) {
    guard fix.accuracy >= 0, fix.accuracy <= goodAccuracy else { return }
    if let last = goodFixes.last, fix.timestamp <= last.at { return }
    Self.append(Entry(at: fix.timestamp, meters: reading(at: fix.timestamp)), to: &goodFixes)
  }

  /// nil: no good fix up to `walkingSince`, or no reading close enough to one of the two moments.
  public func elevation(walkingSince: Date) -> Double? {
    guard let stop = reading(at: walkingSince),
          let entrance = goodFixes.last(where: { $0.at <= walkingSince })?.meters
    else { return nil }
    return stop - entrance
  }

  /// For the park written by one reduction; nil when it wrote none, or one without an observed
  /// walking start (stationary timeout, "Çok kısa yolculuk").
  public func elevation(from old: DetectionState, event: DetectionEvent, effects: [Effect], now: Date) -> Double? {
    guard effects.contains(where: { if case .saveParking = $0 { return true } else { return false } }),
          let walkingSince = Self.walkingStart(from: old, event: event, effects: effects, now: now)
    else { return nil }
    return elevation(walkingSince: walkingSince)
  }

  /// The walking start the reducer used for the park it wrote.
  static func walkingStart(from old: DetectionState, event: DetectionEvent, effects: [Effect], now: Date) -> Date? {
    switch old {
    case let .maybeParked(trip, _, walkingSince):
      // An earlier short stop that was still pending is the one that ends the trip.
      return effects.isShortStopSplit ? (trip.pendingStop?.walkingSince ?? walkingSince) : walkingSince
    case let .driving(trip):
      if effects.isShortStopSplit { return trip.pendingStop?.walkingSince }
      // A late walking report that confirms the park at once.
      if case let .motion(activity, startedAt) = event, activity == .walking || activity == .running {
        return startedAt ?? now
      }
      return nil
    case .idle, .maybeDriving, .parked:
      return nil
    }
  }

  /// Altitude at `time`: the latest reading up to then, at most `maxReadingGap` old.
  private func reading(at time: Date) -> Double? {
    guard let entry = readings.last(where: { $0.at <= time }),
          time.timeIntervalSince(entry.at) <= Self.maxReadingGap
    else { return nil }
    return entry.meters
  }

  private static func append(_ entry: Entry, to list: inout [Entry]) {
    list.append(entry)
    let oldest = entry.at.addingTimeInterval(-window)
    let expired = list.firstIndex { $0.at >= oldest } ?? 0
    let excess = max(expired, list.count - maxEntries)
    if excess > 0 { list.removeFirst(excess) }
  }
}
