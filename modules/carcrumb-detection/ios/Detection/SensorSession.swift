import Foundation

/// Start / stop bookkeeping of CMAltimeter (GPS states) and CMPedometer (MAYBE_PARKED; see
/// Sensors/AltimeterSensor.swift, Sensors/PedometerSensor.swift). Each `start` begins a new
/// generation and each `stop` ends it; a callback carries the generation it was started with
/// and is accepted only while that generation is the running one. A reading queued by an
/// earlier session (stop → start before the callback queue drained) is therefore dropped and
/// can never become the new session's altitude baseline or step reference.
/// Pure (no CoreMotion), so `swift test` covers it; the sensors keep it behind their lock.
public struct SensorSession: Equatable, Sendable {
  public private(set) var generation = 0
  public private(set) var running = false

  public init() {}

  /// The new generation, or nil when already running (idempotent start).
  public mutating func start() -> Int? {
    guard !running else { return nil }
    running = true
    generation &+= 1
    return generation
  }

  /// true when a running session was stopped (idempotent stop).
  @discardableResult
  public mutating func stop() -> Bool {
    guard running else { return false }
    running = false
    generation &+= 1
    return true
  }

  /// A callback of `session` may reach the reducer.
  public func accepts(_ session: Int) -> Bool {
    running && session == generation
  }
}
