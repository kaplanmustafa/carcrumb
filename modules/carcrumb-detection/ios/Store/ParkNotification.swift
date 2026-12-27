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

/// The three notification texts, localized ("Diller", docs/DECISIONS.md, 22 Dec 2026).
///
/// The translations live in `locales/<lang>.json` under `ios["Localizable.strings"]`; Expo's
/// `withLocales` (prebuild, @expo/config-plugins ios/Locales.js) writes them to
/// `<lang>.lproj/Localizable.strings` in the app bundle, so they are read natively, without
/// JS (background wake). The lookup is injected (the engine passes `Bundle.main`), which keeps
/// this file Foundation-only and the choice testable. The Turkish source text is the fallback
/// for a key missing from the bundle; the device language → `.lproj` choice (English when the
/// device language is not one of ours: CFBundleDevelopmentRegion = en) is made by the system.
public struct ParkNotificationStrings: Equatable, Sendable {
  public static let titleHighKey = "CarCrumbParkSavedTitle"
  public static let titleLowKey = "CarCrumbParkPossibleTitle"
  public static let bodyKey = "CarCrumbParkBody"

  /// Source language (tr); also the fallback when a key is not found.
  public static let turkish = ParkNotificationStrings(
    titleHigh: "Park yerin kaydedildi",
    titleLow: "Olası park kaydedildi",
    body: "Aracına dönerken yerini CarCrumb'da görebilirsin.")

  public var titleHigh: String
  public var titleLow: String
  public var body: String

  public init(titleHigh: String, titleLow: String, body: String) {
    self.titleHigh = titleHigh
    self.titleLow = titleLow
    self.body = body
  }

  /// `lookup(key, fallback)` returns the localized text, or `fallback` when the key is missing
  /// (the contract of `Bundle.localizedString(forKey:value:table:)`). An empty result also
  /// falls back, so a broken strings file never posts an empty notification.
  public static func resolved(_ lookup: (_ key: String, _ fallback: String) -> String) -> ParkNotificationStrings {
    func text(_ key: String, _ fallback: String) -> String {
      let value = lookup(key, fallback)
      return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : value
    }
    return ParkNotificationStrings(
      titleHigh: text(titleHighKey, turkish.titleHigh),
      titleLow: text(titleLowKey, turkish.titleLow),
      body: text(bodyKey, turkish.body))
  }

  /// The texts in the app bundle's current localization (`Localizable.strings`).
  public static func localized(in bundle: Bundle) -> ParkNotificationStrings {
    resolved { key, fallback in bundle.localizedString(forKey: key, value: fallback, table: nil) }
  }
}

public enum ParkNotificationPolicy {
  public static let titleHigh = ParkNotificationStrings.turkish.titleHigh
  public static let titleLow = ParkNotificationStrings.turkish.titleLow
  public static let body = ParkNotificationStrings.turkish.body

  /// The notification for an automatic park the engine has just saved, or nil:
  /// - only when the setting is on (`ParkNotificationSettings`, default on),
  /// - only when the park is in the store after the write (`ParkingWriteOutcome.wasWritten`;
  ///   a park kept out by `ParkingPolicy` or dropped without a trip row notifies nothing),
  /// - never for a short-stop split ("Kısa durak"): the same reduction already began the next
  ///   trip, the car is moving again,
  /// - title by confidence: high → "Park yerin kaydedildi", low (also "Olası park" of a trip
  ///   without car link) → "Olası park kaydedildi" (texts from `strings`, in the device
  ///   language; Turkish by default).
  /// Manual pins never reach this (they are not engine `saveParking` effects).
  /// Authorization is checked by the poster (never requested from the background).
  public static func content(
    for point: ParkPoint, outcome: ParkingWriteOutcome?, splitting: Bool, enabled: Bool,
    strings: ParkNotificationStrings = .turkish
  ) -> ParkNotificationContent? {
    guard enabled, !splitting, outcome?.wasWritten == true else { return nil }
    return ParkNotificationContent(
      title: point.confidence == .high ? strings.titleHigh : strings.titleLow, body: strings.body)
  }

  /// Authorization statuses under which a notification may be posted. "notDetermined" and
  /// "denied" never post (and the engine never asks from the background).
  public static func canPost(authorization: String) -> Bool {
    authorization == "authorized" || authorization == "provisional"
  }
}

/// A park whose write the store deferred (database unavailable before the first unlock:
/// `saveParking` threw `.unavailable` and buffered it). Its notification waits for the
/// store's replay (`DetectionStore.setDeferredParkingHandler`) and is posted only if the park
/// is really written then; a park the replay rejects (`ParkingPolicy`, unlinked park without
/// its trip row) or that fails notifies nothing. Cancelled when the next trip begins or the
/// history is deleted, so a late replay never announces a park the car has already left.
/// At most one waits (the latest automatic park). Engine-queue confined.
public struct DeferredParkNotification: Equatable, Sendable {
  public private(set) var waiting: ParkPoint?

  public init() {}

  /// `saveParking` was deferred for `point`. A short-stop split never notifies.
  public mutating func deferred(_ point: ParkPoint, splitting: Bool) {
    waiting = splitting ? nil : point
  }

  public mutating func cancel() {
    waiting = nil
  }

  /// The store replayed `point` with `outcome` (nil: the write failed). Returns the content to
  /// post, or nil (not the waiting park, not written, or the setting is off).
  public mutating func replayed(
    _ point: ParkPoint, outcome: ParkingWriteOutcome?, enabled: Bool,
    strings: ParkNotificationStrings = .turkish
  ) -> ParkNotificationContent? {
    guard let waiting, waiting == point else { return nil }
    self.waiting = nil
    return ParkNotificationPolicy.content(
      for: point, outcome: outcome, splitting: false, enabled: enabled, strings: strings)
  }
}

/// Orders an asynchronous post (authorization check, then add) against a later removal.
/// `post` captures the generation before its asynchronous check; `remove` advances it; the add
/// happens only if the generation is still the captured one, decided under the same lock
/// that `remove` takes, so a notification removed while its post was in flight is never added
/// afterwards. Thread-safe.
public final class NotificationPostGate: @unchecked Sendable {
  private let lock = NSLock()
  private var generation: UInt64 = 0

  public init() {}

  /// Generation to pass back to `performIfCurrent`.
  public func current() -> UInt64 {
    lock.lock(); defer { lock.unlock() }
    return generation
  }

  /// Invalidates every captured generation; `body` (the removal itself) runs under the lock,
  /// so it is ordered with any `performIfCurrent` body.
  public func advance(_ body: () -> Void = {}) {
    lock.lock(); defer { lock.unlock() }
    generation &+= 1
    body()
  }

  /// Runs `body` (the add) under the lock if `captured` is still current. Returns whether it ran.
  @discardableResult
  public func performIfCurrent(_ captured: UInt64, _ body: () -> Void) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard captured == generation else { return false }
    body()
    return true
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
