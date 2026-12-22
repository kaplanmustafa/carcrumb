import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

// "Park bildirimi" (docs/DECISIONS.md, 22 Dec 2026, kullanıcı isteği). Pure decision + the
// setting; the engine posts the local notification (Engine/ParkNotifier.swift). Foundation
// only, so it is tested with `swift test`.
//
// Privacy: the text never contains an address, coordinates or a place name. It is shown on
// the lock screen, where others can read it (same rule as the widget, "Widget gizliliği").

/// Title and body of the park notification. No location data by construction.
public struct ParkNotificationContent: Equatable, Sendable {
  public var title: String
  public var body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

public enum ParkNotificationPolicy {
  public static let titleHigh = "Park yerin kaydedildi"
  public static let titleLow = "Olası park kaydedildi"
  public static let body = "Aracına dönerken yerini CarCrumb'da görebilirsin."

  /// The notification for an automatic park the engine has just saved, or nil:
  /// - only when the setting is on (`ParkNotificationSettings`, default on),
  /// - only when the park is in the store after the write (`ParkingWriteOutcome.wasWritten`;
  ///   a park kept out by `ParkingPolicy` or dropped without a trip row notifies nothing),
  /// - never for a short-stop split ("Kısa durak"): the same reduction already began the next
  ///   trip, the car is moving again,
  /// - title by confidence: high → "Park yerin kaydedildi", low (also "Olası park" of a trip
  ///   without car link) → "Olası park kaydedildi".
  /// Manual pins never reach this (they are not engine `saveParking` effects).
  /// Authorization is checked by the poster (never requested from the background).
  public static func content(
    for point: ParkPoint, outcome: ParkingWriteOutcome?, splitting: Bool, enabled: Bool
  ) -> ParkNotificationContent? {
    guard enabled, !splitting, outcome?.wasWritten == true else { return nil }
    return ParkNotificationContent(title: point.confidence == .high ? titleHigh : titleLow, body: body)
  }

  /// Authorization statuses under which a notification may be posted. "notDetermined" and
  /// "denied" never post (and the engine never asks from the background).
  public static func canPost(authorization: String) -> Bool {
    authorization == "authorized" || authorization == "provisional"
  }
}

/// "Park bildirimi" setting (UserDefaults; readable without JS, e.g. in a background wake).
public final class ParkNotificationSettings: @unchecked Sendable {
  public static let enabledKey = "carcrumb.parkNotificationsEnabled"

  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Missing value → true (default on). The system authorization is separate: without it
  /// nothing is posted even when this is on.
  public var enabled: Bool {
    get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: Self.enabledKey) }
  }
}
