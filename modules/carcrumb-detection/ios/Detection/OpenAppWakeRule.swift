import Foundation

/// "Uygulama açılışı" (docs/DECISIONS.md "Uyandırıcılar", 2 Jan 2027): iOS may answer the start
/// of significant-change monitoring with the place the phone already is. When the user opens
/// the app, such a first fix is no movement and must not cost 5 min of GPS.
///
/// Pure decision (no CoreLocation), so `swift test` covers it. Only for the first fix of a
/// process, with the app on screen; every other significant change wakes as before.
public enum OpenAppWakeRule {
  /// A circle iOS watches and the phone has not left (park or rest geofence): leaving it wakes
  /// the app by itself.
  public struct Circle: Equatable, Sendable {
    public var center: LocationSample
    public var radius: Double

    public init(center: LocationSample, radius: Double) {
      self.center = center
      self.radius = radius
    }
  }

  /// Significant-change fixes are coarse; one worse than this says nothing about a circle.
  public static let maxAccuracy: Double = 500

  /// Later than this after the start, the first fix is a real change, not the answer to the start.
  public static let startAnswerWindow: TimeInterval = 60

  public static func isStartAnswer(startedAt: Date, now: Date) -> Bool {
    (0...startAnswerWindow).contains(now.timeIntervalSince(startedAt))
  }

  /// false: the phone is still inside a watched circle and not at vehicle speed. In doubt
  /// (no circle, poor or unknown accuracy, outside) true: a missed drive is worse than GPS.
  public static func wakes(_ fix: LocationSample, circles: [Circle], config: DetectionConfig = DetectionConfig()) -> Bool {
    guard fix.accuracy >= 0, fix.accuracy <= maxAccuracy, fix.speed <= config.maxWalkingSpeed else { return true }
    return !circles.contains { fix.distance(to: $0.center) <= $0.radius + fix.accuracy }
  }
}
