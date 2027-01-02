import Foundation

// Pure value types for the detection state machine.
// No CoreLocation / CoreMotion imports here on purpose: the reducer must stay
// deterministic and replayable from recorded sensor traces (fixtures/traces).

/// A location sample. Raw coordinates must never be logged or sent over the network.
public struct LocationSample: Equatable, Codable, Sendable {
  public var latitude: Double
  public var longitude: Double
  /// Horizontal accuracy in metres (lower is better). Negative = invalid.
  public var accuracy: Double
  /// Speed in m/s. Negative = unknown.
  public var speed: Double
  public var timestamp: Date

  public init(latitude: Double, longitude: Double, accuracy: Double, speed: Double, timestamp: Date) {
    self.latitude = latitude
    self.longitude = longitude
    self.accuracy = accuracy
    self.speed = speed
    self.timestamp = timestamp
  }

  /// Great-circle distance in metres (haversine). Good enough for tens of metres.
  public func distance(to other: LocationSample) -> Double {
    let r = 6_371_000.0
    let dLat = (other.latitude - latitude) * .pi / 180
    let dLon = (other.longitude - longitude) * .pi / 180
    let a = sin(dLat / 2) * sin(dLat / 2)
      + cos(latitude * .pi / 180) * cos(other.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
    return 2 * r * atan2(sqrt(a), sqrt(1 - a))
  }
}

public enum MotionActivity: String, Codable, Sendable {
  case automotive, walking, running, cycling, stationary, unknown
}

public enum WakeSource: String, Codable, Sendable {
  case significantLocationChange, visit, geofenceExit, appLaunch
}

public enum Confidence: String, Codable, Sendable {
  case low, high
}

public enum TripStatus: String, Codable, Sendable {
  /// Confirmed with a car signal (CarPlay / `.carAudio` / known car Bluetooth port).
  case confirmed
  /// No car link during the trip (bus, taxi, someone else's car). Out of statistics until the
  /// user confirms it. Writes a park only on a park confirmation (walking + distance), and
  /// then only a LOW one, whose geofence is a wake source only ("Bağlantısız park", 22 Dec 2026).
  case uncertain
}

/// Tunables. Defaults are provisional; field data decides the final values (DECISIONS.md, open questions).
public struct DetectionConfig: Equatable, Sendable {
  /// Speed that confirms driving (m/s). ~18 km/h.
  public var drivingSpeed: Double = 5.0
  /// How long MAYBE_DRIVING may wait for confirmation before falling back to IDLE.
  public var maybeDrivingTimeout: TimeInterval = 5 * 60
  /// Walking distance from the stop point that confirms parking (30–50 m band). Compared
  /// against `distance - sample accuracy` (DECISIONS.md, "Park onayı").
  public var parkConfirmDistance: Double = 40
  /// Upper bound of walking speed (m/s) for a sample to count as "walked away". Above it the
  /// phone is probably still in a slowly moving car.
  public var maxWalkingSpeed: Double = 2.5
  /// Ring buffer length used to pick the park point.
  public var bufferWindow: TimeInterval = 60
  /// Geofence radius around the park point; next trip's wake-up trigger.
  public var geofenceRadius: Double = 150
  /// Accuracy (m) at or below which a park point can be high confidence.
  public var goodAccuracy: Double = 20
  /// A fix at vehicle speed with worse accuracy is movement only if another fix at vehicle
  /// speed was taken at most this long before it, with no good standstill in between (2 Jan 2027: one noisy fix indoors is no drive).
  public var noisyMovementWindow: TimeInterval = 10
  /// GPS speed (m/s) at or below which a fix counts as "car standing still". A park point is
  /// high confidence only if it is such a fix with good accuracy, i.e. taken after the car
  /// stopped (DECISIONS "Park noktası": order of events, not age, decides confidence).
  public var stoppedSpeed: Double = 0.5
  /// Karar A: MAYBE_PARKED without confirmation for this long (from the walking start) ends
  /// the trip: low-confidence park with car link, `uncertain` without. If the car link is
  /// still connected at that point, no park: the trip returns to DRIVING.
  public var maybeParkedTimeout: TimeInterval = 10 * 60
  /// Karar B: DRIVING without movement for this long AND without a connected car link ends
  /// the trip at the stop point (phone left in the car).
  public var drivingStationaryTimeout: TimeInterval = 15 * 60
  /// Absolute cap: DRIVING without movement for this long ends the trip even with the car
  /// link still connected (engine idling / CarPlay left on). Same closing as Karar B:
  /// low park at the stop point with car link, `uncertain` without; end = when the car stopped.
  /// Movement evidence is GPS speed > `maxWalkingSpeed` only (DECISIONS "Park noktası").
  public var drivingHardStationaryTimeout: TimeInterval = 60 * 60
  /// "GPS'siz park" (21 Dec 2026): while GPS is weak in MAYBE_PARKED (see `weakGpsWindow`),
  /// this much cumulative walking / running since the walking start confirms the park (low).
  public var weakGpsWalkConfirm: TimeInterval = 30
  /// "GPS'siz park" sliding window: GPS is weak when no fix with accuracy <= `goodAccuracy`
  /// and a known speed was taken within this long, and there is positive evidence of poor GPS
  /// (`StopEvidence.isGPSWeak`).
  public var weakGpsWindow: TimeInterval = 30
  /// Safety net ("GPS'siz park", 21 Dec 2026): an unlinked trip whose MAYBE_PARKED timeout is
  /// reached with at least this much cumulative walking since the walking start writes a LOW
  /// "Olası park" (uncertain trip, wake-only geofence) instead of no park.
  public var timeoutWalkPark: TimeInterval = 60
  /// CMPedometer steps → walking time ("GPS'siz park"): Δsteps / this, capped by the time since
  /// the previous step update, so a late or bunched update never adds phantom time.
  public var stepsPerSecond: Double = 1.8
  /// "Adım şartı" (21 Dec 2026): a trip without car link confirms a park (distance rule,
  /// weak-GPS evidence, short stop, timeout safety net) only after at least this many pedometer
  /// steps since MAYBE_PARKED started, when the pedometer is available and authorized
  /// (`Trip.pedometerAvailable == true`). A user sitting in a car (jam, tunnel, drive-through,
  /// bus) whose phone falsely reports walking takes no steps.
  public var unlinkedMinSteps: Int = 10
  /// "Yürüme bildirimi gelmezse": longest wait in DRIVING for the step history of the stop before
  /// an unlinked trip ends without a park.
  public var stopStepsTimeout: TimeInterval = 30
  /// "Yürüme bildirimi gelmezse": a fix taken up to this long after the car stopped is still the
  /// car (about `parkConfirmDistance` of walking).
  public var stopFixMaxDelay: TimeInterval = 30
  /// "GPS'siz park": relative altitude change (CMAltimeter, metres) since the first reading in
  /// MAYBE_PARKED that counts as a floor change and confirms the park (low) while GPS is weak.
  public var floorChangeMeters: Double = 2.5
  /// "GPS'siz park": the floor change must persist: at least two readings at least
  /// `floorChangeMeters` from the baseline spanning this long (a single pressure spike, e.g. a
  /// door or the car park ventilation, does not count).
  public var floorChangeMinDuration: TimeInterval = 10
  /// "GPS'siz park": an open walking run counts at most this long past its latest walking
  /// evidence (walking / running report, good fix at walking speed). Pedometer steps never
  /// add grace (`stepsPerSecond`).
  public var walkingEvidenceGrace: TimeInterval = 10
  /// "GPS'siz park": `maybeParkedTimeout` while GPS is weak.
  public var maybeParkedTimeoutWeakGps: TimeInterval = 5 * 60
  /// "Kısa durak" (21 Dec 2026): a stop (walking start → the car moving again) at least this
  /// long, with at least `shortStopWalk` cumulative walking, ends the trip and starts a new one.
  public var shortStopMin: TimeInterval = 3 * 60
  /// "Kısa durak": cumulative walking / running needed during the stop.
  public var shortStopWalk: TimeInterval = 60
  /// "Başlangıç noktası" (22 Dec 2026): a trip begun from a resting state with a known park
  /// (PARKED, through MAYBE_DRIVING) starts its route at that park when the fix that confirmed
  /// driving is within this distance (m) of a HIGH-confidence park (automatic high or manual).
  /// The wake (geofence ~150 m, significant change ~500 m+) and the GPS warm-up otherwise cut
  /// off the first part of the drive. Farther away the park is not plausibly the departure
  /// point (car moved by someone else, a missed trip): no straight line is drawn.
  public var startPointMaxDistance: Double = 3_000
  /// Same for a LOW-confidence park ("Olası park", timeout parks): the park may not be where
  /// the car was (bus, taxi, wrong spot), so it is used only when the confirming fix is this
  /// close. 1 km (22 Dec 2026, was 300 m): the 150 m wake geofence, the late exit event and the
  /// GPS warm-up put the first confirming fix 300–600 m from the park in the field.
  public var startPointMaxDistanceLowPark: Double = 1_000
  /// The confirming fix needs a valid accuracy at most this large (m) to judge the distance.
  public var startPointMaxFixAccuracy: Double = 100
  /// When the confirming fix cannot judge the distance (accuracy invalid or above
  /// `startPointMaxFixAccuracy`, typical right after the GPS warm-up), the departure stays
  /// pending (`Trip.pendingDeparture`) and the first fix with a usable accuracy within this long
  /// (s) after the driving confirmation decides instead (`Effect.setTripStartPoint`).
  public var startPointPendingWindow: TimeInterval = 120
  /// "Çok kısa yolculuk" (28 Dec 2026, `ShortTripFinder`): medium / high confidence automotive
  /// time needed since the last park and trip.
  public var shortTripMinAutomotive: TimeInterval = 60
  /// "Çok kısa yolculuk": this much confident walking / running / cycling between two automotive
  /// pieces separates them, so scattered false pieces on a walk or a bike ride do not add up.
  public var shortTripMaxPedestrianGap: TimeInterval = 30
  /// "Çok kısa yolculuk": at this many steps per second during the "drive" the user walked
  /// (walking is ~1.8). Lower values stay possible in a real drive: Core Motion reports its end
  /// late, so the first steps after getting out fall inside.
  public var shortTripMaxStepRate: Double = 1.0
  /// "Çok kısa yolculuk": distance (m) from the departure park, both accuracies subtracted.
  public var shortTripMinDistance: Double = 250
  /// "Çok kısa yolculuk": the drive ended at most this long ago.
  public var shortTripMaxAge: TimeInterval = 10 * 60
  /// "Çok kısa yolculuk": the park fix was taken at most this long after the drive ended; a
  /// later one is where the user walked to, not where the car is.
  public var shortTripMaxFixDelay: TimeInterval = 3 * 60
  /// "Çok kısa yolculuk": longest wait of the MAYBE_DRIVING timeout for the motion history.
  public var shortTripQueryTimeout: TimeInterval = 10

  public init() {}
}

public struct Trip: Equatable, Sendable {
  public var startedAt: Date
  /// Car link seen at any time during the trip (decides confirmed vs. uncertain).
  public var hadCarLink: Bool
  /// Last `bufferWindow` seconds of location samples, oldest first.
  public var buffer: [LocationSample]
  /// Current car link level (not only "ever seen"). Park confirmation is blocked while it is
  /// connected; its loss is required for the DRIVING stationary timeout.
  public var carLinkConnected: Bool
  /// Last GPS fix at vehicle speed (> `maxWalkingSpeed`, slow traffic included). The only
  /// movement evidence: walking speed and Core Motion `automotive` alone do not count
  /// (idling engine vibration). Driving confirmation separately needs `drivingSpeed`.
  public var lastMovingAt: Date
  /// Reducer time of the first fix at or below walking speed after `lastMovingAt` (the car
  /// came to a stop). nil while moving. Stationary timeouts count from
  /// `stoppedAt ?? lastMovingAt`, and a trip closed by them ends at that time.
  public var stoppedAt: Date?
  /// Stop point. While moving / until a standstill fix is accepted: the LATEST good fix at
  /// vehicle speed (provisional). Then the first good standstill fix (speed <= `stoppedSpeed`)
  /// that lies within `parkConfirmDistance` of `lastApproachFix`. Never a walking-speed fix.
  public var lastStopFix: LocationSample?
  /// Latest fix that was not a standstill fix (vehicle or slow approach speed, or unknown
  /// speed). A standstill fix far from it is not the car (e.g. phone on a desk after the GPS
  /// was lost in a car park, no motion permission) and is never accepted as the stop point.
  public var lastApproachFix: LocationSample?
  /// Latest activity reported by Core Motion during the trip (nil = none yet).
  public var lastActivity: MotionActivity?
  /// Newest good-accuracy fix taken while the vehicle moved (speed > `maxWalkingSpeed`) that
  /// already fell out of `buffer`. Never advances to fixes taken at standstill / walking speed.
  public var anchor: LocationSample?
  /// MAYBE_PARKED bookkeeping (walking time, GPS quality, altitude) for "GPS'siz park" and
  /// "Kısa durak". Set when MAYBE_PARKED is entered, nil in DRIVING.
  public var stopEvidence: StopEvidence?
  /// A stop that already qualified as a short stop ("Kısa durak") when Core Motion reported
  /// `automotive` and the state went back to DRIVING; the next fix at `drivingSpeed` splits
  /// the trip there. Kept through later walking reports (user went back for something); cleared
  /// by that split or by the trip's end.
  public var pendingStop: PendingStop?
  /// Latest location signal level from the sensor (`.locationSignal`): true while liveUpdates
  /// reports "location unavailable" / "accuracy limited". Seeds `StopEvidence.gpsTroubleSinceWalking`.
  public var gpsDegraded: Bool
  /// Set when MAYBE_PARKED went back to DRIVING without a good fix at vehicle speed (Core Motion
  /// `automotive`, a noisy fast fix, the timeout with the link connected): fixes taken at or
  /// after this time may be walking fixes, so they are never park / stop candidates and never
  /// the stop point until a good fix at vehicle speed proves the car moves again.
  public var candidateExcludedSince: Date?
  /// CMPedometer available and authorized (engine-fed `.pedometerAvailability`). nil = unknown
  /// (older state, not fed yet): the "Adım şartı" is skipped, as when false.
  public var pedometerAvailable: Bool?
  /// "Başlangıç noktası": the departure park whose distance the confirming fix could not judge
  /// (poor accuracy). Decided by the first usable fix until `until`, then dropped. Never set
  /// for a short-stop split. Contains the park's coordinates (never in a trace restore).
  public var pendingDeparture: PendingDeparture?
  /// The step history was asked for (`.queryStopSteps`) and the trip waits for `.stopSteps`.
  /// Not persisted: the answer would reach another process, so a resumed trip asks again.
  public var stopStepsQuery: StopStepsQuery? = nil

  public init(
    startedAt: Date,
    hadCarLink: Bool,
    buffer: [LocationSample] = [],
    carLinkConnected: Bool? = nil,
    lastMovingAt: Date? = nil,
    stoppedAt: Date? = nil,
    lastStopFix: LocationSample? = nil,
    lastApproachFix: LocationSample? = nil,
    lastActivity: MotionActivity? = nil,
    anchor: LocationSample? = nil,
    stopEvidence: StopEvidence? = nil,
    pendingStop: PendingStop? = nil,
    gpsDegraded: Bool = false,
    candidateExcludedSince: Date? = nil,
    pedometerAvailable: Bool? = nil,
    pendingDeparture: PendingDeparture? = nil
  ) {
    self.startedAt = startedAt
    self.hadCarLink = hadCarLink
    self.buffer = buffer
    self.carLinkConnected = carLinkConnected ?? hadCarLink
    self.lastMovingAt = lastMovingAt ?? startedAt
    self.stoppedAt = stoppedAt
    self.lastStopFix = lastStopFix
    self.lastApproachFix = lastApproachFix
    self.lastActivity = lastActivity
    self.anchor = anchor
    self.stopEvidence = stopEvidence
    self.pendingStop = pendingStop
    self.gpsDegraded = gpsDegraded
    self.candidateExcludedSince = candidateExcludedSince
    self.pedometerAvailable = pedometerAvailable
    self.pendingDeparture = pendingDeparture
  }

  /// Start of the current standstill for the stationary timeouts; also the trip end they write.
  public var stationarySince: Date { stoppedAt ?? lastMovingAt }
}

extension Trip: Codable {
  private enum CodingKeys: String, CodingKey {
    case startedAt, hadCarLink, buffer, carLinkConnected, lastMovingAt, stoppedAt, lastStopFix, lastApproachFix, lastActivity, anchor
    case stopEvidence, pendingStop, gpsDegraded, candidateExcludedSince, pedometerAvailable, pendingDeparture
  }

  /// Fields added after the first version are optional on decode, so a `state.json` written
  /// by an older build still restores.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let startedAt = try c.decode(Date.self, forKey: .startedAt)
    let buffer = try c.decodeIfPresent([LocationSample].self, forKey: .buffer) ?? []
    self.init(
      startedAt: startedAt,
      hadCarLink: try c.decode(Bool.self, forKey: .hadCarLink),
      buffer: buffer,
      carLinkConnected: try c.decodeIfPresent(Bool.self, forKey: .carLinkConnected),
      lastMovingAt: try c.decodeIfPresent(Date.self, forKey: .lastMovingAt) ?? buffer.last?.timestamp,
      stoppedAt: try c.decodeIfPresent(Date.self, forKey: .stoppedAt),
      lastStopFix: try c.decodeIfPresent(LocationSample.self, forKey: .lastStopFix),
      lastApproachFix: try c.decodeIfPresent(LocationSample.self, forKey: .lastApproachFix),
      lastActivity: try c.decodeIfPresent(MotionActivity.self, forKey: .lastActivity),
      anchor: try c.decodeIfPresent(LocationSample.self, forKey: .anchor),
      stopEvidence: try c.decodeIfPresent(StopEvidence.self, forKey: .stopEvidence),
      pendingStop: try c.decodeIfPresent(PendingStop.self, forKey: .pendingStop),
      gpsDegraded: try c.decodeIfPresent(Bool.self, forKey: .gpsDegraded) ?? false,
      candidateExcludedSince: try c.decodeIfPresent(Date.self, forKey: .candidateExcludedSince),
      pedometerAvailable: try c.decodeIfPresent(Bool.self, forKey: .pedometerAvailable),
      pendingDeparture: try c.decodeIfPresent(PendingDeparture.self, forKey: .pendingDeparture))
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(startedAt, forKey: .startedAt)
    try c.encode(hadCarLink, forKey: .hadCarLink)
    try c.encode(buffer, forKey: .buffer)
    try c.encode(carLinkConnected, forKey: .carLinkConnected)
    try c.encode(lastMovingAt, forKey: .lastMovingAt)
    try c.encodeIfPresent(stoppedAt, forKey: .stoppedAt)
    try c.encodeIfPresent(lastStopFix, forKey: .lastStopFix)
    try c.encodeIfPresent(lastApproachFix, forKey: .lastApproachFix)
    try c.encodeIfPresent(lastActivity, forKey: .lastActivity)
    try c.encodeIfPresent(anchor, forKey: .anchor)
    try c.encodeIfPresent(stopEvidence, forKey: .stopEvidence)
    try c.encodeIfPresent(pendingStop, forKey: .pendingStop)
    try c.encode(gpsDegraded, forKey: .gpsDegraded)
    try c.encodeIfPresent(candidateExcludedSince, forKey: .candidateExcludedSince)
    try c.encodeIfPresent(pedometerAvailable, forKey: .pedometerAvailable)
    try c.encodeIfPresent(pendingDeparture, forKey: .pendingDeparture)
  }
}

/// An open `.queryStopSteps`. It is over once the car moved (`since` no longer `lastMovingAt`).
public struct StopStepsQuery: Equatable, Sendable {
  public var since: Date
  public var askedAt: Date

  public init(since: Date, askedAt: Date) {
    self.since = since
    self.askedAt = askedAt
  }
}

/// "Başlangıç noktası" (22 Dec 2026): a departure park waiting for a fix that can judge its
/// distance (see `DetectionConfig.startPointPendingWindow`).
public struct PendingDeparture: Equatable, Codable, Sendable {
  public var park: ParkPoint
  /// Last reducer time at which a fix may still decide it (driving confirmation + the window).
  public var until: Date

  public init(park: ParkPoint, until: Date) {
    self.park = park
    self.until = until
  }
}

/// What MAYBE_PARKED has seen since the walking start (docs/DECISIONS.md "GPS'siz park",
/// "Kısa durak"). No coordinates; relative altitude and step counts only.
public struct StopEvidence: Equatable, Sendable {
  /// Walking / running time of runs that already ended (seconds).
  public var walkedBefore: TimeInterval
  /// Start of the walking / running run in progress; nil when the last activity was not walking.
  public var walkingRunSince: Date?
  /// Latest evidence that the user is still walking (a walking / running report, a GOOD fix at
  /// walking speed). An open run counts at most `walkingEvidenceGrace` past this, so a run
  /// whose end Core Motion never reported does not grow forever.
  public var lastWalkingEvidenceAt: Date?
  /// End of the open run proven by pedometer steps (no grace added): previous step update (or
  /// the run start) + the walking time of the new steps (`stepsPerSecond`), never later than
  /// the update itself. nil when no run is open or no steps arrived during it.
  public var runStepEnd: Date?
  /// Walking time from pedometer steps taken while no Core Motion run was open: Δsteps /
  /// `stepsPerSecond`, each update capped by the wall-clock gap since the previous one.
  public var stepWalked: TimeInterval
  /// Time of the latest pedometer update of the current session (nil: none yet / restored).
  public var lastStepAt: Date?
  /// Timestamp of the latest fix with accuracy in [0, `goodAccuracy`] and a known speed (>= 0)
  /// (also from before the walking start, seeded from the buffer). "GPS zayıf" needs none
  /// within `weakGpsWindow` (sliding window, 21 Dec 2026).
  public var lastGoodFixAt: Date?
  /// Latest positive evidence of poor GPS: a fix with poor accuracy or unknown speed, or a
  /// `locationSignal(degraded: true)`. Counts only if it is not older than `lastGoodFixAt`.
  /// Mere absence of fixes (liveUpdates paused while stationary) is never evidence.
  public var lastTroubleAt: Date?
  /// Restored from an older build without evidence: GPS is assumed good for this stop (no
  /// weak-GPS park, normal timeout).
  public var gpsAssumedGood: Bool
  /// First CMAltimeter reading after `startAltimeter` (relative metres, any value). The altimeter
  /// restarts from 0 in a new process, so a restore clears it.
  public var altitudeBaseline: Double?
  /// Largest |altitude - baseline| seen (metres).
  public var maxAltitudeChange: Double
  /// First reading of the current run of readings at least `floorChangeMeters` from the
  /// baseline, all taken while GPS was weak.
  public var floorChangeSince: Date?
  /// A floor change persisted while GPS was weak (readings ≥ `floorChangeMeters` spanning ≥
  /// `floorChangeMinDuration`).
  public var floorChanged: Bool
  /// The car link was not connected at some point since the walking start (also: never had
  /// one). A stop with the link connected the whole time is never split ("Kısa durak").
  public var linkDroppedSinceWalking: Bool
  /// Latest (highest) CMPedometer step count. Every pedometer session of a stop counts from the
  /// walking start (`startAltimeter(since:)`), also after a relaunch, so the reference is kept
  /// across a restore and a lower count (late / stale update) is ignored.
  public var lastStepCount: Int?
  /// Pedometer steps counted since the walking start (MAYBE_PARKED start). "Adım şartı".
  public var stepsSinceWalking: Int

  public init(
    walkedBefore: TimeInterval = 0,
    walkingRunSince: Date? = nil,
    lastWalkingEvidenceAt: Date? = nil,
    runStepEnd: Date? = nil,
    stepWalked: TimeInterval = 0,
    lastStepAt: Date? = nil,
    lastGoodFixAt: Date? = nil,
    lastTroubleAt: Date? = nil,
    gpsAssumedGood: Bool = false,
    altitudeBaseline: Double? = nil,
    maxAltitudeChange: Double = 0,
    floorChangeSince: Date? = nil,
    floorChanged: Bool = false,
    linkDroppedSinceWalking: Bool = false,
    lastStepCount: Int? = nil,
    stepsSinceWalking: Int = 0
  ) {
    self.walkedBefore = walkedBefore
    self.walkingRunSince = walkingRunSince
    self.lastWalkingEvidenceAt = lastWalkingEvidenceAt
    self.runStepEnd = runStepEnd
    self.stepWalked = stepWalked
    self.lastStepAt = lastStepAt
    self.lastGoodFixAt = lastGoodFixAt
    self.lastTroubleAt = lastTroubleAt
    self.gpsAssumedGood = gpsAssumedGood
    self.altitudeBaseline = altitudeBaseline
    self.maxAltitudeChange = maxAltitudeChange
    self.floorChangeSince = floorChangeSince
    self.floorChanged = floorChanged
    self.linkDroppedSinceWalking = linkDroppedSinceWalking
    self.lastStepCount = lastStepCount
    self.stepsSinceWalking = stepsSinceWalking
  }

  /// "GPS zayıf" at `now` (sliding window): no good fix within `window`, AND positive evidence
  /// of poor GPS (the location signal is degraded now, or a poor fix / degraded report not
  /// older than the last good fix).
  public func isGPSWeak(at now: Date, window: TimeInterval, signalDegraded: Bool) -> Bool {
    if gpsAssumedGood { return false }
    if let good = lastGoodFixAt, now.timeIntervalSince(good) < window { return false }
    if signalDegraded { return true }
    guard let trouble = lastTroubleAt else { return false }
    return lastGoodFixAt.map { trouble >= $0 } ?? true
  }

  /// Cumulative walking / running up to `now`: finished runs, step time outside runs, and the
  /// run in progress up to `now`, but at most `grace` past its latest report / fix evidence or
  /// up to its step-proven end (`runStepEnd`, no grace), whichever is later.
  public func walked(until now: Date, grace: TimeInterval) -> TimeInterval {
    let closed = walkedBefore + stepWalked
    guard let run = walkingRunSince else { return closed }
    let evidence = max(run, lastWalkingEvidenceAt ?? run).addingTimeInterval(grace)
    let end = min(now, max(evidence, runStepEnd ?? run))
    return closed + max(0, end.timeIntervalSince(run))
  }
}

extension StopEvidence: Codable {
  private enum CodingKeys: String, CodingKey {
    case walkedBefore, walkingRunSince, lastWalkingEvidenceAt, runStepEnd, stepWalked, lastStepAt, lastGoodFixAt, lastTroubleAt, gpsAssumedGood
    case altitudeBaseline, maxAltitudeChange, floorChangeSince, floorChanged, linkDroppedSinceWalking, lastStepCount, stepsSinceWalking
    // Written by an earlier build of this branch (sticky flags); read only.
    case goodFixSinceWalking, gpsTroubleSinceWalking
  }

  /// Every field optional on decode, so later additions keep old `state.json` files readable.
  /// Missing values take the conservative side (no park, no split). The sticky
  /// `goodFixSinceWalking` of an earlier build maps to `gpsAssumedGood`.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let legacyGood = try c.decodeIfPresent(Bool.self, forKey: .goodFixSinceWalking) ?? false
    let legacyTrouble = try c.decodeIfPresent(Bool.self, forKey: .gpsTroubleSinceWalking) ?? false
    self.init(
      walkedBefore: try c.decodeIfPresent(TimeInterval.self, forKey: .walkedBefore) ?? 0,
      walkingRunSince: try c.decodeIfPresent(Date.self, forKey: .walkingRunSince),
      lastWalkingEvidenceAt: try c.decodeIfPresent(Date.self, forKey: .lastWalkingEvidenceAt),
      runStepEnd: try c.decodeIfPresent(Date.self, forKey: .runStepEnd),
      stepWalked: try c.decodeIfPresent(TimeInterval.self, forKey: .stepWalked) ?? 0,
      lastStepAt: try c.decodeIfPresent(Date.self, forKey: .lastStepAt),
      lastGoodFixAt: try c.decodeIfPresent(Date.self, forKey: .lastGoodFixAt),
      lastTroubleAt: try c.decodeIfPresent(Date.self, forKey: .lastTroubleAt) ?? (legacyTrouble ? .distantPast : nil),
      gpsAssumedGood: try c.decodeIfPresent(Bool.self, forKey: .gpsAssumedGood) ?? legacyGood,
      altitudeBaseline: try c.decodeIfPresent(Double.self, forKey: .altitudeBaseline),
      maxAltitudeChange: try c.decodeIfPresent(Double.self, forKey: .maxAltitudeChange) ?? 0,
      floorChangeSince: try c.decodeIfPresent(Date.self, forKey: .floorChangeSince),
      floorChanged: try c.decodeIfPresent(Bool.self, forKey: .floorChanged) ?? false,
      linkDroppedSinceWalking: try c.decodeIfPresent(Bool.self, forKey: .linkDroppedSinceWalking) ?? false,
      lastStepCount: try c.decodeIfPresent(Int.self, forKey: .lastStepCount),
      stepsSinceWalking: try c.decodeIfPresent(Int.self, forKey: .stepsSinceWalking) ?? 0)
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(walkedBefore, forKey: .walkedBefore)
    try c.encodeIfPresent(walkingRunSince, forKey: .walkingRunSince)
    try c.encodeIfPresent(lastWalkingEvidenceAt, forKey: .lastWalkingEvidenceAt)
    try c.encodeIfPresent(runStepEnd, forKey: .runStepEnd)
    try c.encode(stepWalked, forKey: .stepWalked)
    try c.encodeIfPresent(lastStepAt, forKey: .lastStepAt)
    try c.encodeIfPresent(lastGoodFixAt, forKey: .lastGoodFixAt)
    try c.encodeIfPresent(lastTroubleAt, forKey: .lastTroubleAt)
    try c.encode(gpsAssumedGood, forKey: .gpsAssumedGood)
    try c.encodeIfPresent(altitudeBaseline, forKey: .altitudeBaseline)
    try c.encode(maxAltitudeChange, forKey: .maxAltitudeChange)
    try c.encodeIfPresent(floorChangeSince, forKey: .floorChangeSince)
    try c.encode(floorChanged, forKey: .floorChanged)
    try c.encode(linkDroppedSinceWalking, forKey: .linkDroppedSinceWalking)
    try c.encodeIfPresent(lastStepCount, forKey: .lastStepCount)
    try c.encode(stepsSinceWalking, forKey: .stepsSinceWalking)
  }
}

/// A qualified short stop waiting for the car to reach `drivingSpeed` ("Kısa durak").
public struct PendingStop: Equatable, Codable, Sendable {
  /// Park point of the stop (the MAYBE_PARKED candidate).
  public var candidate: LocationSample
  /// Walking start = end of the first trip.
  public var walkingSince: Date
  /// When the stop ended (Core Motion `automotive` start) = start of the next trip.
  public var endedAt: Date

  public init(candidate: LocationSample, walkingSince: Date, endedAt: Date) {
    self.candidate = candidate
    self.walkingSince = walkingSince
    self.endedAt = endedAt
  }
}

public struct ParkPoint: Equatable, Codable, Sendable {
  public var location: LocationSample
  public var confidence: Confidence
  public var parkedAt: Date

  public init(location: LocationSample, confidence: Confidence, parkedAt: Date) {
    self.location = location
    self.confidence = confidence
    self.parkedAt = parkedAt
  }
}

/// Codable (synthesized) so the engine can persist the last state across app termination.
public enum DetectionState: Equatable, Codable, Sendable {
  case idle
  /// `departure`: the park the state came from (PARKED), the candidate start point of the trip
  /// ("Başlangıç noktası", 22 Dec 2026); nil when it came from IDLE. When driving is not
  /// confirmed the state returns to PARKED with it (IDLE without), so the park survives a wake
  /// that was not a drive (e.g. walking out of the geofence). Optional and last: a `state.json`
  /// written before the field existed still decodes (synthesized Codable uses
  /// `decodeIfPresent` for optional associated values, SE-0295).
  case maybeDriving(since: Date, carLink: Bool, departure: ParkPoint? = nil)
  case driving(Trip)
  /// Walking started; `candidate` is the buffered location at the automotive → walking
  /// transition; `walkingSince` is the walking start reported by Core Motion (the event time
  /// when the report carries no start date).
  case maybeParked(trip: Trip, candidate: LocationSample, walkingSince: Date)
  case parked(ParkPoint)

  public var name: String {
    switch self {
    case .idle: return "IDLE"
    case .maybeDriving: return "MAYBE_DRIVING"
    case .driving: return "DRIVING"
    case .maybeParked: return "MAYBE_PARKED"
    case .parked: return "PARKED"
    }
  }
}

/// Codable with an explicit, flat wire format because this is the sensor trace format
/// (fixtures/traces/*.jsonl, see `TraceFormat`). Renaming keys breaks recorded traces;
/// new sensor fields must be added as optional keys here AND in the trace docs.
public enum DetectionEvent: Equatable, Sendable {
  case wake(WakeSource)
  /// `startedAt` = `CMMotionActivity.startDate`: when the activity really began. Core Motion
  /// often reports walking tens of seconds late. nil in traces recorded before the field existed.
  case motion(MotionActivity, startedAt: Date? = nil)
  case location(LocationSample)
  case carLink(connected: Bool)
  /// CMAltimeter relative altitude in metres (sent only while MAYBE_PARKED: `startAltimeter` /
  /// `stopAltimeter`). Its zero is the start of the GPS session, before 31 Dec 2026 that of
  /// MAYBE_PARKED: only differences within one stop mean something. "GPS'siz park": a floor change.
  case altitude(relativeMeters: Double)
  /// Location signal level from liveUpdates (iOS 18): `degraded` = "location unavailable" or
  /// "accuracy limited". Sent on change only. A `stationary` pause (no fixes while the device
  /// stands still) is NOT degraded: absence of fixes alone never makes GPS weak ("GPS'siz park").
  case locationSignal(degraded: Bool)
  /// CMPedometer step count since the pedometer started (on only while MAYBE_PARKED, together
  /// with the altitude events). A rising count is walking evidence ("GPS'siz park").
  case steps(count: Int)
  /// Answer to `.queryStopSteps`: steps from the history since the car last moved. nil: it could
  /// not be read. Applies only in DRIVING, to the query with the same `since`.
  case stopSteps(since: Date, count: Int?)
  /// CMPedometer available and authorized ("Adım şartı"). Fed by the engine when it differs
  /// from what the trip believes (before walking reports, wakes and ticks, after a trip begins).
  case pedometerAvailability(available: Bool)
  /// "Çok kısa yolculuk": the engine found a drive in the motion history that GPS never showed
  /// at driving speed (`ShortTripFinder`). Applies only to the MAYBE_DRIVING it names.
  case shortTrip(ShortTripEvidence)
  /// Periodic tick so time-based transitions happen without new sensor data.
  case tick
}

public enum Effect: Equatable, Codable, Sendable {
  case startGPS
  case stopGPS
  /// `startPoint`: the departure park, to be stored as the trip's first route point (timestamp
  /// = the reducer's trip start, before the confirming fix), so the start pin, the route line
  /// and the distance include the leg the late wake missed ("Başlangıç noktası", 22 Dec 2026).
  /// nil: the route starts at the first recorded fix as before. For a short-stop split: the park
  /// point of that stop (29 Dec 2026).
  case beginTrip(startedAt: Date, startPoint: LocationSample? = nil)
  /// "Başlangıç noktası", deferred: the confirming fix could not judge the distance to the
  /// departure park and a later usable fix of the same trip did. Stored as the route's first
  /// point like `beginTrip(startPoint:)` (timestamp = the trip start). First in its effect list
  /// (only `stopAltimeter` precedes it when the fix brings MAYBE_PARKED back to DRIVING), so it
  /// is applied before the fix that decided it is recorded. Never in a short-stop split's list.
  case setTripStartPoint(LocationSample)
  case endTrip(status: TripStatus, endedAt: Date)
  /// Storage must not overwrite a high-confidence park with a low one and keeps the last 3.
  /// Follows the trip's `endTrip`; for an `uncertain` trip it is always low. Always followed by
  /// `setGeofence` (for an `uncertain` trip as a wake source only, 22 Dec 2026).
  case saveParking(ParkPoint)
  case setGeofence(center: LocationSample, radius: Double)
  /// Never emitted by the reducer (Karar D: the park geofence changes only with a new park).
  /// Kept for the "delete history" flow.
  case clearGeofence
  /// MAYBE_PARKED readings on (entering MAYBE_PARKED) / off (leaving it, by any path): the
  /// CMAltimeter relative altitude AND the CMPedometer step count (the names predate the
  /// pedometer). CMAltimeter itself runs from startGPS to stopGPS (engine). The reducer takes the first altitude reading after the start as the baseline.
  /// `since`: the walking start (MAYBE_PARKED `walkingSince`); the pedometer counts from it, so
  /// steps walked before a late Core Motion walking report (or before a relaunch) are not lost,
  /// and every session of the same stop counts from the same origin.
  case startAltimeter(since: Date)
  case stopAltimeter
  /// An unlinked trip is about to end without a park because no walking was reported in time:
  /// read the step history since `since` once and answer with `.stopSteps`.
  case queryStopSteps(since: Date)
}

extension Array where Element == Effect {
  /// "Kısa durak": one trip ends, then the next begins.
  public var isShortStopSplit: Bool {
    guard let end = firstIndex(where: \.isEndTrip), let begin = firstIndex(where: \.isBeginTrip) else { return false }
    return end < begin
  }

  /// "Çok kısa yolculuk": a trip begins and ends in the same list.
  public var isWholeTrip: Bool {
    guard let end = firstIndex(where: \.isEndTrip), let begin = firstIndex(where: \.isBeginTrip) else { return false }
    return begin < end
  }
}

extension Effect {
  public var isAltimeter: Bool { isStartAltimeter || self == .stopAltimeter }

  public var isStartAltimeter: Bool {
    if case .startAltimeter = self { return true }
    return false
  }

  public var isEndTrip: Bool {
    if case .endTrip = self { return true }
    return false
  }

  public var isBeginTrip: Bool {
    if case .beginTrip = self { return true }
    return false
  }

  public var isSaveParking: Bool {
    if case .saveParking = self { return true }
    return false
  }
}
