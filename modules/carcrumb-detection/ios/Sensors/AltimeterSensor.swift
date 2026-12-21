import CoreMotion
import Foundation

/// Barometric relative altitude for "GPS'siz park" (docs/DECISIONS.md, 21 Dec 2026): a floor
/// change after leaving the car in an indoor car park. Runs only while the state is
/// MAYBE_PARKED (`startAltimeter` / `stopAltimeter` effects).
///
/// Threading: CMAltimeter calls the handler on `callbackQueue`, a private serial
/// OperationQueue; the handler only maps the value and passes it to `onEvent`, which enqueues
/// onto the engine queue (FIFO with every other sensor event). `start` / `stop` are called on
/// the engine queue; state is behind `lock` anyway.
///
/// Permission: relative altitude needs Motion & Fitness. Updates are started only when it is
/// already authorized, so this never shows a prompt; without it (or without a barometer) the
/// weak-GPS rule still works with walking time and the shorter timeout.
///
/// Readings are thinned before they reach the reducer (and the sensor trace): the first one
/// (the baseline) always, then only when the value moved by `minChange` or `maxInterval` passed
/// (so a level held after a floor change is read again within `maxInterval`: the reducer needs
/// two readings 10 s apart).
///
/// Each `start` begins a new generation; a handler call queued by an earlier session (stop →
/// start before the queue drained) carries the old generation and is dropped, so it can never
/// become the new session's baseline.
final class AltimeterSensor: @unchecked Sendable {
  var onEvent: (@Sendable (DetectionEvent) -> Void)?

  private let altimeter = CMAltimeter()
  private let callbackQueue: OperationQueue = {
    let q = OperationQueue()
    q.name = "carcrumb.altimeter"
    q.maxConcurrentOperationCount = 1
    return q
  }()
  private let lock = NSLock()
  private var running = false
  private var generation = 0
  private var lastSent: (meters: Double, at: Date)?

  private let minChange: Double = 0.25
  private let maxInterval: TimeInterval = 15

  static var isAvailable: Bool { CMAltimeter.isRelativeAltitudeAvailable() }
  static var isAuthorized: Bool { CMAltimeter.authorizationStatus() == .authorized }

  func start() {
    guard Self.isAvailable, Self.isAuthorized else { return }
    lock.lock(); defer { lock.unlock() }
    guard !running else { return }
    running = true
    lastSent = nil
    generation &+= 1
    let session = generation
    altimeter.startRelativeAltitudeUpdates(to: callbackQueue) { [weak self] data, error in
      guard let self, error == nil, let data else { return }
      self.deliver(data.relativeAltitude.doubleValue, at: Date(), session: session)
    }
  }

  func stop() {
    lock.lock(); defer { lock.unlock() }
    guard running else { return }
    running = false
    lastSent = nil
    generation &+= 1
    altimeter.stopRelativeAltitudeUpdates()
  }

  private func deliver(_ meters: Double, at now: Date, session: Int) {
    lock.lock()
    // A late callback after stop() (or from a previous session) must not reach the reducer as
    // a new baseline.
    guard running, session == generation, meters.isFinite else { lock.unlock(); return }
    let send: Bool
    if let last = lastSent {
      send = abs(meters - last.meters) >= minChange || now.timeIntervalSince(last.at) >= maxInterval
    } else {
      send = true
    }
    if send { lastSent = (meters, now) }
    lock.unlock()
    if send { onEvent?(.altitude(relativeMeters: meters)) }
  }
}
