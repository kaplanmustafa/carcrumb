import Foundation
import os
import UserNotifications

/// Local "park yerin kaydedildi" notification (docs/DECISIONS.md "Park bildirimi", 22 Dec 2026).
///
/// - Local `UNUserNotificationCenter` only: no push, no network, no server.
/// - Content comes from `ParkNotificationPolicy` (no address / coordinates / place name).
/// - One fixed identifier: a newer park replaces the earlier notification instead of stacking
///   (at most one visible), and the next trip's start removes it (stale once the car moves).
/// - Never asks for permission by itself: `post` checks the current authorization and drops
///   the notification unless it is authorized / provisional. The prompt only comes from the
///   bridge (`requestAuthorization`, called by the UI in the foreground).
/// - Tapping opens the app (system default, no custom action): the home screen, never a map.
///
/// Thread-safe: `UNUserNotificationCenter` may be used from any thread; completions run on
/// its private queue. Nothing here logs content beyond fixed strings.
final class ParkNotifier: @unchecked Sendable {
  static let identifier = "app.carcrumb.park"

  private let log = os.Logger(subsystem: "app.carcrumb", category: "notification")
  private var center: UNUserNotificationCenter { .current() }

  /// Posts `content` now if notifications are authorized; otherwise does nothing.
  func post(_ content: ParkNotificationContent) {
    let center = self.center
    center.getNotificationSettings { [log] settings in
      let status = Self.name(of: settings.authorizationStatus)
      guard ParkNotificationPolicy.canPost(authorization: status) else {
        log.info("park notification skipped (authorization: \(status, privacy: .public))")
        return
      }
      let body = UNMutableNotificationContent()
      body.title = content.title
      body.body = content.body
      body.sound = .default
      body.threadIdentifier = "park"
      let request = UNNotificationRequest(identifier: Self.identifier, content: body, trigger: nil)
      center.add(request) { error in
        if error != nil { log.error("park notification failed") } else { log.info("park notification posted") }
      }
    }
  }

  /// Removes a pending or delivered park notification (next trip began, history deleted).
  func remove() {
    center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
    center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
  }

  /// "notDetermined" | "denied" | "authorized" | "provisional".
  func authorization(completion: @escaping @Sendable (String) -> Void) {
    center.getNotificationSettings { settings in
      completion(Self.name(of: settings.authorizationStatus))
    }
  }

  /// Shows the system prompt (alert + sound) if it was never shown, then resolves with the
  /// resulting status. Only call from the UI (foreground, after an explanation screen).
  func requestAuthorization(completion: @escaping @Sendable (String) -> Void) {
    let center = self.center
    center.requestAuthorization(options: [.alert, .sound]) { _, _ in
      center.getNotificationSettings { settings in
        completion(Self.name(of: settings.authorizationStatus))
      }
    }
  }

  static func name(of status: UNAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: return "notDetermined"
    case .denied: return "denied"
    case .authorized: return "authorized"
    case .provisional: return "provisional"
    // App Clip only; treated like authorized (the system delivers it).
    case .ephemeral: return "authorized"
    // Unknown future status: the conservative side, nothing is posted.
    @unknown default: return "denied"
    }
  }
}
