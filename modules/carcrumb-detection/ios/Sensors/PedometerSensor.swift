import CoreMotion
import Foundation

/// Step count as walking evidence for "GPS'siz park" (docs/DECISIONS.md, 21 Dec 2026): Core
/// Motion's `walking` report may come late or only once; CMPedometer keeps counting steps
/// while the user walks into a building. Runs only while the state is MAYBE_PARKED, started and
/// stopped by the `startAltimeter` / `stopAltimeter` effects.
///
/// Exception: `queryCount` reads past steps once, without starting updates: to judge a "Çok kısa
/// yolculuk" (28 Dec 2026) in MAYBE_DRIVING, and in DRIVING before an unlinked trip ends without
/// a park ("Yürüme bildirimi gelmezse", 2 Jan 2027).
///
/// Each update carries the cumulative step count since `from`: the walking start of the stop
/// (`startAltimeter(since:)`; Core Motion keeps step history, so steps before a late walking
/// report or a relaunch are included and every session of a stop shares the origin); only an
/// increase is sent (`.steps(count:)`); the reducer converts the new steps
/// to walking time (`DetectionConfig.stepsPerSecond`). No location data; recorded in the sensor trace as is.
///
/// Threading: CMPedometer calls the handler on a private queue; the handler only filters and
/// passes the count to `onEvent`, which enqueues onto the engine queue. `start` / `stop` are
/// called on the engine queue; state is behind `lock`. A `SensorSession` generation drops
/// updates of an earlier session (stop → start before its handler ran).
///
/// Permission: Motion & Fitness. Started only when already authorized and step counting is
/// available, so this never shows a prompt. The same condition is fed to the reducer as
/// `.pedometerAvailability` (engine): without car link a park needs steps only when it holds
/// ("Adım şartı").
final class PedometerSensor: @unchecked Sendable {
  var onEvent: (@Sendable (DetectionEvent) -> Void)?

  private let pedometer = CMPedometer()
  private let lock = NSLock()
  private var session = SensorSession()
  private var lastSent = 0

  static var isAvailable: Bool { CMPedometer.isStepCountingAvailable() }
  static var isAuthorized: Bool { CMPedometer.authorizationStatus() == .authorized }

  func start(from walkingStart: Date) {
    guard Self.isAvailable, Self.isAuthorized else { return }
    lock.lock(); defer { lock.unlock() }
    guard let generation = session.start() else { return }
    lastSent = 0
    // Never in the future (clock skew); the reducer caps step time by elapsed time.
    pedometer.startUpdates(from: min(walkingStart, Date())) { [weak self] data, error in
      guard let self, error == nil, let data else { return }
      self.deliver(data.numberOfSteps.intValue, session: generation)
    }
  }

  func stop() {
    lock.lock(); defer { lock.unlock() }
    guard session.stop() else { return }
    lastSent = 0
    pedometer.stopUpdates()
  }

  /// One-off count from the step history; independent of `start`. nil when
  /// it could not be read. `completion` runs on CMPedometer's queue.
  func queryCount(from: Date, to: Date, completion: @escaping @Sendable (Int?) -> Void) {
    guard Self.isAvailable, Self.isAuthorized else { return completion(nil) }
    pedometer.queryPedometerData(from: from, to: to) { data, _ in
      completion(data?.numberOfSteps.intValue)
    }
  }

  private func deliver(_ count: Int, session generation: Int) {
    lock.lock()
    guard session.accepts(generation), count > lastSent else { lock.unlock(); return }
    lastSent = count
    lock.unlock()
    onEvent?(.steps(count: count))
  }
}
