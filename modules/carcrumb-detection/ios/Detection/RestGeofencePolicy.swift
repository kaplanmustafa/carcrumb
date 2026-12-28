import Foundation

/// "Bekleme çemberi" (docs/DECISIONS.md, 28 Dec 2026): whether, and how large, a second
/// geofence is placed where the phone rests, purely as a wake source. The park geofence only
/// exists around a written park; with no park yet (new install) or after a missed park it is
/// absent or far away, and only significant changes / CLVisit would wake the app.
///
/// Pure decision (no CoreLocation), so `swift test` covers it. Not part of the reducer: the
/// circle never changes the detection state, is not a park and is never stored. The engine
/// decides on its queue and hands the result to `LocationSensor.setRestGeofence`.
public enum RestGeofencePolicy {
  /// Where the candidate point comes from. GPS is never started for it.
  public enum Source: String, Sendable {
    /// CLVisit arrival still in progress (the sensor drops visits already departed).
    case visitArrival
    /// Last usable fix of a GPS session that ended without writing a park.
    case gpsSessionEnd
    /// The location the system already has when the engine starts, the app becomes active or
    /// the location permission changes.
    case appOpen
  }

  public static let minRadius: Double = 150
  public static let maxRadius: Double = 300
  /// Room between the accuracy circle and the geofence edge.
  public static let accuracyMargin: Double = 100
  public static let maxAccuracy: Double = 100
  /// CLVisit points are coarse by nature.
  public static let maxVisitAccuracy: Double = 200
  /// Not applied to visits: their date is the arrival, often reported many minutes later.
  public static let maxAge: TimeInterval = 120
  /// Closer to the park than this, the park geofence is enough.
  public static let minDistanceFromPark: Double = 1_000
  /// `gpsSessionEnd`: the phone really stands still (below walking speed).
  public static let restingSpeed: Double = 0.7
  /// `gpsSessionEnd`: at most one placement per interval. Otherwise a walk would chain circle →
  /// exit → 5 min of GPS → next circle.
  public static let gpsSessionInterval: TimeInterval = 15 * 60

  /// Radius (m) of the circle to place at `candidate`, or nil: do not place one (an existing
  /// circle stays as it is).
  /// - Parameters:
  ///   - isResting: IDLE / PARKED.
  ///   - lastPark: the park that owns the park geofence (nil: there is none).
  ///   - lastGPSSessionPlacement: when a `gpsSessionEnd` circle was last placed.
  public static func radius(
    isResting: Bool, candidate: LocationSample, source: Source,
    lastPark: LocationSample?, lastGPSSessionPlacement: Date?, now: Date
  ) -> Double? {
    guard isResting, hasUsableAccuracy(candidate, source: source) else { return nil }
    if source != .visitArrival {
      // abs: a fix dated in the future (clock set back) is as unreliable as an old one.
      guard abs(now.timeIntervalSince(candidate.timestamp)) <= maxAge else { return nil }
    }
    if source == .gpsSessionEnd {
      guard candidate.speed >= 0, candidate.speed < restingSpeed else { return nil } // negative = unknown
      if let last = lastGPSSessionPlacement {
        let elapsed = now.timeIntervalSince(last)
        // elapsed < 0: the clock was set back, the stored time is meaningless (no lockout).
        guard elapsed < 0 || elapsed >= gpsSessionInterval else { return nil }
      }
    }
    if let lastPark, candidate.distance(to: lastPark) <= minDistanceFromPark { return nil }
    return min(maxRadius, max(minRadius, candidate.accuracy + accuracyMargin))
  }

  /// Valid (non-negative) accuracy within the source's limit.
  public static func hasUsableAccuracy(_ sample: LocationSample, source: Source) -> Bool {
    sample.accuracy >= 0 && sample.accuracy <= (source == .visitArrival ? maxVisitAccuracy : maxAccuracy)
  }
}
