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
}

/// Result of a manual edit. `currentParking` is the current park AFTER the edit ("Arabam
/// nerede"); `currentParkingChanged` tells the engine to move (or remove) the park geofence.
public struct ManualEditResult: Equatable, Sendable {
  /// Trip the edit produced: the second part of a split, the merged trip, the trip the manual
  /// park was attached to (nil: none), the edited trip for confirm / delete.
  public var tripID: Int64?
  public var currentParking: StoredParking?
  public var currentParkingChanged: Bool

  public init(tripID: Int64?, currentParking: StoredParking?, currentParkingChanged: Bool) {
    self.tripID = tripID
    self.currentParking = currentParking
    self.currentParkingChanged = currentParkingChanged
  }

  /// Same row id and same content: unchanged. A replaced park always has a new id.
  static func make(tripID: Int64?, before: StoredParking?, after: StoredParking?) -> ManualEditResult {
    ManualEditResult(tripID: tripID, currentParking: after, currentParkingChanged: before != after)
  }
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

  /// Trip a manual park is attached to: the newest trip in list order when it is closed and
  /// not `uncertain`, else none. Attaching it to that trip makes it REPLACE the trip's
  /// automatic park (one park per trip, rule 2), so the wrong automatic point is deleted
  /// instead of lingering in the last 3; an uncertain trip cannot have a park (rule 1), and
  /// an older confirmed trip is not chosen because its park is no longer the car's place
  /// evidence after a newer trip. Returns `.failure(.tripOpen)` when the newest trip is open.
  static func manualParkingTrip(newest: StoredTrip?) -> Result<Int64?, ManualEditError> {
    guard let newest else { return .success(nil) }
    guard let status = newest.status else { return .failure(.tripOpen) }
    return .success(status == .uncertain ? nil : newest.id)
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

extension StoredParking {
  /// Reducer value for this park (the engine's PARKED state). Speed unknown.
  public var parkPoint: ParkPoint {
    ParkPoint(
      location: LocationSample(latitude: latitude, longitude: longitude, accuracy: accuracy, speed: -1, timestamp: fixAt),
      confidence: confidence,
      parkedAt: parkedAt)
  }
}
