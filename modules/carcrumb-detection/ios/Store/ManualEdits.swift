import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

// Manual corrections (docs/DECISIONS.md "Manuel düzeltmeler", 28 Nov 2026): the user knows
// best, a manual edit wins over automatic decisions. Pure rules shared by `GRDBDetectionStore`
// and `InMemoryDetectionStore` so both behave identically. Foundation only, no clock, no I/O.
//
// Privacy: coordinates pass through here (manual park, split / merge routes); never log them.

/// Why a manual edit was refused. Nothing was written in any of these cases. The raw values
/// are stable (bridge error codes are derived from them); they never contain record content.
public enum ManualEditError: String, Error, Equatable, Sendable {
  /// No trip with that id (deleted, or never existed).
  case tripNotFound
  /// The trip is still open (no status yet), or (manual park) a trip is in progress: edits
  /// apply only to closed trips, the running trip belongs to the detection engine.
  case tripOpen
  /// `splitTrip`: the index is not an inner point of the stored route (first / last point,
  /// out of range, or the route has fewer than 3 points, e.g. purged by retention).
  case invalidSplitPoint
  /// `mergeTrips`: same trip twice, or another trip lies between the two in list order.
  case tripsNotAdjacent
  /// `setManualParking`: latitude / longitude not finite or out of range.
  case invalidCoordinate
  /// `addManualTrip`: times not finite / before `ManualEdits.earliestManualTripStart`, end not
  /// after start, end more than `ManualEdits.futureTolerance` in the future, longer than
  /// `ManualEdits.maxManualTripDuration`, or the distance not nil / finite / 0...2000 km.
  case invalidTime
  /// `addManualTrip`: the interval overlaps another trip (touching endpoints are allowed).
  case tripOverlap
  /// `setManualParking` with an explicit trip: the trip is not confirmed or not the newest in
  /// list order (a manual park may only replace the park of the newest trip).
  case notNewestTrip
  /// `splitTrip` / `mergeTrips` / `setTripConfirmed(false)` on a manually added trip: it has
  /// no route to split or join and no car link to deny (a wrong one is deleted instead).
  case manualTrip
}

/// Result of a manual edit. `currentParking` is the current park AFTER the edit ("Arabam
/// nerede"); `geofenceParking` is the park the geofence belongs to after the edit
/// (`ParkingPolicy.geofenceParking`: the newest park, also an unlinked one since 22 Dec 2026,
/// so it is the current park), and `geofenceParkingChanged` tells the engine to move (or
/// remove) the park geofence.
public struct ManualEditResult: Equatable, Sendable {
  /// Trip the edit produced: the second part of a split, the merged trip, the trip the manual
  /// park was attached to (nil: none), the edited trip for confirm / delete.
  public var tripID: Int64?
  public var currentParking: StoredParking?
  public var currentParkingChanged: Bool
  public var geofenceParking: StoredParking?
  public var geofenceParkingChanged: Bool
  /// `deleteTrip` only: when the deleted trip was, so "Kurtarma" does not bring it back
  /// (`MissedTripLedger.deleted`), and whether it was the newest in list order.
  public var deletedTrip: TripInterval?
  public var deletedNewestTrip = false
  /// `setManualParking` only: `ManualEdits.correctedMeters`, for the decision log.
  public var correctedMeters: Double?

  public init(
    tripID: Int64?, currentParking: StoredParking?, currentParkingChanged: Bool,
    geofenceParking: StoredParking? = nil, geofenceParkingChanged: Bool = false
  ) {
    self.tripID = tripID
    self.currentParking = currentParking
    self.currentParkingChanged = currentParkingChanged
    self.geofenceParking = geofenceParking
    self.geofenceParkingChanged = geofenceParkingChanged
  }

  /// Current and geofence park at one moment (read inside the edit's transaction).
  struct Parks: Equatable {
    var current: StoredParking?
    var geofence: StoredParking?
  }

  /// Same row id and same content (incl. `unlinked`): unchanged. A replaced park always has a
  /// new id. Confirming a trip with an unlinked current park changes both: it is no longer
  /// unlinked, and it is now the geofence park.
  static func make(tripID: Int64?, before: Parks, after: Parks) -> ManualEditResult {
    ManualEditResult(
      tripID: tripID,
      currentParking: after.current, currentParkingChanged: before.current != after.current,
      geofenceParking: after.geofence,
      geofenceParkingChanged: !sameGeofence(before.geofence, after.geofence))
  }

  /// The geofence depends only on which park row it belongs to and where that park is: by row
  /// id and point. Not the trip reference (a split moves the park row to the second part, the
  /// geofence stays put) and not `unlinked` (confirming a trip does not move its park).
  static func sameGeofence(_ a: StoredParking?, _ b: StoredParking?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?): return a.id == b.id && a.latitude == b.latitude && a.longitude == b.longitude
    default: return false
    }
  }
}

/// Where a trip row came from. Stored in `trips.source` (schema v4).
public enum TripSource: String, Codable, Sendable, CaseIterable {
  /// Recorded by detection (the default, also for every row written before v4).
  case auto
  /// Added by the user ("Elle eklendi"): confirmed, no route, never split / merged / denied.
  case manual
}

/// Where a park row came from. Stored in `parkings.source` (schema v3).
public enum ParkingSource: String, Codable, Sendable, CaseIterable {
  /// Chosen by detection (the default, also for every row written before v3).
  case auto
  /// Chosen by the user on the map ("Elle düzeltildi"). Always high confidence.
  case manual
}

public enum ManualEdits {
  /// Horizontal accuracy stored for a manual park: the user put the pin exactly where the car
  /// is, there is no GPS error to report. The UI shows "Elle düzeltildi" instead of ±metres.
  public static let manualAccuracy: Double = 0

  /// Finite and inside the valid range (same bounds as the `parkings` CHECK constraints).
  public static func validateCoordinate(latitude: Double, longitude: Double) throws {
    guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else {
      throw ManualEditError.invalidCoordinate
    }
  }

  /// The park point written for a manual correction: high confidence, parked "now".
  public static func manualParkPoint(latitude: Double, longitude: Double, at now: Date) -> ParkPoint {
    ParkPoint(
      location: LocationSample(latitude: latitude, longitude: longitude, accuracy: manualAccuracy, speed: -1, timestamp: now),
      confidence: .high,
      parkedAt: now)
  }

  /// Farther than this the pin is another place (a missed trip), not a corrected GPS error.
  public static let maxCorrection: Double = 500

  /// Metres from `old` to the pin; nil beyond `maxCorrection` (another place).
  private static func samePlaceMeters(from old: StoredParking, to new: ParkPoint) -> Double? {
    let meters = old.parkPoint.location.distance(to: new.location)
    return meters <= maxCorrection ? meters : nil
  }

  /// "Karar günlüğü": how far the user moved the automatic park `old` (the newest park before the
  /// edit). nil when there is nothing to compare: no park, an earlier manual one, one farther than
  /// `maxCorrection`, or the park of an earlier trip than the newest (whose own park was missed).
  /// The newest trip, not the one the pin is attached to: that is nil for an uncertain trip too.
  static func correctedMeters(from old: StoredParking?, to new: ParkPoint, newestTripID: Int64?) -> Double? {
    guard let old, old.source == .auto, old.tripID == newestTripID else { return nil }
    return samePlaceMeters(from: old, to: new)
  }

  /// "Otopark notu": the note that moves from `old` to the pin's new row, because the pin only
  /// corrects the same park (also an earlier manual one). nil: no note, or another park. A pin
  /// without trip (uncertain trip, or set after `manualParkingBindWindow`) counts as the park of
  /// the newest trip when it was set after that trip ended.
  static func carriedNote(from old: StoredParking?, to new: ParkPoint, newest: StoredTrip?) -> String? {
    guard let old, let note = old.note, samePlaceMeters(from: old, to: new) != nil else { return nil }
    if old.tripID == newest?.id { return note }
    guard old.tripID == nil, old.source == .manual, let endedAt = newest?.endedAt, old.parkedAt >= endedAt else { return nil }
    return note
  }

  /// How long after the newest trip ended a manual park is still attached to it
  /// (docs/DECISIONS.md "Elle park bağı", 29 Nov 2026).
  public static let manualParkingBindWindow: TimeInterval = 12 * 3600

  /// Trip a manual park is attached to when the caller names none: the newest trip in list
  /// order when it is closed, `confirmed` and ended at most `manualParkingBindWindow`
  /// before `now` (exactly 12 h still binds; an end after `now`, clock jump, binds too), else
  /// none. Attaching it makes it REPLACE that trip's automatic park (one park per trip, rule
  /// 2), so the wrong automatic point is deleted instead of lingering in the last 3. Not
  /// attached: an uncertain trip cannot have a manual park (rule 1); a `recovered` one is not
  /// confirmed either (maybe a bus), and denying it later must not delete the user's pin; after 12 h the car may have been
  /// moved without detection, so the old trip's park is kept as it was; an older trip than the
  /// newest is never chosen (its park is no longer the car's place evidence).
  /// Returns `.failure(.tripOpen)` when the newest trip is open.
  public static func manualParkingTrip(newest: StoredTrip?, now: Date) -> Result<Int64?, ManualEditError> {
    guard let newest else { return .success(nil) }
    guard newest.status != nil, let endedAt = newest.endedAt else { return .failure(.tripOpen) }
    guard newest.status == .confirmed, endedAt >= now.addingTimeInterval(-manualParkingBindWindow) else {
      return .success(nil)
    }
    return .success(newest.id)
  }

  /// Trip a manual park is attached to when the caller names one (the pin sheet right after
  /// "Yolculuk ekle"): it must exist (`tripNotFound`), be closed (`tripOpen`), be
  /// confirmed and be the newest trip in list order (`notNewestTrip`). No time window.
  /// - Parameters:
  ///   - requested: the row of the named trip (nil: no such row).
  ///   - newest: the newest trip in list order.
  public static func manualParkingTrip(requested: StoredTrip?, newest: StoredTrip?) -> Result<Int64?, ManualEditError> {
    guard let requested else { return .failure(.tripNotFound) }
    guard requested.status != nil, requested.endedAt != nil else { return .failure(.tripOpen) }
    guard requested.status == .confirmed, newest?.id == requested.id else { return .failure(.notNewestTrip) }
    return .success(requested.id)
  }

  // MARK: Manual trip ("Yolculuk ekle", docs/DECISIONS.md "Konumsuz mod araçları")

  /// The end may lie this far after `now` (clock skew between the picker and the engine).
  public static let futureTolerance: TimeInterval = 60
  public static let maxManualTripDuration: TimeInterval = 24 * 3600
  public static let maxManualTripDistance: Double = 2_000_000
  /// Earliest accepted start (1 Jan 2000 UTC). Not a product rule: a sanity bound that keeps
  /// every stored date a 4-digit-year text, so text comparison in SQL stays chronological
  /// (see StoreSchema) and `Date` arithmetic never sees absurd values.
  public static let earliestManualTripStart = Date(timeIntervalSince1970: 946_684_800)

  /// End after start, not more than `futureTolerance` after `now`, at most 24 h; distance
  /// optional, finite, 0...2000 km. Throws `invalidTime` (the distance included).
  public static func validateManualTrip(startedAt: Date, endedAt: Date, distanceMeters: Double?, now: Date) throws {
    let start = startedAt.timeIntervalSince1970, end = endedAt.timeIntervalSince1970
    guard start.isFinite, end.isFinite, startedAt >= earliestManualTripStart,
          endedAt > startedAt,
          endedAt <= now.addingTimeInterval(futureTolerance),
          end - start <= maxManualTripDuration
    else { throw ManualEditError.invalidTime }
    if let d = distanceMeters {
      guard d.isFinite, d >= 0, d <= maxManualTripDistance else { throw ManualEditError.invalidTime }
    }
  }

  /// Whether [start, end] overlaps an existing trip's [startedAt, endedAt ?? now]. Touching
  /// endpoints (one ends exactly when the other starts) do not overlap.
  public static func overlaps(start: Date, end: Date, with trip: StoredTrip, now: Date) -> Bool {
    let otherEnd = trip.endedAt ?? max(now, trip.startedAt)
    return start < otherEnd && trip.startedAt < end
  }

  /// List key of a manual or recovered trip, so that it sits by its start time (`trips.listOrder`).
  /// nil = no explicit key (listOrder NULL): its new, highest id makes it the newest.
  /// - Parameters:
  ///   - previousKey: list key of `prev`, the trip with the greatest `startedAt` before the new
  ///     start (ties: the greatest list key); nil when there is none.
  ///   - previousIsNewest: `prev` is the newest trip in list order.
  ///   - nextKeyAfterPrevious: the smallest list key above `previousKey`.
  ///   - minimumKey: the smallest list key of all trips (nil: no trips).
  /// No `prev`: one below the oldest (or NULL for the first trip ever).
  public static func manualTripListKey(
    previousKey: Double?, previousIsNewest: Bool, nextKeyAfterPrevious: Double?, minimumKey: Double?
  ) -> Double? {
    guard let previousKey else { return minimumKey.map { $0 - 1 } }
    if previousIsNewest { return nil }
    return listKeyAfter(previousKey, next: nextKeyAfterPrevious)
  }

  // MARK: Split

  public struct SplitPlan: Equatable, Sendable {
    /// Position (0-based, route order) of the split point. It ends the first part and is
    /// copied as the first point of the second part, so both parts draw a continuous line.
    public var index: Int
    /// End of the first part = start (and detection) of the second part.
    public var splitAt: Date
    /// First part's `detectedAt` (never after its new end; `startedAt <= detectedAt` kept).
    public var firstDetectedAt: Date
    public var firstDistance: Double?
    public var secondDistance: Double?
  }

  /// - Parameters:
  ///   - trip: the closed trip to split.
  ///   - route: its stored route in route order.
  ///   - index: position of the split point in `route` (the index in `getTripRoute`).
  /// Distances: the trip's stored total (accumulated before thinning, possibly larger than
  /// the stored polyline) is distributed over the parts in proportion to their polyline
  /// lengths, so `first + second == total` exactly and no metre is lost or invented.
  /// The split time is the point's fix time, clamped into the trip's [start, end] (a device
  /// clock jump during the trip must not produce a part that ends before it starts).
  public static func splitPlan(trip: StoredTrip, route: [RoutePoint], index: Int) throws -> SplitPlan {
    guard trip.status != nil, let endedAt = trip.endedAt else { throw ManualEditError.tripOpen }
    guard route.count >= 3, index > 0, index < route.count - 1 else { throw ManualEditError.invalidSplitPoint }
    let splitAt = min(max(route[index].timestamp, trip.startedAt), max(endedAt, trip.startedAt))
    let first = RouteDistance.meters(Array(route[0...index])) ?? 0
    let second = RouteDistance.meters(Array(route[index...])) ?? 0
    let total = RouteDistance.closing(accumulated: trip.distanceMeters, routeSum: first + second) ?? 0
    let firstDistance: Double
    if first + second > 0 {
      firstDistance = total * first / (first + second)
    } else {
      firstDistance = total / 2
    }
    return SplitPlan(
      index: index,
      splitAt: splitAt,
      firstDetectedAt: min(trip.detectedAt, splitAt),
      firstDistance: firstDistance,
      secondDistance: max(0, total - firstDistance))
  }

  // MARK: Merge

  /// Either uncertain → uncertain (a merged trip cannot vouch for a car link it did not have
  /// throughout); both confirmed → confirmed; otherwise (recovered involved) recovered.
  public static func mergedStatus(_ a: StoredTripStatus, _ b: StoredTripStatus) -> StoredTripStatus {
    if a == .uncertain || b == .uncertain { return .uncertain }
    if a == .confirmed && b == .confirmed { return .confirmed }
    return .recovered
  }

  /// First distance + second distance + the bridge segment from the first trip's last route
  /// point to the second trip's first one (the stretch driven while "parked" in between).
  /// Unknown parts count as 0; nil only when everything is unknown.
  public static func mergedDistance(
    first: Double?, second: Double?, firstLast: RoutePoint?, secondFirst: RoutePoint?
  ) -> Double? {
    let bridge: Double? = {
      guard let a = firstLast, let b = secondFirst else { return nil }
      return a.distance(to: b)
    }()
    let parts = [first, second, bridge].compactMap { $0 }
    return parts.isEmpty ? nil : parts.reduce(0, +)
  }

  /// Merged route: first trip's points, then the second's; the second's first point is
  /// dropped when it is an exact copy of the first's last one (left by an earlier split).
  public static func mergedRoute(_ first: [RoutePoint], _ second: [RoutePoint]) -> [RoutePoint] {
    if let last = first.last, let head = second.first, last == head {
      return first + second.dropFirst()
    }
    return first + second
  }

  // MARK: List order

  /// Trips are listed by write order (row id), not by the clock (see `DetectionStore.trips`).
  /// A split adds a row with a NEW (higher) id that must still be listed right after its
  /// original, before every later trip: it gets the list key halfway between the original's
  /// key and the next key above it. Keys of untouched trips are their ids, so new trips
  /// (higher ids) always sort after every split part. Ties (after ~50 splits between the
  /// same two neighbours, Double precision) fall back to id order.
  public static func listKeyAfter(_ key: Double, next: Double?) -> Double {
    guard let next, next > key else { return key + 0.5 }
    return key + (next - key) / 2
  }
}

/// Engine state after a successful manual edit (`DetectionEngine.afterManualEdit`). Pure, so
/// it is tested with `swift test`. The state follows the store wherever it remembers a park,
/// so `state.json` never keeps a deleted / corrected point and such a point is never restored
/// to PARKED nor used as a trip start ("Başlangıç noktası"):
/// - PARKED takes the current park after the edit, IDLE when none is left;
/// - IDLE becomes PARKED only after a manual park;
/// - MAYBE_DRIVING that came from PARKED (`departure` set) takes the current park as its
///   departure (nil when none is left); one that came from IDLE takes a manual park only
///   (the same rule as IDLE: an older park the engine did not consider the car's spot is not
///   adopted by an unrelated edit);
/// - DRIVING / MAYBE_PARKED keep the running trip (its own park follows); only a start point
///   still pending (`Trip.pendingDeparture`) follows the store the same way.
public enum ManualEditStatePolicy {
  public static func state(after state: DetectionState, currentParking: ParkPoint?, manualPark: Bool) -> DetectionState {
    switch state {
    case .parked:
      return currentParking.map { .parked($0) } ?? .idle
    case .idle:
      guard manualPark, let park = currentParking else { return .idle }
      return .parked(park)
    case let .maybeDriving(since, carLink, departure):
      guard departure != nil || manualPark else { return state }
      return .maybeDriving(since: since, carLink: carLink, departure: currentParking)
    case var .driving(trip):
      refresh(&trip, currentParking)
      return .driving(trip)
    case .maybeParked(var trip, let candidate, let walkingSince):
      refresh(&trip, currentParking)
      return .maybeParked(trip: trip, candidate: candidate, walkingSince: walkingSince)
    }
  }

  /// The running trip is kept; only a still pending start point candidate
  /// (`Trip.pendingDeparture`, first ~2 min) follows the store like `departure`.
  private static func refresh(_ trip: inout Trip, _ currentParking: ParkPoint?) {
    guard let pending = trip.pendingDeparture else { return }
    trip.pendingDeparture = currentParking.map { PendingDeparture(park: $0, until: pending.until) }
  }
}

extension StoredParking {
  /// Reducer value for this park (the engine's PARKED state). Speed unknown.
  public var parkPoint: ParkPoint {
    ParkPoint(
      location: LocationSample(latitude: latitude, longitude: longitude, accuracy: accuracy, speed: -1, timestamp: fixAt),
      confidence: confidence,
      parkedAt: parkedAt)
  }
}
