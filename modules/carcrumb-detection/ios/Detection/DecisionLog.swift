import Foundation

// "Karar günlüğü" (docs/DECISIONS.md, 28 Dec 2026): what the engine decided and why, for the
// "Son kararlar" page. Pure; the file is `DecisionLogFile`, the engine writes the entries.
// Nothing here is ever read by the detection.

/// Raw values equal `DecisionLogCode` in src/CarCrumbDetection.types.ts (a test compares them);
/// the meaning and the units of `value` / `limit` are documented there.
public enum DecisionLogCode: String, Codable, CaseIterable, Sendable {
  case engineStarted
  case wakeParkGeofence, wakeRestGeofence, wakeSignificantChange, wakeVisit, wakeMotion, wakeCarLink
  case drivingStarted, driveNotConfirmed, maybeParked, drivingResumed
  case tripSavedConfirmed, tripSavedUncertain
  case parkSavedHigh, parkSavedLow, parkSavedUnlinked, parkNotSaved, parkSetManually, parkElevation
  case parkSkippedTooFewSteps, parkSkippedStepsUnknown, parkSkippedShortWalk, parkSkippedNoStopPoint
  case parkSkippedInterrupted
  case shortTripRecorded
  case shortTripNoPark, shortTripMotionUnavailable, shortTripNoAnswer, shortTripNoDrive
  case shortTripDriveTooShort, shortTripDriveTooOld, shortTripDeletedTrip, shortTripNoWalking
  case shortTripTooFewSteps, shortTripWalkingPace, shortTripCarLinkConnected, shortTripNoFix, shortTripTooClose
  case restGeofenceSet, tripsRecovered, storeFailed
}

/// Time, code and at most two numbers. By design no field for text, coordinates or ids.
public struct DecisionLogEntry: Equatable, Codable, Sendable {
  public let at: Date
  public let code: DecisionLogCode
  public let value: Double?
  public let limit: Double?

  /// Numbers are rounded here, so no caller can store a finer one. The distance to the old park:
  /// down to 10 m (down, so that one below the limit never looks equal to it). The park codes
  /// need whole metres to judge an error of a few metres (31 Dec 2026): the GPS error of a saved
  /// park up (never better than it was), a correction to the nearest. The height
  /// of a park: signed, to the nearest 0.1 m. Non-finite numbers (not valid in JSON) are dropped.
  public init(at: Date, code: DecisionLogCode, value: Double? = nil, limit: Double? = nil) {
    let value = value.flatMap { $0.isFinite ? $0 : nil }
    self.at = at
    self.code = code
    switch code {
    case .shortTripTooClose: self.value = value.map { (max(0, $0) / 10).rounded(.down) * 10 }
    case .parkSavedHigh, .parkSavedLow, .parkSavedUnlinked: self.value = value.map { max(0, $0).rounded(.up) }
    case .parkSetManually: self.value = value.map { max(0, $0).rounded() }
    case .parkElevation: self.value = value.map { ($0 * 10).rounded() / 10 + 0 } // + 0: never "-0"
    default: self.value = value
    }
    self.limit = limit.flatMap { $0.isFinite ? $0 : nil }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      at: try c.decode(Date.self, forKey: .at), code: try c.decode(DecisionLogCode.self, forKey: .code),
      value: try c.decodeIfPresent(Double.self, forKey: .value), limit: try c.decodeIfPresent(Double.self, forKey: .limit))
  }
}

/// Entries in the order they were written, oldest first. The order never depends on the clock.
public struct DecisionLog: Equatable, Codable, Sendable {
  public static let maxEntries = 200
  public static let maxAge: TimeInterval = 7 * 24 * 3600

  public private(set) var entries: [DecisionLogEntry]

  public init(entries: [DecisionLogEntry] = []) {
    self.entries = entries
  }

  private struct Lossy: Decodable {
    let entry: DecisionLogEntry?
    init(from decoder: Decoder) throws { entry = try? DecisionLogEntry(from: decoder) }
  }

  /// An entry this build does not know (written by a newer one) is skipped, not the whole log.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    entries = try c.decode([Lossy].self, forKey: .entries).compactMap(\.entry)
  }

  public mutating func append(_ new: [DecisionLogEntry], now: Date) {
    entries += new
    prune(now: now)
  }

  /// At most `maxEntries`, the newest written ones, each at most `maxAge` away from `now`. Also
  /// into the future: after the clock was set back a little the entries stay, while one dated
  /// far ahead does not stay until that day comes. true: something was dropped.
  @discardableResult
  public mutating func prune(now: Date) -> Bool {
    let count = entries.count
    entries.removeAll { abs(now.timeIntervalSince($0.at)) > Self.maxAge }
    if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
    return entries.count != count
  }
}

/// State changes → entries. What the store did with a trip or a park is not decided here
/// (`StoreWriteResult.logCode`), nor is `shortTripRecorded` (the engine, once it is written or deferred).
public enum DecisionLogRules {
  /// Entries of one reduction; [] for nearly every event.
  /// - Parameters:
  ///   - leftRestGeofence: a `.geofenceExit` came from the rest geofence, not the park's.
  ///   - maxSpeed: highest known speed (m/s) of the GPS session.
  ///   - shortTrip: the gate as it was when the event was admitted.
  public static func transition(
    from old: DetectionState, to new: DetectionState, event: DetectionEvent, effects: [Effect],
    leftRestGeofence: Bool, maxSpeed: Double?, shortTrip: ShortTripGate,
    config: DetectionConfig = DetectionConfig(), now: Date
  ) -> [DecisionLogEntry] {
    switch (old, new) {
    case (.idle, .maybeDriving), (.parked, .maybeDriving):
      return wakeCode(event, leftRestGeofence: leftRestGeofence).map { [DecisionLogEntry(at: now, code: $0)] } ?? []
    case (.maybeDriving, .driving):
      return [DecisionLogEntry(at: now, code: .drivingStarted)]
    case let (.maybeDriving(_, _, departure), .idle), let (.maybeDriving(_, _, departure), .parked):
      if effects.isWholeTrip { return [] }
      return [
        shortTrip.timeoutReason(hadPark: departure != nil).logEntry(at: now, config: config),
        driveNotConfirmed(maxSpeed: maxSpeed, config: config, now: now),
      ]
    case let (.driving(trip), .idle), let (.maybeParked(trip, _, _), .idle):
      return [parkSkipped(from: old, trip: trip, event: event, config: config, now: now)]
    case (.driving, .maybeParked):
      return [DecisionLogEntry(at: now, code: .maybeParked)]
    case (.driving, .driving), (.maybeParked, .driving):
      // "Kısa durak": the next trip begins.
      if effects.isShortStopSplit { return [DecisionLogEntry(at: now, code: .drivingStarted)] }
      if case .maybeParked = old { return [DecisionLogEntry(at: now, code: .drivingResumed)] }
      return []
    default:
      return []
    }
  }

  /// Why a trip ended without a park.
  private static func parkSkipped(
    from old: DetectionState, trip: Trip, event: DetectionEvent, config: DetectionConfig, now: Date
  ) -> DecisionLogEntry {
    func tooFew(_ steps: Int) -> DecisionLogEntry {
      DecisionLogEntry(at: now, code: .parkSkippedTooFewSteps, value: Double(steps), limit: Double(config.unlinkedMinSteps))
    }
    if case .maybeParked = old, let evidence = trip.stopEvidence {
      let walked = evidence.walked(until: now, grace: config.walkingEvidenceGrace)
      if walked < config.timeoutWalkPark {
        return DecisionLogEntry(
          at: now, code: .parkSkippedShortWalk, value: walked.rounded(.down), limit: config.timeoutWalkPark)
      }
      if trip.pedometerAvailable == true, evidence.stepsSinceWalking < config.unlinkedMinSteps {
        return tooFew(evidence.stepsSinceWalking)
      }
    }
    if case let .stopSteps(_, count?) = event {
      return count < config.unlinkedMinSteps ? tooFew(count) : DecisionLogEntry(at: now, code: .parkSkippedNoStopPoint)
    }
    return DecisionLogEntry(at: now, code: trip.hadCarLink ? .parkSkippedNoStopPoint : .parkSkippedStepsUnknown)
  }

  static func wakeCode(_ event: DetectionEvent, leftRestGeofence: Bool) -> DecisionLogCode? {
    switch event {
    case .wake(.geofenceExit): return leftRestGeofence ? .wakeRestGeofence : .wakeParkGeofence
    case .wake(.significantLocationChange): return .wakeSignificantChange
    case .wake(.visit): return .wakeVisit
    case .motion: return .wakeMotion
    case .carLink: return .wakeCarLink
    default: return nil
    }
  }

  /// km/h. Rounded down: a speed just below the limit must not look like the limit.
  public static func driveNotConfirmed(maxSpeed: Double?, config: DetectionConfig = DetectionConfig(), now: Date) -> DecisionLogEntry {
    DecisionLogEntry(
      at: now, code: .driveNotConfirmed, value: maxSpeed.map { ($0 * 3.6).rounded(.down) }, limit: config.drivingSpeed * 3.6)
  }
}

extension ShortTripRejection {
  /// Measured values are rounded away from the limit they missed (59.7 s of 60 s → 59).
  public func logEntry(at: Date, config: DetectionConfig = DetectionConfig()) -> DecisionLogEntry {
    switch self {
    case .noPark: return DecisionLogEntry(at: at, code: .shortTripNoPark)
    case .motionUnavailable: return DecisionLogEntry(at: at, code: .shortTripMotionUnavailable)
    case .noAnswer: return DecisionLogEntry(at: at, code: .shortTripNoAnswer)
    case .noDrive: return DecisionLogEntry(at: at, code: .shortTripNoDrive)
    case let .driveTooShort(seconds):
      return DecisionLogEntry(
        at: at, code: .shortTripDriveTooShort, value: seconds.rounded(.down), limit: config.shortTripMinAutomotive)
    case let .driveTooOld(age):
      return DecisionLogEntry(
        at: at, code: .shortTripDriveTooOld, value: (age / 60).rounded(.up), limit: config.shortTripMaxAge / 60)
    case .deletedTrip: return DecisionLogEntry(at: at, code: .shortTripDeletedTrip)
    case .noWalking: return DecisionLogEntry(at: at, code: .shortTripNoWalking)
    case let .tooFewSteps(steps):
      return DecisionLogEntry(
        at: at, code: .shortTripTooFewSteps, value: Double(steps), limit: Double(config.unlinkedMinSteps))
    case .walkingPace: return DecisionLogEntry(at: at, code: .shortTripWalkingPace)
    case .carLinkConnected: return DecisionLogEntry(at: at, code: .shortTripCarLinkConnected)
    case .noFix: return DecisionLogEntry(at: at, code: .shortTripNoFix)
    case let .tooClose(meters):
      return DecisionLogEntry(at: at, code: .shortTripTooClose, value: meters, limit: config.shortTripMinDistance)
    }
  }
}
