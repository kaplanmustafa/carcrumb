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
    /// The location the system already has when the app becomes active or the location
    /// permission changes in the foreground.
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
  /// The phone stands still (below walking speed).
  public static let restingSpeed: Double = 0.7
  /// `gpsSessionEnd`: at most one placement per interval. Otherwise a walk would chain circle →
  /// exit → 5 min of GPS → next circle.
  public static let gpsSessionInterval: TimeInterval = 15 * 60

  /// Radius (m) of the circle to place at `candidate`, or nil: do not place one (an existing
  /// circle stays as it is).
  /// - Parameters:
  ///   - isResting: IDLE / PARKED.
  ///   - isStationary: the last live update of the GPS session said `stationary`. iOS then stops
  ///     sending fixes, so the last one is old or has no speed although the phone is still
  ///     there. Missing fixes alone are no evidence (tunnel, car park): pass false.
  ///   - lastPark: the park that owns the park geofence (nil: there is none).
  ///   - lastGPSSessionPlacement: when a `gpsSessionEnd` circle was last placed.
  public static func radius(
    isResting: Bool, candidate: LocationSample, source: Source, isStationary: Bool = false,
    lastPark: LocationSample?, lastGPSSessionPlacement: Date?, now: Date
  ) -> Double? {
    guard isResting, hasUsableAccuracy(candidate, source: source) else { return nil }
    let provenStandstill = source == .gpsSessionEnd && isStationary
    if source != .visitArrival, !provenStandstill {
      // abs: a fix dated in the future (clock set back) is as unreliable as an old one.
      guard abs(now.timeIntervalSince(candidate.timestamp)) <= maxAge else { return nil }
    }
    // Opened while moving (passenger, bus): not a resting place. Unknown speed (negative) is fine.
    if source == .appOpen, candidate.speed >= restingSpeed { return nil }
    if source == .gpsSessionEnd {
      if !provenStandstill {
        guard candidate.speed >= 0, candidate.speed < restingSpeed else { return nil } // negative = unknown
      }
      if let last = lastGPSSessionPlacement {
        let elapsed = now.timeIntervalSince(last)
        // elapsed < 0: the clock was set back, the stored time is meaningless (no lockout).
        guard elapsed < 0 || elapsed >= gpsSessionInterval else { return nil }
      }
    }
    if let lastPark, candidate.distance(to: lastPark) <= minDistanceFromPark { return nil }
    return min(maxRadius, max(minRadius, candidate.accuracy + accuracyMargin))
  }

  /// A CLVisit arrival reported while a GPS session ran; judged again when the state is resting.
  /// Memory only, never logged.
  public struct HeldArrival: Equatable, Sendable {
    public var place: LocationSample
    public var receivedAt: Date

    public init(place: LocationSample, receivedAt: Date) {
      self.place = place
      self.receivedAt = receivedAt
    }
  }

  /// A session after an arrival normally ends within minutes; an hour later the arrival says
  /// nothing certain about where the phone is.
  public static let maxHeldArrivalAge: TimeInterval = 60 * 60

  /// The held arrival's place if it can still be a `visitArrival` candidate, else nil.
  /// - Parameter lastFix: latest usable fix of the session. Taken after the arrival and far from
  ///   it, it proves the phone left (iOS often reports an arrival only when we drive again).
  public static func place(ofHeld held: HeldArrival, lastFix: LocationSample?, now: Date) -> LocationSample? {
    guard abs(now.timeIntervalSince(held.receivedAt)) <= maxHeldArrivalAge else { return nil }
    if let lastFix, lastFix.timestamp > held.place.timestamp,
       lastFix.distance(to: held.place) > maxRadius + held.place.accuracy { return nil }
    return held.place
  }

  /// Valid (non-negative) accuracy within the source's limit.
  public static func hasUsableAccuracy(_ sample: LocationSample, source: Source) -> Bool {
    sample.accuracy >= 0 && sample.accuracy <= (source == .visitArrival ? maxVisitAccuracy : maxAccuracy)
  }
}
