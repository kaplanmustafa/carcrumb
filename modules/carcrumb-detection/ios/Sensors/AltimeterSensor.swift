import CoreMotion
import Foundation

/// Barometric relative altitude for "GPS'siz park" (docs/DECISIONS.md, 21 Dec 2026): a floor
/// change after leaving the car in an indoor car park; and how far the car itself went down
/// before (`ParkElevationTracker`, only measured).
///
/// One CMAltimeter runs through the whole GPS session (`start` / `stop` with the `startGPS` /
/// `stopGPS` effects): restarting it would reset the relative altitude to 0. Every reading goes
/// to `onReading`. The reducer's `.altitude` events go to `onEvent` only while reporting, i.e. in
/// MAYBE_PARKED (`startAltimeter` / `stopAltimeter` effects, together with `PedometerSensor`).
///
/// Threading: CMAltimeter calls the handler on `callbackQueue`, a private serial
/// OperationQueue; the handler only maps the value and passes it on; both callbacks enqueue
/// onto the engine queue (FIFO with every other sensor event). All methods are called on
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
/// Each `start` begins a new `SensorSession` generation; a handler call queued by an earlier
/// session carries the old generation and is dropped, so it can never become the new
/// session's baseline.
final class AltimeterSensor: @unchecked Sendable {
  var onEvent: (@Sendable (DetectionEvent) -> Void)?
  /// Every reading (metres, time of arrival), not thinned and not recorded in the sensor trace.
  var onReading: (@Sendable (Double, Date) -> Void)?

  private let altimeter = CMAltimeter()
  private let callbackQueue: OperationQueue = {
    let q = OperationQueue()
    q.name = "carcrumb.altimeter"
    q.maxConcurrentOperationCount = 1
    return q
  }()
  private let lock = NSLock()
  private var session = SensorSession()
  /// Readings also go to the reducer (MAYBE_PARKED).
  private var reporting = false
  private var lastSent: (meters: Double, at: Date)?

  private let minChange: Double = 0.25
  private let maxInterval: TimeInterval = 15

  static var isAvailable: Bool { CMAltimeter.isRelativeAltitudeAvailable() }
  static var isAuthorized: Bool { CMAltimeter.authorizationStatus() == .authorized }

  /// GPS session begins. Idempotent: a running altimeter is never restarted.
  func start() {
    guard Self.isAvailable, Self.isAuthorized else { return }
    lock.lock(); defer { lock.unlock() }
    guard let generation = session.start() else { return }
    altimeter.startRelativeAltitudeUpdates(to: callbackQueue) { [weak self] data, error in
      guard let self, error == nil, let data else { return }
      self.deliver(data.relativeAltitude.doubleValue, at: Date(), session: generation)
    }
  }

  /// GPS session is over; ends the reporting too.
  func stop() {
    lock.lock(); defer { lock.unlock() }
    reporting = false
    lastSent = nil
    guard session.stop() else { return }
    altimeter.stopRelativeAltitudeUpdates()
  }

  /// Readings also become `.altitude` events, beginning with the next one.
  func startReporting() {
    start() // Motion access may have been granted since the GPS session began.
    lock.lock(); defer { lock.unlock() }
    guard !reporting else { return }
    reporting = true
    lastSent = nil
  }

  /// The altimeter itself keeps running until `stop`.
  func stopReporting() {
    lock.lock(); defer { lock.unlock() }
    reporting = false
    lastSent = nil
  }

  private func deliver(_ meters: Double, at now: Date, session generation: Int) {
    lock.lock()
    // A late callback after stop() (or from a previous session) must not reach the reducer as
    // a new baseline.
    guard session.accepts(generation), meters.isFinite else { lock.unlock(); return }
    let send: Bool
    if !reporting {
      send = false
    } else if let last = lastSent {
      send = abs(meters - last.meters) >= minChange || now.timeIntervalSince(last.at) >= maxInterval
    } else {
      send = true
    }
    if send { lastSent = (meters, now) }
    lock.unlock()
    onReading?(meters, now)
    if send { onEvent?(.altitude(relativeMeters: meters)) }
  }
}
