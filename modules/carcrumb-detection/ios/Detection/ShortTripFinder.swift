import Foundation

/// "Çok kısa yolculuk" (docs/DECISIONS.md, 28 Dec 2026): a 1–2 min drive from a known park ends
/// before GPS shows driving speed, so MAYBE_DRIVING would give up and the old park would stay
/// current. Core Motion history plus a fix far from that park prove the drive instead.
///
/// Three pure parts, so `swift test` covers all decisions: `ShortTripFinder` judges the
/// evidence, `ShortTripGate` decides when the engine asks for it, and the reducer applies the
/// resulting `DetectionEvent.shortTrip` only to the MAYBE_DRIVING it was collected for.

/// An accepted drive. Contains a location: never logged.
public struct ShortTripEvidence: Equatable, Codable, Sendable {
  /// `since` of the MAYBE_DRIVING it belongs to. The reducer drops it in any other one.
  public var session: Date
  public var startedAt: Date
  public var endedAt: Date
  /// First good fix after the drive ended.
  public var park: LocationSample
  /// The car link was connected at some point of this MAYBE_DRIVING.
  public var hadCarLink: Bool

  public init(session: Date, startedAt: Date, endedAt: Date, park: LocationSample, hadCarLink: Bool) {
    self.session = session
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.park = park
    self.hadCarLink = hadCarLink
  }
}

public enum ShortTripFinder {
  public struct Drive: Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// Walking / running (not low confidence) reported after the end.
    public var walkedAfter: Bool

    public init(start: Date, end: Date, walkedAfter: Bool) {
      self.start = start
      self.end = end
      self.walkedAfter = walkedAfter
    }
  }

  /// The latest drive in the history, or nil: still going on, too short, too long ago.
  /// - Parameter after: the later of the last park and the last trip's end. An automotive entry
  ///   that began before it belongs to that trip and is not used, not even partly.
  public static func drive(
    in history: [MotionHistoryEntry], after: Date, now: Date, config: DetectionConfig = DetectionConfig()
  ) -> Drive? {
    let entries = history.filter { $0.start < now }.sorted { $0.start < $1.start }
    guard let last = entries.lastIndex(where: { $0.activity == .automotive }), last + 1 < entries.count else { return nil }
    let end = entries[last + 1].start
    guard now.timeIntervalSince(end) <= config.shortTripMaxAge else { return nil }

    // Backwards over the automotive entries of the same drive (traffic lights in between).
    var start = end
    var confident: TimeInterval = 0
    for i in stride(from: last, through: 0, by: -1) where entries[i].activity == .automotive {
      let entryEnd = entries[i + 1].start
      guard entries[i].start >= after,
            start.timeIntervalSince(entryEnd) <= MissedTripFinder.maxInterruption else { break }
      let duration = entryEnd.timeIntervalSince(entries[i].start)
      // Phone switched off meanwhile: the entry says nothing (see MissedTripFinder).
      guard duration <= MissedTripFinder.maxEntryDuration else { return nil }
      if !entries[i].lowConfidence { confident += duration }
      start = entries[i].start
    }
    guard confident >= config.shortTripMinAutomotive else { return nil }
    let walked = entries[(last + 1)...].contains {
      ($0.activity == .walking || $0.activity == .running) && !$0.lowConfidence
    }
    return Drive(start: start, end: end, walkedAfter: walked)
  }

  /// The second proof (a good fix clearly away from the old park) and the park rules. nil: do
  /// not record.
  /// - Parameters:
  ///   - fixes: fixes of this MAYBE_DRIVING, oldest first.
  ///   - steps: pedometer steps since `drive.end`; nil: the pedometer cannot be used, so the
  ///     "Adım şartı" is skipped. A failed count is 0.
  ///   - timedOut: decided at the MAYBE_DRIVING timeout, not at a walking report.
  public static func evidence(
    drive: Drive, session: Date, departure: ParkPoint, fixes: [LocationSample], hadCarLink: Bool,
    steps: Int?, timedOut: Bool, config: DetectionConfig = DetectionConfig()
  ) -> ShortTripEvidence? {
    if hadCarLink {
      // A lost car link ends a trip without walking only at a timeout (like Karar B).
      guard drive.walkedAfter || timedOut else { return nil }
    } else {
      // "Bağlantısız park" + "Adım şartı": otherwise the user may still sit in the vehicle.
      guard drive.walkedAfter else { return nil }
      if let steps, steps < config.unlinkedMinSteps { return nil }
    }
    let usable = fixes.filter {
      $0.accuracy >= 0 && $0.accuracy <= config.goodAccuracy && $0.speed <= config.maxWalkingSpeed
        && $0.timestamp >= drive.end
    }
    guard let park = usable.min(by: { $0.timestamp < $1.timestamp }),
          let latest = usable.max(by: { $0.timestamp < $1.timestamp }),
          park.timestamp.timeIntervalSince(drive.end) <= config.shortTripMaxFixDelay,
          isAway(park, from: departure, config: config), isAway(latest, from: departure, config: config)
    else { return nil }
    return ShortTripEvidence(
      session: session, startedAt: drive.start, endedAt: drive.end, park: park, hadCarLink: hadCarLink)
  }

  private static func isAway(_ fix: LocationSample, from park: ParkPoint, config: DetectionConfig) -> Bool {
    fix.distance(to: park.location) - max(fix.accuracy, 0) - max(park.location.accuracy, 0) >= config.shortTripMinDistance
  }
}

/// When the engine queries the motion history during a MAYBE_DRIVING that began at a park, and
/// how long the timeout waits for the answer. The reducer does not know about the wait: the
/// engine withholds events meanwhile. They would only have triggered the timeout, and since
/// they are not recorded either, a trace still replays exactly.
public struct ShortTripGate: Sendable {
  public enum Step: Equatable, Sendable {
    case reduce
    /// Reduce, then query (walking was reported).
    case reduceAndQuery
    /// The timeout is due: do not reduce, the answer is awaited.
    case hold
    case holdAndQuery
  }

  public static let maxFixes = 600

  /// Good fixes of this MAYBE_DRIVING. Memory only; never logged.
  public private(set) var fixes: [LocationSample] = []
  public private(set) var linkSeen = false
  /// Identifies the running query; the answer to any other one is dropped.
  public private(set) var generation = 0
  private var session: Date?
  private var walkingSeen = false
  private var queryStartedAt: Date?
  private var heldSince: Date?
  private var timeoutAnswered = false

  public init() {}

  /// The MAYBE_DRIVING timeout is waiting for an answer.
  public var isHolding: Bool { heldSince != nil }

  /// Call for every event before it is reduced; `state` is the state before it.
  /// - Parameter motionAvailable: Core Motion history can be read. false: the rule is off.
  public mutating func admit(
    _ event: DetectionEvent, state: DetectionState, now: Date, motionAvailable: Bool,
    config: DetectionConfig = DetectionConfig()
  ) -> Step {
    guard case let .maybeDriving(since, carLink, departure) = state, departure != nil else {
      if session != nil { reset() }
      return .reduce
    }
    if session != since {
      reset()
      session = since
    }
    if carLink { linkSeen = true }
    var walkingReport = false
    switch event {
    case .carLink(connected: true):
      linkSeen = true
      return .reduce
    case .carLink, .shortTrip:
      return .reduce
    case let .location(sample):
      if sample.speed >= config.drivingSpeed { return .reduce } // a normal trip begins
      if sample.accuracy >= 0, sample.accuracy <= config.goodAccuracy {
        fixes.append(sample)
        if fixes.count > Self.maxFixes { fixes.removeFirst() }
      }
    case let .motion(activity, _):
      walkingReport = activity == .walking || activity == .running
      if walkingReport { walkingSeen = true }
      if activity == .automotive { walkingSeen = false } // driving (again)
    default:
      break
    }
    guard motionAvailable else { return .reduce }

    if now.timeIntervalSince(since) >= config.maybeDrivingTimeout {
      if timeoutAnswered { return .reduce }
      guard let held = heldSince else {
        heldSince = now
        return .holdAndQuery
      }
      // abs: the clock may be set back meanwhile; GPS must not stay on for it.
      return abs(now.timeIntervalSince(held)) >= config.shortTripQueryTimeout ? .reduce : .hold
    }
    // Ticks repeat the question: history and steps lag behind the walking report.
    guard walkingSeen, walkingReport || event == .tick else { return .reduce }
    if let started = queryStartedAt, abs(now.timeIntervalSince(started)) < config.shortTripQueryTimeout { return .reduce }
    return .reduceAndQuery
  }

  /// A query starts; its answer must carry the returned generation.
  public mutating func beginQuery(now: Date) -> Int {
    generation += 1
    queryStartedAt = now
    return generation
  }

  /// The query with this generation is still the one waited for.
  public func isCurrent(_ generation: Int) -> Bool {
    queryStartedAt != nil && generation == self.generation
  }

  /// The answer (with or without evidence) arrived. false: stale, ignore it.
  public mutating func answer(_ generation: Int) -> Bool {
    guard isCurrent(generation) else { return false }
    queryStartedAt = nil
    if isHolding { timeoutAnswered = true }
    return true
  }

  /// A park or trip was edited or deleted: an answer in flight is stale; ask again if needed.
  public mutating func invalidateQuery() {
    generation += 1
    queryStartedAt = nil
    heldSince = nil
    timeoutAnswered = false
  }

  public mutating func reset() {
    let next = generation + 1
    self = ShortTripGate()
    generation = next
  }
}
