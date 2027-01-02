import Foundation

/// Pure detection state machine: `reduce(state, event, now) -> (state, [Effect])`.
///
/// IDLE → MAYBE_DRIVING → DRIVING → MAYBE_PARKED → PARKED → MAYBE_DRIVING …
/// (Turkish names in docs/DECISIONS.md: Beklemede, OlasiSurus, Surus, OlasiPark, ParkEdildi.)
///
/// Rules (docs/DECISIONS.md, "Algılama mimarisi → Kurallar"):
/// - A stop in traffic is never parking: parking needs walking AND moving
///   `parkConfirmDistance` away from the stop point (minus the sample's accuracy), at walking
///   speed, with the car link disconnected. Duration alone never confirms a high-confidence park.
/// - "GPS'siz park" (21 Dec 2026): GPS is "weak" in MAYBE_PARKED while no fix with accuracy in
///   [0, `goodAccuracy`] and a known speed was taken in the last `weakGpsWindow` (sliding
///   window: also when the user walks from an outdoor car into a building) AND there is
///   positive evidence of poor GPS (liveUpdates "location unavailable" / "accuracy limited",
///   or a poor / unknown-speed fix); no fixes because liveUpdates paused at standstill is not
///   weak. While weak, and with the car link not connected, either `weakGpsWalkConfirm` of
///   cumulative Core Motion walking / running since the walking start (an open run counts up
///   to its latest walking evidence + `walkingEvidenceGrace`; evidence = walking reports,
///   good fixes at walking speed, CMPedometer steps converted to time at `stepsPerSecond`), or a relative altitude change of
///   `floorChangeMeters` persisting `floorChangeMinDuration` while weak (CMAltimeter, reported
///   only in MAYBE_PARKED) replaces the distance rule. A park confirmation wins over "Kısa durak".
///   Such a park is always LOW; for an unlinked trip "Bağlantısız park" applies. While weak the
///   MAYBE_PARKED timeout is `maybeParkedTimeoutWeakGps` instead of `maybeParkedTimeout`.
///   With good GPS the distance rule above is unchanged. Safety net: an unlinked trip whose
///   MAYBE_PARKED timeout is reached with `timeoutWalkPark` of walking writes a LOW "Olası park".
/// - "Adım şartı" (21 Dec 2026): without car link, every park confirmation (distance rule,
///   "GPS'siz park" evidence, "Kısa durak", the timeout safety net) also needs
///   `unlinkedMinSteps` pedometer steps since MAYBE_PARKED started, when the pedometer is
///   available and authorized (`stepRequirementMet`).
/// - "Kısa durak" (21 Dec 2026): when the car link was not connected at some point during the
///   stop, and the car is back at `drivingSpeed` after a stop of at least
///   `shortStopMin` (walking start → Core Motion `automotive`, or → the fast fix itself) with at
///   least `shortStopWalk` of cumulative walking, the trip ends at the walking start with a park
///   at the candidate (finishTrip confidence rules; unlinked → "Olası park") and a
///   new trip begins in the same reduction (`endTrip, saveParking, setGeofence, beginTrip`,
///   GPS stays on). Only a good fix (accuracy <= `goodAccuracy`) at driving speed splits; a
///   qualified stop stays pending through later walking reports until then. Shorter stops or
///   stops without that much walking return to the same trip.
/// - Back in DRIVING from MAYBE_PARKED, walking-phase fixes are never park candidates
///   (`candidateExcludedSince`).
/// - Movement evidence is a GPS fix at vehicle speed (> `maxWalkingSpeed`, slow traffic included); a
///   single one with poor accuracy is not (`isLoneNoisyFix`, 2 Jan 2027); driving confirmation separately needs `drivingSpeed`. Walking speed and a bare Core Motion
///   `automotive` (idling engine vibration) do not reset the stationary clock.
/// - Park point = last good standstill fix (else the last good-accuracy fix) at or before the
///   walking start reported by Core Motion, taken from the ring buffer, the stop point (`lastStopFix`) and the moving-only anchor.
///   A walking fix is never a candidate.
/// - Park confidence is decided by the order of events, not by age: a good fix taken with the
///   car standing still is high even if GPS went silent afterwards (user sat in the car); a
///   fix taken while still moving (GPS degraded / lost before the car stopped) is low.
/// - Timeouts (Karar A/B + hard cap): MAYBE_PARKED ends after `maybeParkedTimeout` (5 min with
///   weak GPS; back to DRIVING if the car link is still connected); DRIVING ends after
///   `drivingStationaryTimeout` without movement once the car link is gone, and after
///   `drivingHardStationaryTimeout` without movement even with the link connected.
/// - A trip without a car link ends as `uncertain`. If it reaches park confirmation (walking +
///   30–50 m away, the weak-GPS evidence, or a short stop) it writes a LOW-confidence park
///   ("Olası park (araç bağlantısı yok)", docs/DECISIONS.md "Bağlantısız park"). Since 22 Dec
///   2026 (kullanıcı kararı) it also emits `setGeofence` at that park, purely as a wake source
///   (leaving it wakes the app; the field showed no wake at all after unlinked parks). Which
///   park is shown as current and the confidence rules are unchanged (store). Its timeout paths
///   (Karar A/B, hard cap, stale restore) still write no park, except the MAYBE_PARKED timeout
///   safety net (`timeoutWalkPark`) and the step history (next rule).
/// - "Yürüme bildirimi gelmezse" (2 Jan 2027): Core Motion may never report the walking, or only
///   after the MAYBE_PARKED timeout. Before an unlinked trip ends in DRIVING without a park, the
///   engine is asked once for the steps since the car last moved (`queryStopSteps`); at least
///   `unlinkedMinSteps` → LOW "Olası park" at the stop point, else no park as before. The trip
///   stays open at most `stopStepsTimeout` for the answer. Not asked without a pedometer.
/// - The geofence only changes with a new park (Karar D): one monitored condition, owned by the
///   most recent park, high or low. The reducer never clears it.
/// - "Başlangıç noktası" (22 Dec 2026): MAYBE_DRIVING entered from PARKED carries that park
///   (`departure`). When driving is confirmed, `beginTrip` carries it as `startPoint` (the
///   route's first point) if the confirming fix is within `startPointMaxDistance` of a high park
///   or `startPointMaxDistanceLowPark` of a low one (`startPoint(departure:…)`). A confirming
///   fix that cannot judge the distance (accuracy invalid or > `startPointMaxFixAccuracy`)
///   leaves the park pending (`Trip.pendingDeparture`): the first usable fix of the same trip
///   that the engine records as a route point (a fix reduced in DRIVING, or one that brings
///   MAYBE_PARKED back to DRIVING) within `startPointPendingWindow` decides with the same limits
///   (`setTripStartPoint`, emitted before that fix is appended). Walking fixes that keep
///   MAYBE_PARKED do not decide; the fix that splits a trip at a short stop belongs to the new
///   trip and decides nothing; a route-point fix after the window drops it. Unconfirmed
///   MAYBE_DRIVING returns to PARKED with it (IDLE without), so a wake that was not a drive does
///   not forget where the car is. The new piece of a short-stop split starts at the stop's park
///   point (29 Dec 2026), with the same distance limits, if that point is itself accurate enough.
/// - "Çok kısa yolculuk" (28 Dec 2026): `.shortTrip` in the MAYBE_DRIVING it was collected for,
///   car link not connected → the whole trip and a LOW park in one list (`stopGPS, beginTrip,
///   endTrip, saveParking, setGeofence`), confirmed with car link, else uncertain. The evidence
///   rules are in `ShortTripFinder`; in any other state the event changes nothing.
/// - Altitude and steps are reported exactly while the state is MAYBE_PARKED: `startAltimeter` is
///   appended when it is entered, `stopAltimeter` is put first when it is left (any path). The
///   engine keeps CMAltimeter itself running in all GPS states (`ParkElevationTracker`).
public struct DetectionReducer: Sendable {
  public var config: DetectionConfig

  public init(config: DetectionConfig = DetectionConfig()) {
    self.config = config
  }

  public func reduce(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    let (next, effects) = reduceCore(state, event, now: now)
    switch (state.isMaybeParkedState, next.isMaybeParkedState) {
    case (false, true):
      guard case let .maybeParked(_, _, walkingSince) = next else { return (next, effects) }
      return (next, effects + [.startAltimeter(since: walkingSince)])
    case (true, false): return (next, [.stopAltimeter] + effects)
    default: return (next, effects)
    }
  }

  private func reduceCore(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    switch state {
    case .idle, .parked:
      return reduceResting(state, event, now: now)
    case let .maybeDriving(since, carLink, departure):
      return reduceMaybeDriving(since: since, carLink: carLink, departure: departure, event, now: now)
    case let .driving(trip):
      guard case let .location(sample) = event, trip.pendingDeparture != nil else {
        return reduceDriving(trip, event, now: now)
      }
      var resolved = trip
      let start = resolvePendingDeparture(&resolved, fix: sample, now: now)
      let (next, effects) = reduceDriving(resolved, event, now: now)
      // A short-stop split: the fix belongs to the new trip (which starts at that
      // stop), so it does not decide the old trip's start either.
      if effects.contains(where: \.isBeginTrip) { return (next, effects) }
      // First: the start point is the route's first point, before this fix and before any
      // endTrip in the same list flushes the route.
      return (next, (start.map { [$0] } ?? []) + effects)
    case let .maybeParked(trip, candidate, walkingSince):
      let (next, effects) = reduceMaybeParked(trip, candidate: candidate, walkingSince: walkingSince, event, now: now)
      return decidePendingDepartureOnReturn(from: trip, event, next: next, effects: effects, now: now)
    }
  }

  /// MAYBE_PARKED → DRIVING on the same trip because of a fix (vehicle-speed fix, or the
  /// timeout with the car link connected while a fix is reduced): the engine records that fix
  /// as a route point right after this reduction, so a pending departure must be decided now
  /// or `seedStart` would later find the route non-empty and the start point would be lost.
  /// The decision comes first in the effect list (after `stopAltimeter`, which `reduce` puts
  /// first), before the fix is appended. Fixes that keep MAYBE_PARKED (walking, not route
  /// points), end the trip (park) or split it (new trip) do not decide; `resolvePendingDeparture`
  /// rules (accuracy, window expiry) are unchanged.
  private func decidePendingDepartureOnReturn(
    from trip: Trip, _ event: DetectionEvent, next: DetectionState, effects: [Effect], now: Date
  ) -> (DetectionState, [Effect]) {
    guard case let .location(sample) = event, trip.pendingDeparture != nil,
          case var .driving(resumed) = next, !effects.contains(where: \.isBeginTrip) else {
      return (next, effects)
    }
    let start = resolvePendingDeparture(&resumed, fix: sample, now: now)
    return (.driving(resumed), (start.map { [$0] } ?? []) + effects)
  }

  // MARK: IDLE / PARKED → MAYBE_DRIVING

  private func reduceResting(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    // The park the car stands at (PARKED): candidate start point of the next trip.
    let departure: ParkPoint? = { if case let .parked(point) = state { return point } else { return nil } }()
    switch event {
    case .wake, .motion(.automotive, _):
      // The engine re-reads the audio route after this startGPS and feeds `.carLink(true)`
      // if a car is already connected (the sensor itself only reports changes).
      return (.maybeDriving(since: now, carLink: false, departure: departure), [.startGPS])
    case .carLink(connected: true):
      return (.maybeDriving(since: now, carLink: true, departure: departure), [.startGPS])
    default:
      return (state, [])
    }
  }

  // MARK: MAYBE_DRIVING

  private func reduceMaybeDriving(
    since: Date, carLink: Bool, departure: ParkPoint?, _ event: DetectionEvent, now: Date
  ) -> (DetectionState, [Effect]) {
    let state = DetectionState.maybeDriving(since: since, carLink: carLink, departure: departure)
    switch event {
    case let .location(sample) where sample.speed >= config.drivingSpeed:
      // Speed confirms driving. True start time is refined later from Core Motion history
      // (queryActivityStarting), outside the reducer. No clearGeofence here (Karar D).
      var trip = Trip(startedAt: since, hadCarLink: carLink, buffer: [sample],
                      carLinkConnected: carLink, lastMovingAt: now,
                      lastStopFix: isGoodFix(sample) ? sample : nil, lastApproachFix: sample)
      let start = startPoint(departure: departure, confirmingFix: sample, tripStart: since)
      if let departure, !canJudgeStartDistance(sample) {
        // GPS still warming up: a later usable fix of this trip decides (`resolvePendingDeparture`).
        trip.pendingDeparture = PendingDeparture(park: departure, until: now.addingTimeInterval(config.startPointPendingWindow))
      }
      return (.driving(trip), [.beginTrip(startedAt: since, startPoint: start)])
    case let .carLink(connected):
      return (.maybeDriving(since: since, carLink: connected, departure: departure), [])
    // The departure is not checked: the evidence was judged against it, and a restore record in
    // a trace leaves it out. Tolerance: dates pass through JSON in traces.
    case let .shortTrip(evidence) where !carLink && abs(evidence.session.timeIntervalSince(since)) < 0.001:
      return finishShortTrip(evidence)
    default:
      guard now.timeIntervalSince(since) >= config.maybeDrivingTimeout else { return (state, []) }
      // Not a drive: back to where we came from. The car is still at its park (IDLE and PARKED
      // reduce alike; only the remembered park differs), so the next trip can start there.
      return (departure.map { .parked($0) } ?? .idle, [.stopGPS])
    }
  }

  /// "Çok kısa yolculuk": no route and no start point; the park is always low.
  private func finishShortTrip(_ evidence: ShortTripEvidence) -> (DetectionState, [Effect]) {
    let point = ParkPoint(location: evidence.park, confidence: .low, parkedAt: evidence.endedAt)
    return (.parked(point), [
      .stopGPS,
      .beginTrip(startedAt: evidence.startedAt),
      .endTrip(status: evidence.hadCarLink ? .confirmed : .uncertain, endedAt: evidence.endedAt),
      .saveParking(point),
      .setGeofence(center: evidence.park, radius: config.geofenceRadius),
    ])
  }

  /// "Başlangıç noktası" (docs/DECISIONS.md, 22 Dec 2026): the departure park as the trip's
  /// first route point, when it is plausibly where this drive began: the fix that confirmed
  /// driving has a usable accuracy and lies within `startPointMaxDistance` of a high (automatic
  /// or manual) park, or within `startPointMaxDistanceLowPark` of a low one. Its timestamp is
  /// the reducer's trip start, kept before the confirming fix (route order). nil otherwise.
  func startPoint(departure: ParkPoint?, confirmingFix fix: LocationSample, tripStart: Date) -> LocationSample? {
    guard let park = departure else { return nil }
    guard canJudgeStartDistance(fix) else { return nil }
    let limit = park.confidence == .high ? config.startPointMaxDistance : config.startPointMaxDistanceLowPark
    guard fix.distance(to: park.location) <= limit else { return nil }
    var point = park.location
    point.timestamp = min(tripStart, fix.timestamp.addingTimeInterval(-1))
    return point
  }

  /// A fix whose accuracy is valid and at most `startPointMaxFixAccuracy`.
  func canJudgeStartDistance(_ fix: LocationSample) -> Bool {
    fix.accuracy >= 0 && fix.accuracy <= config.startPointMaxFixAccuracy
  }

  /// Deferred "Başlangıç noktası": in DRIVING, the first fix that can judge the distance to a
  /// pending departure park decides it (`setTripStartPoint` when within the limit, nothing
  /// otherwise); a fix after `until` drops it. Fixes that cannot judge leave it pending.
  private func resolvePendingDeparture(_ trip: inout Trip, fix: LocationSample, now: Date) -> Effect? {
    guard let pending = trip.pendingDeparture else { return nil }
    guard now <= pending.until else {
      trip.pendingDeparture = nil
      return nil
    }
    guard canJudgeStartDistance(fix) else { return nil }
    trip.pendingDeparture = nil
    return startPoint(departure: pending.park, confirmingFix: fix, tripStart: trip.startedAt).map { .setTripStartPoint($0) }
  }

  // MARK: DRIVING

  private func reduceDriving(_ trip: Trip, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    var trip = trip
    switch event {
    case let .location(sample):
      // A stop that already qualified as a short stop ("Kısa durak") when Core Motion said
      // automotive: the car is really moving again, split the trip here. A single noisy fix
      // (poor accuracy, e.g. indoors) is not enough: the stop stays pending.
      if let pending = trip.pendingStop, sample.speed >= config.drivingSpeed, isGoodFix(sample) {
        return splitAtShortStop(trip, candidate: pending.candidate, walkingSince: pending.walkingSince,
                                resumedAt: pending.endedAt, sample: sample, now: now)
      }
      ingestDriving(sample, into: &trip, now: now)

    case let .carLink(connected):
      trip.carLinkConnected = connected
      if connected { trip.hadCarLink = true }

    case let .locationSignal(degraded):
      trip.gpsDegraded = degraded

    case let .motion(activity, startedAt):
      trip.lastActivity = activity
      if activity == .walking || activity == .running {
        let transition = startedAt ?? now
        guard let candidate = pickCandidate(trip, transitionAt: transition) else {
          // No vehicle fix at all yet: cannot pick a park point. Stay driving; the stationary
          // timeouts still bound GPS.
          return checkDrivingTimeout(trip, now: now)
        }
        // A late walking report: the buffer may already hold walking fixes far enough away.
        if let latest = trip.buffer.last, latest.timestamp > transition,
           confirmsParking(latest, trip: trip, candidate: candidate) {
          return finishTrip(trip, candidate: candidate, now: now)
        }
        // A qualified short stop stays pending (Q5): the user may have gone back for something;
        // only a good fix at driving speed (split) or a park ends it.
        trip.stopEvidence = startEvidence(trip, walkingSince: transition, now: now)
        // The walking start may lie in the past: the weak-GPS rule and the timeout count from it.
        let result = evaluateMaybeParked(trip, candidate: candidate, walkingSince: transition, now: now)
        // Reported after the timeout had already passed: no pedometer session could count yet.
        if case .idle = result.0, let waiting = awaitStopSteps(trip, now: now) { return waiting }
        return result
      }
      // `automotive` alone is not movement evidence (idling vibration flips it).

    case let .pedometerAvailability(available):
      trip.pedometerAvailable = available

    case let .stopSteps(since, count):
      // Tolerance: dates pass through JSON in traces.
      guard let query = trip.stopStepsQuery, !trip.hadCarLink, query.since == trip.lastMovingAt,
            abs(since.timeIntervalSince(query.since)) < 0.001 else { break }
      return closeAfterStopSteps(trip, steps: count ?? 0)

    case .wake, .tick, .altitude, .steps, .shortTrip:
      // Wake is not movement evidence either (SLC/visit are coarse and fire at standstill);
      // the engine re-syncs the car link level before reducing a wake instead. Altitude and
      // steps are only used in MAYBE_PARKED (and only reported there).
      break
    }
    return checkDrivingTimeout(trip, now: now)
  }

  /// `ingest` in DRIVING. After MAYBE_PARKED went back to DRIVING without proof of driving
  /// (`candidateExcludedSince`), fixes may still be the user's walking fixes: they do not track
  /// the stop point, and the first good fix at vehicle speed lifts the exclusion after dropping
  /// them from the buffer (so they can never become a park candidate later).
  private func ingestDriving(_ sample: LocationSample, into trip: inout Trip, now: Date) {
    guard let excluded = trip.candidateExcludedSince else {
      ingest(sample, into: &trip, now: now)
      return
    }
    if isGoodFix(sample), isVehicleSpeed(sample) {
      dropWalkingFixes(from: &trip, since: excluded)
      trip.candidateExcludedSince = nil
      ingest(sample, into: &trip, now: now)
    } else {
      ingest(sample, into: &trip, now: now, trackStop: false)
    }
  }

  /// Karar B: no movement for `drivingStationaryTimeout` and no car link → trip over, park at
  /// the stop point with low confidence (phone left in the car; never saw walking).
  /// Hard cap: no movement for `drivingHardStationaryTimeout` ends the trip even with the car
  /// link still connected (engine idling, CarPlay left on), so GPS is never on without bound.
  private func checkDrivingTimeout(_ trip: Trip, now: Date) -> (DetectionState, [Effect]) {
    // The steps were asked for (also before the timeouts below, after a late walking report) and
    // no answer came in time.
    if !trip.hadCarLink, let query = trip.stopStepsQuery, query.since == trip.lastMovingAt, isOverdue(query, now: now) {
      return closeAtStopPoint(trip)
    }
    let stationaryFor = now.timeIntervalSince(trip.stationarySince)
    let linkLostTimeout = !trip.carLinkConnected && stationaryFor >= config.drivingStationaryTimeout
    let hardTimeout = stationaryFor >= config.drivingHardStationaryTimeout
    guard linkLostTimeout || hardTimeout else { return (.driving(trip), []) }
    return awaitStopSteps(trip, now: now) ?? closeAtStopPoint(trip)
  }

  /// "Yürüme bildirimi gelmezse": asks for the steps since the car last moved, or keeps waiting
  /// for them. nil: nothing to wait for (car link, no pedometer, or no answer in time).
  private func awaitStopSteps(_ trip: Trip, now: Date) -> (DetectionState, [Effect])? {
    guard !trip.hadCarLink, trip.pedometerAvailable == true else { return nil }
    var trip = trip
    trip.stopEvidence = nil
    if let query = trip.stopStepsQuery, query.since == trip.lastMovingAt {
      return isOverdue(query, now: now) ? nil : (.driving(trip), [])
    }
    trip.stopStepsQuery = StopStepsQuery(since: trip.lastMovingAt, askedAt: now)
    return (.driving(trip), [.queryStopSteps(since: trip.lastMovingAt)])
  }

  /// abs: the clock may be set back meanwhile.
  private func isOverdue(_ query: StopStepsQuery, now: Date) -> Bool {
    abs(now.timeIntervalSince(query.askedAt)) >= config.stopStepsTimeout
  }

  private func closeAfterStopSteps(_ trip: Trip, steps: Int) -> (DetectionState, [Effect]) {
    let endedAt = trip.stationarySince
    // Nobody reported the walking, so `lastStopFix` may be where the user stood still later. It
    // counts only if taken soon after the stop or near the last fix from before it. Older fixes
    // than `bufferWindow` (GPS lost long before the stop) are not where the car is.
    let oldest = endedAt.addingTimeInterval(-config.bufferWindow)
    let before = pickCandidate(trip, transitionAt: endedAt).flatMap {
      $0.timestamp >= oldest && $0.timestamp <= endedAt ? $0 : nil
    }
    let atStop = trip.lastStopFix.flatMap { fix -> LocationSample? in
      guard fix.timestamp >= oldest else { return nil }
      if fix.timestamp <= endedAt.addingTimeInterval(config.stopFixMaxDelay) { return fix }
      return before.map { fix.distance(to: $0) < config.parkConfirmDistance } == true ? fix : nil
    }
    guard steps >= config.unlinkedMinSteps, let stop = atStop ?? before else { return closeAtStopPoint(trip) }
    let (point, closing) = closeWithPark(trip, candidate: stop, endedAt: endedAt, forceLow: true)
    return (.parked(point), [.stopGPS] + closing)
  }

  /// Ends a DRIVING trip whose end was not observed (stationary timeouts, stale restore):
  /// `confirmed` + low park at the stop point with car link, `uncertain` without.
  /// Trip end = when the car stopped, not the time we noticed.
  func closeAtStopPoint(_ trip: Trip) -> (DetectionState, [Effect]) {
    let endedAt = trip.stationarySince
    guard trip.hadCarLink, let stop = stopPoint(trip) else {
      return (.idle, [.stopGPS, .endTrip(status: trip.hadCarLink ? .confirmed : .uncertain, endedAt: endedAt)])
    }
    let point = ParkPoint(location: stop, confidence: .low, parkedAt: endedAt)
    return (.parked(point), [
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: endedAt),
      .saveParking(point),
      .setGeofence(center: stop, radius: config.geofenceRadius),
    ])
  }

  /// Where the car stopped: the tracked stop fix, else the latest vehicle fix we still know.
  private func stopPoint(_ trip: Trip) -> LocationSample? {
    trip.lastStopFix ?? pickCandidate(trip, transitionAt: .distantFuture)
  }

  // MARK: MAYBE_PARKED

  private func reduceMaybeParked(
    _ trip: Trip, candidate: LocationSample, walkingSince: Date, _ event: DetectionEvent, now: Date
  ) -> (DetectionState, [Effect]) {
    var trip = trip
    // A state restored from a build without `stopEvidence` starts collecting now, assuming
    // good GPS (no weak-GPS park, normal timeout) since nothing is known about the stop so far.
    var evidence = trip.stopEvidence ?? restoredEvidence(trip, walkingSince: walkingSince, now: now)
    trip.stopEvidence = evidence
    // A park confirmation always wins over the short-stop rule (DECISIONS "Kısa durak"): the
    // weak-GPS evidence may have become sufficient with the passing time alone, before this
    // event (e.g. an automotive report or a fast fix arriving after 30 s of walking).
    if let parked = weakGpsPark(trip, evidence: evidence, candidate: candidate, now: now) {
      return parked
    }
    switch event {
    case let .motion(activity, startedAt):
      // Activity changes are dated by Core Motion's start date, kept inside the stop.
      let at = min(max(startedAt ?? now, walkingSince), now)
      noteActivity(activity, at: at, reportedAt: now, in: &evidence)
      trip.lastActivity = activity
      if activity == .automotive {
        // Core Motion says we are in a vehicle again (traffic, fuel stop): back to the same
        // trip. Not movement evidence for the stationary clock. A stop that already counts as
        // a short stop is remembered: the next good fix at driving speed splits the trip there.
        // An earlier pending stop keeps its start and park point; the car resumes now.
        if let pending = trip.pendingStop {
          trip.pendingStop = PendingStop(candidate: pending.candidate, walkingSince: pending.walkingSince, endedAt: at)
        } else if qualifiesAsShortStop(evidence, trip: trip, walkingSince: walkingSince, endedAt: at) {
          trip.pendingStop = PendingStop(candidate: candidate, walkingSince: walkingSince, endedAt: at)
        }
        return backToDriving(trip, walkingSince: walkingSince, proven: false, now: now)
      }
      trip.stopEvidence = evidence
      if activity == .walking || activity == .running, let latest = trip.buffer.last,
         latest.timestamp > walkingSince, confirmsParking(latest, trip: trip, candidate: candidate) {
        return finishTrip(trip, candidate: candidate, now: now)
      }

    case let .location(sample):
      // A lone noisy fast fix is no movement: the stop is still being judged. Nor is it proof of
      // weak GPS: it may be the first fix of the car leaving, and a park would stop the GPS.
      let loneNoisy = isLoneNoisyFix(sample, among: trip.buffer)
      if !loneNoisy { noteGPSQuality(sample, in: &evidence) }
      // Walking evidence only from a GOOD fix at walking speed, and it only extends an open run:
      // a creeping car in a jam or tunnel moves at walking speed too, and poor fixes there must
      // not keep a false walking report alive. While GPS is weak (no good fix), walking
      // evidence is Core Motion reports and pedometer steps only.
      if sample.timestamp >= walkingSince, isGoodFix(sample), isWalkingSpeed(sample) {
        noteWalkingEvidence(at: now, in: &evidence)
      }
      // The user is walking: fixes may be pedestrian standstills, so they never update the
      // stop point here (only driving speed resets it).
      ingest(sample, into: &trip, now: now, trackStop: false)
      if sample.speed >= config.drivingSpeed, !loneNoisy {
        trip.stopEvidence = evidence
        // Only a good fix splits (a single noisy indoor fix at "driving speed" must not end
        // the trip). An earlier qualified stop that is still pending takes precedence.
        if isGoodFix(sample) {
          if let pending = trip.pendingStop {
            return splitAtShortStop(trip, candidate: pending.candidate, walkingSince: pending.walkingSince,
                                    resumedAt: now, sample: sample, now: now)
          }
          if qualifiesAsShortStop(evidence, trip: trip, walkingSince: walkingSince, endedAt: now) {
            return splitAtShortStop(trip, candidate: candidate, walkingSince: walkingSince,
                                    resumedAt: now, sample: sample, now: now)
          }
          return backToDriving(trip, walkingSince: walkingSince, proven: true, now: now)
        }
        // Noisy fast fix: back to the same trip as before, but a qualified stop is not lost.
        if trip.pendingStop == nil, qualifiesAsShortStop(evidence, trip: trip, walkingSince: walkingSince, endedAt: now) {
          trip.pendingStop = PendingStop(candidate: candidate, walkingSince: walkingSince, endedAt: now)
        }
        return backToDriving(trip, walkingSince: walkingSince, proven: false, now: now)
      }
      trip.stopEvidence = evidence
      if confirmsParking(sample, trip: trip, candidate: candidate) {
        return finishTrip(trip, candidate: candidate, now: now)
      }

    case let .carLink(connected):
      trip.carLinkConnected = connected
      if connected { trip.hadCarLink = true }
      if !connected { evidence.linkDroppedSinceWalking = true }
      trip.stopEvidence = evidence
      // Link dropped after the user already walked away: confirm with the latest sample.
      if !connected, let latest = trip.buffer.last, latest.timestamp > walkingSince,
         confirmsParking(latest, trip: trip, candidate: candidate) {
        return finishTrip(trip, candidate: candidate, now: now)
      }

    case let .locationSignal(degraded):
      trip.gpsDegraded = degraded
      if degraded { evidence.lastTroubleAt = max(evidence.lastTroubleAt ?? now, now) }

    case let .steps(count):
      noteSteps(count, at: now, walkingSince: walkingSince, in: &evidence)
      trip.stopEvidence = evidence
      // "Adım şartı": the steps may be what was still missing for the distance rule; confirm
      // with the latest sample (fixes may have stopped once the user stood still).
      if trip.lastActivity == .walking || trip.lastActivity == .running, let latest = trip.buffer.last,
         latest.timestamp > walkingSince, confirmsParking(latest, trip: trip, candidate: candidate) {
        return finishTrip(trip, candidate: candidate, now: now)
      }

    case let .pedometerAvailability(available):
      trip.pedometerAvailable = available

    case let .altitude(relativeMeters):
      // First reading after `startAltimeter` is the baseline (the car's floor).
      if let baseline = evidence.altitudeBaseline {
        let change = abs(relativeMeters - baseline)
        evidence.maxAltitudeChange = max(evidence.maxAltitudeChange, change)
        // Counts only while GPS is weak (a ramp or hill walked with good GPS is not a floor).
        if change >= config.floorChangeMeters, isWeak(evidence, trip: trip, now: now) {
          // Must persist: two or more readings at least `floorChangeMinDuration` apart.
          if let since = evidence.floorChangeSince {
            if now.timeIntervalSince(since) >= config.floorChangeMinDuration { evidence.floorChanged = true }
          } else {
            evidence.floorChangeSince = now
          }
        } else {
          evidence.floorChangeSince = nil
        }
      } else {
        evidence.altitudeBaseline = relativeMeters
      }

    case .wake, .tick, .shortTrip, .stopSteps:
      break
    }
    trip.stopEvidence = evidence
    return evaluateMaybeParked(trip, candidate: candidate, walkingSince: walkingSince, now: now)
  }

  /// Time-based and weak-GPS decisions of MAYBE_PARKED, evaluated after every event (also
  /// right when it is entered, since the walking start may lie in the past).
  /// 1. "GPS'siz park": GPS weak, car link not connected, and enough walking or a floor
  ///    change → park, always low.
  /// 2. Karar A timeout (`maybeParkedTimeoutWeakGps` while GPS is weak): back to DRIVING when
  ///    the car link is still connected (Karar C), else `maybeParkedTimedOut`.
  private func evaluateMaybeParked(
    _ trip: Trip, candidate: LocationSample, walkingSince: Date, now: Date
  ) -> (DetectionState, [Effect]) {
    var trip = trip
    let evidence = trip.stopEvidence ?? restoredEvidence(trip, walkingSince: walkingSince, now: now)
    trip.stopEvidence = evidence
    if let parked = weakGpsPark(trip, evidence: evidence, candidate: candidate, now: now) {
      return parked
    }
    let timeout = isWeak(evidence, trip: trip, now: now) ? config.maybeParkedTimeoutWeakGps : config.maybeParkedTimeout
    if now.timeIntervalSince(walkingSince) >= timeout {
      // Car link still connected: no park (Karar C); back to the same trip in DRIVING.
      // Karar B and the hard cap bound GPS from there.
      if trip.carLinkConnected { return backToDriving(trip, walkingSince: walkingSince, proven: false, now: now) }
      return maybeParkedTimedOut(trip, candidate: candidate, walkingSince: walkingSince, walkedUntil: now)
    }
    return (.maybeParked(trip: trip, candidate: candidate, walkingSince: walkingSince), [])
  }

  /// "GPS'siz park": GPS weak (no good fix since the walking start AND positive evidence of
  /// poor GPS), car link not connected, and `weakGpsWalkConfirm` of walking or a persistent
  /// floor change → park, always low. nil when the rule does not apply.
  private func weakGpsPark(
    _ trip: Trip, evidence: StopEvidence, candidate: LocationSample, now: Date
  ) -> (DetectionState, [Effect])? {
    guard isWeak(evidence, trip: trip, now: now), !trip.carLinkConnected else { return nil }
    let walked = evidence.walked(until: now, grace: config.walkingEvidenceGrace)
    guard walked >= config.weakGpsWalkConfirm || evidence.floorChanged else { return nil }
    guard stepRequirementMet(trip, evidence: evidence) else { return nil }
    return finishTrip(trip, candidate: candidate, now: now, forceLow: true)
  }

  /// MAYBE_PARKED → DRIVING on the same trip (no park). Walking-phase fixes are dropped from
  /// the buffer so they never become a park candidate; unless the return is proven by a good
  /// fix at vehicle speed, later fixes stay excluded until such a fix arrives
  /// (`candidateExcludedSince`).
  private func backToDriving(_ trip: Trip, walkingSince: Date, proven: Bool, now: Date) -> (DetectionState, [Effect]) {
    var trip = trip
    trip.stopEvidence = nil
    trip.stopStepsQuery = nil // an answer that came in MAYBE_PARKED was ignored: ask again
    if proven {
      // A good fix at vehicle speed: the car moves again, an older exclusion ends here too.
      dropWalkingFixes(from: &trip, since: min(trip.candidateExcludedSince ?? walkingSince, walkingSince))
      trip.candidateExcludedSince = nil
    } else {
      dropWalkingFixes(from: &trip, since: walkingSince)
      trip.candidateExcludedSince = min(trip.candidateExcludedSince ?? walkingSince, walkingSince)
    }
    return checkDrivingTimeout(trip, now: now)
  }

  /// Removes buffer fixes taken at or after `since` that are not good fixes at vehicle speed.
  private func dropWalkingFixes(from trip: inout Trip, since: Date) {
    trip.buffer.removeAll { $0.timestamp >= since && !(isGoodFix($0) && isVehicleSpeed($0)) }
  }

  /// Karar C: last activity walking/running, walking speed, far enough after subtracting the
  /// sample's accuracy, and the car link no longer connected.
  private func confirmsParking(_ sample: LocationSample, trip: Trip, candidate: LocationSample) -> Bool {
    guard trip.lastActivity == .walking || trip.lastActivity == .running else { return false }
    guard !trip.carLinkConnected else { return false }
    guard stepRequirementMet(trip, evidence: trip.stopEvidence) else { return false }
    // Negative speed = unknown: cannot rule out a creeping car, so it does not confirm
    // (the MAYBE_PARKED timeout still ends the trip).
    guard sample.speed >= 0, sample.speed <= config.maxWalkingSpeed else { return false }
    let margin = max(sample.accuracy, 0)
    return sample.distance(to: candidate) - margin >= config.parkConfirmDistance
  }

  /// Karar A: no confirmation within the MAYBE_PARKED timeout of the walking start (car link
  /// not connected; the reducer handles the connected case before calling this).
  /// With car link: confirmed + low park at the candidate. Without: uncertain, and no park
  /// unless the safety net applies ("GPS'siz park", 21 Dec 2026): at least `timeoutWalkPark`
  /// of cumulative walking since the walking start, counted up to `walkedUntil` (the live
  /// timeout: now; a stale restore: the save time) → LOW "Olası park" (uncertain, wake geofence).
  /// A state without `stopEvidence` (older build) has no walking on record: no park. The
  /// "Adım şartı" applies (`stepRequirementMet`).
  /// Ends at the walking start either way. Used by the live timeout and the stale restore.
  func maybeParkedTimedOut(
    _ trip: Trip, candidate: LocationSample, walkingSince: Date, walkedUntil: Date
  ) -> (DetectionState, [Effect]) {
    guard trip.hadCarLink else {
      let walked = trip.stopEvidence?.walked(until: walkedUntil, grace: config.walkingEvidenceGrace) ?? 0
      if walked >= config.timeoutWalkPark, stepRequirementMet(trip, evidence: trip.stopEvidence) {
        let (point, closing) = closeWithPark(trip, candidate: candidate, endedAt: walkingSince, forceLow: true)
        return (.parked(point), [.stopGPS] + closing)
      }
      return (.idle, [.stopGPS, .endTrip(status: .uncertain, endedAt: walkingSince)])
    }
    let point = ParkPoint(location: candidate, confidence: .low, parkedAt: candidate.timestamp)
    return (.parked(point), [
      .stopGPS,
      .endTrip(status: .confirmed, endedAt: walkingSince),
      .saveParking(point),
      .setGeofence(center: candidate, radius: config.geofenceRadius),
    ])
  }

  /// Park confirmed: GPS off, trip closed now, park at the candidate.
  /// `forceLow`: the weak-GPS evidence ("GPS'siz park") never gives a high park.
  private func finishTrip(_ trip: Trip, candidate: LocationSample, now: Date, forceLow: Bool = false) -> (DetectionState, [Effect]) {
    let (point, closing) = closeWithPark(trip, candidate: candidate, endedAt: now, forceLow: forceLow)
    return (.parked(point), [.stopGPS] + closing)
  }

  /// `endTrip` + `saveParking` (+ `setGeofence`) for a confirmed park, without touching GPS.
  private func closeWithPark(_ trip: Trip, candidate: LocationSample, endedAt: Date, forceLow: Bool) -> (ParkPoint, [Effect]) {
    guard trip.hadCarLink else {
      // No car link (bus / taxi / someone else's car, or a car whose Bluetooth is not known
      // yet): the trip stays "uncertain", the park is written LOW whatever the fix quality
      // ("Olası park", Bağlantısız park, 20 Dec 2026). The geofence moves to it as a wake source
      // only (22 Dec 2026, kullanıcı kararı): if it was the car, leaving it starts the next trip
      // on time; if it was a bus, a later wake there costs at most a short MAYBE_DRIVING.
      let point = ParkPoint(location: candidate, confidence: .low, parkedAt: candidate.timestamp)
      return (point, [
        .endTrip(status: .uncertain, endedAt: endedAt),
        .saveParking(point),
        .setGeofence(center: candidate, radius: config.geofenceRadius),
      ])
    }
    let level: Confidence = forceLow ? .low : confidence(of: candidate)
    let point = ParkPoint(location: candidate, confidence: level, parkedAt: candidate.timestamp)
    return (point, [
      .endTrip(status: .confirmed, endedAt: endedAt),
      .saveParking(point),
      .setGeofence(center: candidate, radius: config.geofenceRadius),
    ])
  }

  // MARK: Short stop ("Kısa durak", 21 Dec 2026)

  /// The stop (walking start → `endedAt`) lasted at least `shortStopMin`, saw at least
  /// `shortStopWalk` of walking by then, and the car link was not connected the whole time
  /// (link connected throughout = the user stayed with the running car: one trip, consistent
  /// with "car link connected → no park").
  private func qualifiesAsShortStop(_ evidence: StopEvidence, trip: Trip, walkingSince: Date, endedAt: Date) -> Bool {
    evidence.linkDroppedSinceWalking
      && stepRequirementMet(trip, evidence: evidence)
      && endedAt.timeIntervalSince(walkingSince) >= config.shortStopMin
      && evidence.walked(until: endedAt, grace: config.walkingEvidenceGrace) >= config.shortStopWalk
  }

  /// Ends the trip at the walking start with a park at the stop and begins a new trip at
  /// `resumedAt`, seeded with the fix at driving speed. GPS stays on (no stopGPS / startGPS).
  /// The new trip inherits the current car link and location signal levels only (not the old
  /// trip's history). Route points the engine held back while the stop was pending go to the
  /// new trip (engine).
  private func splitAtShortStop(
    _ trip: Trip, candidate: LocationSample, walkingSince: Date, resumedAt: Date, sample: LocationSample, now: Date
  ) -> (DetectionState, [Effect]) {
    let (stop, closing) = closeWithPark(trip, candidate: candidate, endedAt: walkingSince, forceLow: false)
    let link = trip.carLinkConnected
    var next = Trip(startedAt: resumedAt, hadCarLink: link, carLinkConnected: link, lastMovingAt: now,
                    lastActivity: trip.lastActivity, gpsDegraded: trip.gpsDegraded,
                    pedometerAvailable: trip.pedometerAvailable)
    ingest(sample, into: &next, now: now)
    // "Başlangıç noktası": the car leaves from the stop. A poor point would only move the start.
    let start = canJudgeStartDistance(candidate)
      ? startPoint(departure: stop, confirmingFix: sample, tripStart: resumedAt) : nil
    return (.driving(next), closing + [.beginTrip(startedAt: resumedAt, startPoint: start)])
  }

  // MARK: Stop evidence

  /// Evidence at the walking start: a walking run open since then (evidence: this report);
  /// GPS quality seeded from the buffer (latest good fix, latest poor fix, before or after the
  /// walking start: the sliding window does not care) and the current location signal.
  private func startEvidence(_ trip: Trip, walkingSince: Date, now: Date) -> StopEvidence {
    let walking = trip.lastActivity == .walking || trip.lastActivity == .running
    var evidence = StopEvidence(
      walkingRunSince: walking ? walkingSince : nil,
      lastWalkingEvidenceAt: walking ? max(walkingSince, now) : nil,
      linkDroppedSinceWalking: !trip.carLinkConnected)
    for sample in trip.buffer { noteGPSQuality(sample, in: &evidence) }
    if trip.gpsDegraded { evidence.lastTroubleAt = max(evidence.lastTroubleAt ?? now, now) }
    return evidence
  }

  /// "Adım şartı" (DECISIONS "GPS'siz park", 21 Dec 2026): a trip without car link confirms a
  /// park (distance rule, weak-GPS evidence, short stop, timeout safety net) only after at least
  /// `unlinkedMinSteps` pedometer steps since MAYBE_PARKED started, so a user sitting in a
  /// vehicle (jam, tunnel, drive-through, bus) with a false walking report writes no park.
  /// Skipped for trips with car link, and when the pedometer is unavailable / not authorized
  /// or its availability is unknown (`pedometerAvailable` nil: older state, not fed yet).
  /// No evidence (DRIVING, older state) = no steps.
  func stepRequirementMet(_ trip: Trip, evidence: StopEvidence?) -> Bool {
    if trip.hadCarLink || trip.pedometerAvailable != true { return true }
    return (evidence?.stepsSinceWalking ?? 0) >= config.unlinkedMinSteps
  }

  /// "GPS zayıf" now (sliding window, `StopEvidence.isGPSWeak`).
  private func isWeak(_ evidence: StopEvidence, trip: Trip, now: Date) -> Bool {
    evidence.isGPSWeak(at: now, window: config.weakGpsWindow, signalDegraded: trip.gpsDegraded)
  }

  /// A good fix with known speed moves `lastGoodFixAt`; any other fix (poor accuracy, unknown
  /// speed) is positive evidence of weak GPS (`lastTroubleAt`). Dated by the fix.
  private func noteGPSQuality(_ sample: LocationSample, in evidence: inout StopEvidence) {
    if isKnownSpeedGoodFix(sample) {
      evidence.lastGoodFixAt = max(evidence.lastGoodFixAt ?? sample.timestamp, sample.timestamp)
    } else {
      evidence.lastTroubleAt = max(evidence.lastTroubleAt ?? sample.timestamp, sample.timestamp)
    }
  }

  /// Walking evidence at `at` (good fix at walking speed): extends an open run
  /// (`walkingEvidenceGrace`); never opens one.
  private func noteWalkingEvidence(at: Date, in evidence: inout StopEvidence) {
    guard evidence.walkingRunSince != nil else { return }
    evidence.lastWalkingEvidenceAt = max(evidence.lastWalkingEvidenceAt ?? at, at)
  }

  /// CMPedometer update: the new steps are converted to walking time (Δsteps /
  /// `stepsPerSecond`), capped by the wall-clock gap since the previous update (or the walking
  /// start), so a late or bunched update adds no phantom time and no grace. With a Core Motion
  /// run open, the time extends that run (`runStepEnd`, overlap is not counted twice); without
  /// one it is added to `stepWalked`. Counts are cumulative since the walking start (every
  /// session starts there): a lower or unchanged count adds nothing and keeps the reference.
  private func noteSteps(_ count: Int, at now: Date, walkingSince: Date, in evidence: inout StopEvidence) {
    let previousCount = evidence.lastStepCount ?? 0
    guard count > previousCount else { return }
    let previousAt = max(evidence.lastStepAt ?? walkingSince, walkingSince)
    evidence.lastStepCount = count
    evidence.lastStepAt = now
    evidence.stepsSinceWalking = max(evidence.stepsSinceWalking, count)
    guard config.stepsPerSecond > 0 else { return }
    let gap = max(0, now.timeIntervalSince(previousAt))
    let time = min(Double(count - previousCount) / config.stepsPerSecond, gap)
    guard time > 0 else { return }
    if let run = evidence.walkingRunSince {
      let from = max(evidence.runStepEnd ?? run, previousAt, run)
      evidence.runStepEnd = min(now, from.addingTimeInterval(time))
    } else {
      evidence.stepWalked += time
    }
  }

  /// MAYBE_PARKED restored without `stopEvidence` (older build): conservative, GPS assumed
  /// good so the weak-GPS rule cannot park on missing data.
  private func restoredEvidence(_ trip: Trip, walkingSince: Date, now: Date) -> StopEvidence {
    var evidence = startEvidence(trip, walkingSince: walkingSince, now: now)
    evidence.gpsAssumedGood = true
    return evidence
  }

  /// Opens a walking run on walking / running (and notes the report as walking evidence),
  /// closes it at the new activity's start on any other activity.
  private func noteActivity(_ activity: MotionActivity, at: Date, reportedAt: Date, in evidence: inout StopEvidence) {
    if activity == .walking || activity == .running {
      if evidence.walkingRunSince == nil {
        // A late report may date the run before the latest step update: step time up to
        // `lastStepAt` is already in `stepWalked` / `walkedBefore`, so the run starts after it
        // (never counted twice).
        evidence.walkingRunSince = max(at, evidence.lastStepAt ?? at)
        evidence.runStepEnd = nil
      }
      evidence.lastWalkingEvidenceAt = max(evidence.lastWalkingEvidenceAt ?? reportedAt, reportedAt)
    } else if let run = evidence.walkingRunSince {
      // Core Motion dates the end of the run (step time inside it is not counted twice).
      evidence.walkedBefore += max(0, at.timeIntervalSince(run))
      evidence.walkingRunSince = nil
      evidence.runStepEnd = nil
    }
  }

  // MARK: Motion / stop tracking

  /// Appends a fix and updates the movement / stop bookkeeping.
  private func ingest(_ sample: LocationSample, into trip: inout Trip, now: Date, trackStop: Bool = true) {
    append(sample, to: &trip)
    if isLoneNoisyFix(sample, among: trip.buffer) { return }
    let standstill = isStandstillFix(sample)
    defer { if !standstill { trip.lastApproachFix = sample } }

    if isVehicleSpeed(sample) {
      // Moving (slow traffic included): any previous stop (red light, jam) is over, and the
      // stationary clock restarts. Provisional stop point = latest good vehicle fix.
      trip.lastMovingAt = now
      trip.stoppedAt = nil
      if isGoodFix(sample) {
        trip.lastStopFix = sample
      } else if trip.lastStopFix.map(isStandstillFix) ?? false {
        trip.lastStopFix = nil // the old standstill is stale; no good vehicle fix to replace it
      }
      return
    }
    // At or below walking speed (or unknown speed): not movement evidence.
    if trip.stoppedAt == nil { trip.stoppedAt = now }
    guard trackStop, standstill else { return }
    // First accepted standstill wins; later in-car GPS drift does not move the stop point.
    guard !(trip.lastStopFix.map(isStandstillFix) ?? false) else { return }
    // Only where the car plausibly is: near the last non-standstill fix. A standstill fix
    // far from it (GPS lost in a car park, phone later on a desk) is not the car.
    if let approach = trip.lastApproachFix, sample.distance(to: approach) >= config.parkConfirmDistance {
      return
    }
    trip.lastStopFix = sample
    // Walking-speed fixes (stoppedSpeed < speed <= maxWalkingSpeed) never become the stop point.
  }

  // MARK: Park point selection

  func isGoodFix(_ s: LocationSample) -> Bool {
    s.accuracy >= 0 && s.accuracy <= config.goodAccuracy
  }

  /// "GPS works" evidence for "GPS'siz park": good accuracy and a known speed.
  func isKnownSpeedGoodFix(_ s: LocationSample) -> Bool {
    isGoodFix(s) && s.speed >= 0
  }

  /// Known speed above standstill, at most walking speed: walking evidence ("GPS'siz park").
  func isWalkingSpeed(_ s: LocationSample) -> Bool {
    s.speed > config.stoppedSpeed && s.speed <= config.maxWalkingSpeed
  }

  /// Good accuracy, car standing still.
  func isStandstillFix(_ s: LocationSample) -> Bool {
    isGoodFix(s) && s.speed >= 0 && s.speed <= config.stoppedSpeed
  }

  /// Vehicle speed with poor accuracy, not backed by a fast fix shortly before it: a phone
  /// indoors reports such fixes. Neither movement nor a stop. In a real drive with poor GPS the
  /// next fix (~1 s later) already counts. The same fix delivered twice does not back itself, and
  /// a fast fix from before a good standstill does not back one after it. `fixes` in time order.
  func isLoneNoisyFix(_ s: LocationSample, among fixes: [LocationSample]) -> Bool {
    guard isVehicleSpeed(s), !isGoodFix(s) else { return false }
    for fix in fixes.reversed() where fix.timestamp < s.timestamp {
      if isStandstillFix(fix) { return true }
      if isVehicleSpeed(fix) { return s.timestamp.timeIntervalSince(fix.timestamp) > config.noisyMovementWindow }
    }
    return true
  }

  /// Faster than walking: the fix was taken in a moving vehicle.
  func isVehicleSpeed(_ s: LocationSample) -> Bool {
    s.speed > config.maxWalkingSpeed
  }

  /// Order of events, not age (DECISIONS "Park noktası"): high only for a good fix taken with
  /// the car standing still. A candidate taken while still moving means GPS degraded or was
  /// lost before the car stopped (indoor car park) → low.
  func confidence(of candidate: LocationSample) -> Confidence {
    isStandstillFix(candidate) ? .high : .low
  }

  /// Park candidate for an automotive → walking transition at `transitionAt`, from the buffer,
  /// the stop fix and the moving-only anchor:
  /// 1. the last good-accuracy fix at or before the transition; if the car already stood still
  ///    by then, the last good standstill fix instead (`standstillFix(in:near:)`, 29 Dec 2026),
  /// 2. else the most accurate fix before it (confidence will be low),
  /// 3. else the stop fix, else the anchor (both vehicle fixes, even if after the transition).
  /// Fixes after the transition are never picked from the buffer: they are walking fixes.
  /// Neither are fixes of an earlier walking phase (`candidateExcludedSince`), unless they are
  /// good fixes at vehicle speed.
  func pickCandidate(_ trip: Trip, transitionAt: Date) -> LocationSample? {
    var pool: [LocationSample] = []
    for s in [trip.anchor, trip.lastStopFix].compactMap({ $0 }) + trip.buffer where !pool.contains(s) {
      if let excluded = trip.candidateExcludedSince, s.timestamp >= excluded, !(isGoodFix(s) && isVehicleSpeed(s)) {
        continue
      }
      pool.append(s)
    }
    pool.sort { $0.timestamp < $1.timestamp }
    let before = pool.filter { $0.timestamp <= transitionAt }
    if let good = before.last(where: isGoodFix) { return standstillFix(in: before, near: good) ?? good }
    let valid = before.filter { $0.accuracy >= 0 }
    // Latest among equally accurate fixes.
    if let best = valid.reversed().min(by: { $0.accuracy < $1.accuracy }) { return best }
    if let any = before.last { return any }
    return trip.lastStopFix ?? trip.anchor
  }

  /// The newest good standstill fix of the stop that `last` (the newest good fix) belongs to.
  /// Core Motion may date the walking start a few steps late, so `last` can already be a
  /// pedestrian's fix. nil when the vehicle moved after the standstill (a lone noisy fix is no movement), or when it
  /// is `parkConfirmDistance` or more from `last`: then it may be an earlier stop (red light
  /// before a slow car park ramp).
  private func standstillFix(in fixes: [LocationSample], near last: LocationSample) -> LocationSample? {
    for fix in fixes.reversed() {
      if isLoneNoisyFix(fix, among: fixes) { continue }
      if isVehicleSpeed(fix) { return nil }
      if isStandstillFix(fix) { return fix.distance(to: last) < config.parkConfirmDistance ? fix : nil }
    }
    return nil
  }

  /// Ring buffer of `bufferWindow` seconds. The newest evicted good fix taken at vehicle speed
  /// becomes the anchor; standstill and walking fixes never move it.
  private func append(_ sample: LocationSample, to trip: inout Trip) {
    let cutoff = sample.timestamp.addingTimeInterval(-config.bufferWindow)
    let all = trip.buffer + [sample]
    let evicted = all.filter { $0.timestamp < cutoff }
    trip.buffer = all.filter { $0.timestamp >= cutoff }
    if let newest = evicted.last(where: { isGoodFix($0) && isVehicleSpeed($0) }),
       trip.anchor.map({ newest.timestamp >= $0.timestamp }) ?? true {
      trip.anchor = newest
    }
  }
}

extension DetectionState {
  /// Altitude and steps are reported exactly in this state.
  var isMaybeParkedState: Bool {
    if case .maybeParked = self { return true }
    return false
  }
}
