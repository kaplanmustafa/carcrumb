import Foundation

/// Which stop a note written before the park exists belongs to ("Otopark notu",
/// docs/DECISIONS.md), and how long it waits. Pure; the reducer does not know about notes.
///
/// A stop is identified by its walking start (`walkingSince` of MAYBE_PARKED): a pending short
/// stop ("Kısa durak") keeps it, a new MAYBE_PARKED always has another one. The stop is never
/// persisted; after a relaunch it is derived from the restored state.
public enum PendingParkNoteRule {
  /// After a relaunch: the stop a note found in the store belongs to. nil: not known, the note is
  /// dropped. That includes a new MAYBE_PARKED while an earlier short stop is still pending: the
  /// note may be about either one, and a note at the wrong park is worse than none.
  public static func stop(of state: DetectionState) -> Date? {
    switch state {
    case let .maybeParked(trip, _, walkingSince):
      if let pending = trip.pendingStop, pending.walkingSince != walkingSince { return nil }
      return walkingSince
    case let .driving(trip):
      return trip.pendingStop?.walkingSince
    case .idle, .maybeDriving, .parked:
      return nil
    }
  }

  /// One reduction (or restore) `old` → `next` with `effects`: does the note of `stop` keep
  /// waiting, or go to the park written in `effects`? false: it is dropped before they are applied.
  public static func keepsNote(
    of stop: Date, from old: DetectionState, to next: DetectionState, effects: [Effect]
  ) -> Bool {
    if let endedAt = effects.tripEnd {
      guard effects.contains(where: \.isSaveParking) else { return false }
      // A split closes the trip at the walking start of the stop whose park it writes.
      if effects.isShortStopSplit { return endedAt == stop }
      switch old {
      case let .maybeParked(_, _, walkingSince):
        return walkingSince == stop
      case let .driving(trip):
        // Stationary timeout with a pending short stop: the same park only if the car has not
        // moved since. A new stop confirmed right away ends later than the pending one began.
        return trip.pendingStop?.walkingSince == stop && endedAt <= stop
      case .idle, .maybeDriving, .parked:
        return false
      }
    }
    switch next {
    case let .maybeParked(trip, _, walkingSince):
      return walkingSince == stop || trip.pendingStop?.walkingSince == stop
    case let .driving(trip):
      return trip.pendingStop?.walkingSince == stop
    case .idle, .maybeDriving, .parked:
      return false
    }
  }
}

private extension Array where Element == Effect {
  var tripEnd: Date? {
    for case let .endTrip(_, endedAt) in self { return endedAt }
    return nil
  }
}
