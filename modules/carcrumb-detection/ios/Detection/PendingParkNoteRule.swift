import Foundation

/// Which park a note written before that park exists goes to ("Otopark notu", docs/DECISIONS.md),
/// and how long it waits. Pure; the reducer does not know about notes.
///
/// A note belongs to a place: the park candidate of the MAYBE_PARKED it was written in. It waits
/// until the car has really moved (a good fix at driving speed). An `automotive` report alone is
/// not movement: idling, or carrying the phone back to the boot, must not lose the note. The place
/// is kept in memory only; after a relaunch it is derived from the restored state.
public enum PendingParkNoteRule {
  /// Two candidates this close are the same place (as `DetectionConfig.parkConfirmDistance`).
  static let samePlace: Double = 40

  /// After a relaunch: the place a note found in the store belongs to. nil: not known, the note is
  /// dropped (a note at the wrong park is worse than none).
  public static func place(of state: DetectionState) -> LocationSample? {
    switch state {
    case let .maybeParked(trip, candidate, _):
      if let pending = trip.pendingStop, !isSamePlace(pending.candidate, candidate) { return nil }
      return candidate
    case let .driving(trip):
      return trip.pendingStop?.candidate
    case .idle, .maybeDriving, .parked:
      return nil
    }
  }

  /// One reduction (or restore) to `next` with `effects`: does the note of `place` keep waiting,
  /// or go to the park written in `effects`? false: it is dropped before they are applied.
  public static func keepsNote(of place: LocationSample, to next: DetectionState, effects: [Effect]) -> Bool {
    for case let .saveParking(point) in effects { return isSamePlace(point.location, place) }
    if effects.contains(where: \.isEndTrip) { return false }
    switch next {
    case let .maybeParked(trip, candidate, _):
      return isSamePlace(candidate, place) || isPending(at: place, trip)
    case let .driving(trip):
      // `candidateExcludedSince`: back in DRIVING without proof that the car moves.
      return trip.candidateExcludedSince != nil || isPending(at: place, trip)
    case .idle, .maybeDriving, .parked:
      return false
    }
  }

  /// A short stop ("Kısa durak") there may still be written as a park.
  private static func isPending(at place: LocationSample, _ trip: Trip) -> Bool {
    trip.pendingStop.map { isSamePlace($0.candidate, place) } ?? false
  }

  private static func isSamePlace(_ a: LocationSample, _ b: LocationSample) -> Bool {
    a.distance(to: b) <= samePlace
  }
}
