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
///   [0, `goodAccuracy`] and a known speed was taken since the walking start. While weak, and
///   with the car link not connected, either `weakGpsWalkConfirm` of cumulative Core Motion
///   walking / running since the walking start, or a relative altitude change of
///   `floorChangeMeters` (CMAltimeter, on only in MAYBE_PARKED) replaces the distance rule.
///   Such a park is always LOW; for an unlinked trip "Bağlantısız park" applies. While weak the
///   MAYBE_PARKED timeout is `maybeParkedTimeoutWeakGps` instead of `maybeParkedTimeout`.
///   With good GPS the distance rule above is unchanged.
/// - "Kısa durak" (21 Dec 2026): when the car link was not connected at some point during the
///   stop, and the car is back at `drivingSpeed` after a stop of at least
///   `shortStopMin` (walking start → Core Motion `automotive`, or → the fast fix itself) with at
///   least `shortStopWalk` of cumulative walking, the trip ends at the walking start with a park
///   at the candidate (finishTrip confidence rules; unlinked → "Olası park", no geofence) and a
///   new trip begins in the same reduction (`endTrip, saveParking, [setGeofence], beginTrip`,
///   GPS stays on). Shorter stops or stops without that much walking return to the same trip.
/// - Movement evidence is a GPS fix at vehicle speed (> `maxWalkingSpeed`, slow traffic included); driving confirmation separately needs `drivingSpeed`. Walking speed and a bare Core Motion
///   `automotive` (idling engine vibration) do not reset the stationary clock.
/// - Park point = last good-accuracy fix at or before the walking start reported by Core Motion,
///   taken from the ring buffer, the stop point (`lastStopFix`) and the moving-only anchor.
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
///   ("Olası park (araç bağlantısı yok)") but emits no `setGeofence`: it may have been a bus or
///   a taxi, so the next trip's wake-up stays at the previous park (docs/DECISIONS.md
///   "Bağlantısız park", 20 Dec 2026). Its timeout paths (Karar A/B, hard cap, stale restore)
///   still write no park.
/// - The geofence only changes with a new park of a car-linked trip (Karar D); the reducer
///   never clears it.
/// - The altimeter runs exactly while the state is MAYBE_PARKED: `startAltimeter` is appended
///   when it is entered, `stopAltimeter` is put first when it is left (any path).
public struct DetectionReducer: Sendable {
  public var config: DetectionConfig

  public init(config: DetectionConfig = DetectionConfig()) {
    self.config = config
  }

  public func reduce(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    let (next, effects) = reduceCore(state, event, now: now)
    switch (state.isMaybeParkedState, next.isMaybeParkedState) {
    case (false, true): return (next, effects + [.startAltimeter])
    case (true, false): return (next, [.stopAltimeter] + effects)
    default: return (next, effects)
    }
  }

  private func reduceCore(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    switch state {
    case .idle, .parked:
      return reduceResting(state, event, now: now)
    case let .maybeDriving(since, carLink):
      return reduceMaybeDriving(since: since, carLink: carLink, event, now: now)
    case let .driving(trip):
      return reduceDriving(trip, event, now: now)
    case let .maybeParked(trip, candidate, walkingSince):
      return reduceMaybeParked(trip, candidate: candidate, walkingSince: walkingSince, event, now: now)
    }
  }

  // MARK: IDLE / PARKED → MAYBE_DRIVING

  private func reduceResting(_ state: DetectionState, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    switch event {
    case .wake, .motion(.automotive, _):
      // The engine re-reads the audio route after this startGPS and feeds `.carLink(true)`
      // if a car is already connected (the sensor itself only reports changes).
      return (.maybeDriving(since: now, carLink: false), [.startGPS])
    case .carLink(connected: true):
      return (.maybeDriving(since: now, carLink: true), [.startGPS])
    default:
      return (state, [])
    }
  }

  // MARK: MAYBE_DRIVING

  private func reduceMaybeDriving(since: Date, carLink: Bool, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    let state = DetectionState.maybeDriving(since: since, carLink: carLink)
    switch event {
    case let .location(sample) where sample.speed >= config.drivingSpeed:
      // Speed confirms driving. True start time is refined later from Core Motion history
      // (queryActivityStarting), outside the reducer. No clearGeofence here (Karar D).
      let trip = Trip(startedAt: since, hadCarLink: carLink, buffer: [sample],
                      carLinkConnected: carLink, lastMovingAt: now,
                      lastStopFix: isGoodFix(sample) ? sample : nil, lastApproachFix: sample)
      return (.driving(trip), [.beginTrip(startedAt: since)])
    case let .carLink(connected):
      return (.maybeDriving(since: since, carLink: connected), [])
    default:
      guard now.timeIntervalSince(since) >= config.maybeDrivingTimeout else { return (state, []) }
      return (.idle, [.stopGPS])
    }
  }

  // MARK: DRIVING

  private func reduceDriving(_ trip: Trip, _ event: DetectionEvent, now: Date) -> (DetectionState, [Effect]) {
    var trip = trip
    switch event {
    case let .location(sample):
      // A stop that already qualified as a short stop ("Kısa durak") when Core Motion said
      // automotive: the car is really moving again, split the trip here.
      if let pending = trip.pendingStop, sample.speed >= config.drivingSpeed {
        return splitAtShortStop(trip, candidate: pending.candidate, walkingSince: pending.walkingSince,
                                resumedAt: pending.endedAt, sample: sample, now: now)
      }
      ingest(sample, into: &trip, now: now)

    case let .carLink(connected):
      trip.carLinkConnected = connected
      if connected { trip.hadCarLink = true }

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
        // A new stop: an earlier qualified one (user got back in, then out again) is replaced.
        trip.pendingStop = nil
        trip.stopEvidence = startEvidence(trip, walkingSince: transition)
        // The walking start may lie in the past: the weak-GPS rule and the timeout count from it.
        return evaluateMaybeParked(trip, candidate: candidate, walkingSince: transition, now: now)
      }
      // `automotive` alone is not movement evidence (idling vibration flips it).

    case .wake, .tick, .altitude:
      // Wake is not movement evidence either (SLC/visit are coarse and fire at standstill);
      // the engine re-syncs the car link level before reducing a wake instead. Altitude is
      // only used in MAYBE_PARKED (the altimeter is off otherwise).
      break
    }
    return checkDrivingTimeout(trip, now: now)
  }

  /// Karar B: no movement for `drivingStationaryTimeout` and no car link → trip over, park at
  /// the stop point with low confidence (phone left in the car; never saw walking).
  /// Hard cap: no movement for `drivingHardStationaryTimeout` ends the trip even with the car
  /// link still connected (engine idling, CarPlay left on), so GPS is never on without bound.
  private func checkDrivingTimeout(_ trip: Trip, now: Date) -> (DetectionState, [Effect]) {
    let stationaryFor = now.timeIntervalSince(trip.stationarySince)
    let linkLostTimeout = !trip.carLinkConnected && stationaryFor >= config.drivingStationaryTimeout
    let hardTimeout = stationaryFor >= config.drivingHardStationaryTimeout
    guard linkLostTimeout || hardTimeout else { return (.driving(trip), []) }
    return closeAtStopPoint(trip)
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
    // A state restored from a build without `stopEvidence` starts collecting now.
    var evidence = trip.stopEvidence ?? startEvidence(trip, walkingSince: walkingSince)
    switch event {
    case let .motion(activity, startedAt):
      // Activity changes are dated by Core Motion's start date, kept inside the stop.
      let at = min(max(startedAt ?? now, walkingSince), now)
      noteActivity(activity, at: at, in: &evidence)
      trip.lastActivity = activity
      if activity == .automotive {
        // Core Motion says we are in a vehicle again (traffic, fuel stop): back to the same
        // trip. Not movement evidence for the stationary clock. A stop that already counts as
        // a short stop is remembered: the next fix at driving speed splits the trip there.
        if qualifiesAsShortStop(evidence, walkingSince: walkingSince, endedAt: at) {
          trip.pendingStop = PendingStop(candidate: candidate, walkingSince: walkingSince, endedAt: at)
        }
        trip.stopEvidence = nil
        return checkDrivingTimeout(trip, now: now)
      }
      trip.stopEvidence = evidence
      if activity == .walking || activity == .running, let latest = trip.buffer.last,
         latest.timestamp > walkingSince, confirmsParking(latest, trip: trip, candidate: candidate) {
        return finishTrip(trip, candidate: candidate, now: now)
      }

    case let .location(sample):
      if sample.timestamp >= walkingSince, isKnownSpeedGoodFix(sample) {
        evidence.goodFixSinceWalking = true
      }
      // The user is walking: fixes may be pedestrian standstills, so they never update the
      // stop point here (only driving speed resets it).
      ingest(sample, into: &trip, now: now, trackStop: false)
      if sample.speed >= config.drivingSpeed {
        if qualifiesAsShortStop(evidence, walkingSince: walkingSince, endedAt: now) {
          return splitAtShortStop(trip, candidate: candidate, walkingSince: walkingSince,
                                  resumedAt: now, sample: sample, now: now)
        }
        trip.stopEvidence = nil
        return (.driving(trip), [])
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

    case let .altitude(relativeMeters):
      // First reading after the altimeter started is the baseline (the car's floor).
      if let baseline = evidence.altitudeBaseline {
        evidence.maxAltitudeChange = max(evidence.maxAltitudeChange, abs(relativeMeters - baseline))
      } else {
        evidence.altitudeBaseline = relativeMeters
      }

    case .wake, .tick:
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
    let evidence = trip.stopEvidence ?? startEvidence(trip, walkingSince: walkingSince)
    let weakGPS = !evidence.goodFixSinceWalking
    if weakGPS, !trip.carLinkConnected,
       evidence.walked(until: now) >= config.weakGpsWalkConfirm
        || evidence.maxAltitudeChange >= config.floorChangeMeters {
      return finishTrip(trip, candidate: candidate, now: now, forceLow: true)
    }
    let timeout = weakGPS ? config.maybeParkedTimeoutWeakGps : config.maybeParkedTimeout
    if now.timeIntervalSince(walkingSince) >= timeout {
      var trip = trip
      trip.stopEvidence = nil
      // Car link still connected: no park (Karar C); back to the same trip in DRIVING.
      // Karar B and the hard cap bound GPS from there.
      if trip.carLinkConnected { return checkDrivingTimeout(trip, now: now) }
      return maybeParkedTimedOut(trip, candidate: candidate, walkingSince: walkingSince)
    }
    return (.maybeParked(trip: trip, candidate: candidate, walkingSince: walkingSince), [])
  }

  /// Karar C: last activity walking/running, walking speed, far enough after subtracting the
  /// sample's accuracy, and the car link no longer connected.
  private func confirmsParking(_ sample: LocationSample, trip: Trip, candidate: LocationSample) -> Bool {
    guard trip.lastActivity == .walking || trip.lastActivity == .running else { return false }
    guard !trip.carLinkConnected else { return false }
    // Negative speed = unknown: cannot rule out a creeping car, so it does not confirm
    // (the MAYBE_PARKED timeout still ends the trip).
    guard sample.speed >= 0, sample.speed <= config.maxWalkingSpeed else { return false }
    let margin = max(sample.accuracy, 0)
    return sample.distance(to: candidate) - margin >= config.parkConfirmDistance
  }

  /// Karar A: no confirmation within the MAYBE_PARKED timeout of the walking start (car link
  /// not connected; the reducer handles the connected case before calling this).
  /// With car link: confirmed + low park at the candidate. Without: uncertain, no park (a
  /// timeout is not a park confirmation; "Bağlantısız park" needs a park confirmation).
  func maybeParkedTimedOut(_ trip: Trip, candidate: LocationSample, walkingSince: Date) -> (DetectionState, [Effect]) {
    guard trip.hadCarLink else {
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
      // ("Olası park"), and the geofence is NOT moved (Bağlantısız park, 20 Dec 2026). The
      // user's "Bu benim aracımdı" later moves it (engine, manual edit).
      let point = ParkPoint(location: candidate, confidence: .low, parkedAt: candidate.timestamp)
      return (point, [.endTrip(status: .uncertain, endedAt: endedAt), .saveParking(point)])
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
  private func qualifiesAsShortStop(_ evidence: StopEvidence, walkingSince: Date, endedAt: Date) -> Bool {
    evidence.linkDroppedSinceWalking
      && endedAt.timeIntervalSince(walkingSince) >= config.shortStopMin
      && evidence.walked(until: endedAt) >= config.shortStopWalk
  }

  /// Ends the trip at the walking start with a park at the stop and begins a new trip at
  /// `resumedAt`, seeded with the fix at driving speed. GPS stays on (no stopGPS / startGPS).
  /// The new trip inherits the current car link level only (not the old trip's history).
  private func splitAtShortStop(
    _ trip: Trip, candidate: LocationSample, walkingSince: Date, resumedAt: Date, sample: LocationSample, now: Date
  ) -> (DetectionState, [Effect]) {
    let (_, closing) = closeWithPark(trip, candidate: candidate, endedAt: walkingSince, forceLow: false)
    let link = trip.carLinkConnected
    var next = Trip(startedAt: resumedAt, hadCarLink: link, carLinkConnected: link, lastMovingAt: now,
                    lastActivity: trip.lastActivity)
    ingest(sample, into: &next, now: now)
    return (.driving(next), closing + [.beginTrip(startedAt: resumedAt)])
  }

  // MARK: Stop evidence

  /// Evidence at the walking start: a walking run open since then; GPS counts as good if the
  /// buffer already holds a good fix with known speed taken at or after it (late report).
  private func startEvidence(_ trip: Trip, walkingSince: Date) -> StopEvidence {
    let walking = trip.lastActivity == .walking || trip.lastActivity == .running
    return StopEvidence(
      walkingRunSince: walking ? walkingSince : nil,
      linkDroppedSinceWalking: !trip.carLinkConnected,
      goodFixSinceWalking: trip.buffer.contains { $0.timestamp >= walkingSince && isKnownSpeedGoodFix($0) })
  }

  /// Opens a walking run on walking / running, closes it on any other activity.
  private func noteActivity(_ activity: MotionActivity, at: Date, in evidence: inout StopEvidence) {
    if activity == .walking || activity == .running {
      if evidence.walkingRunSince == nil { evidence.walkingRunSince = at }
    } else if let run = evidence.walkingRunSince {
      evidence.walkedBefore += max(0, at.timeIntervalSince(run))
      evidence.walkingRunSince = nil
    }
  }

  // MARK: Motion / stop tracking

  /// Appends a fix and updates the movement / stop bookkeeping.
  private func ingest(_ sample: LocationSample, into trip: inout Trip, now: Date, trackStop: Bool = true) {
    append(sample, to: &trip)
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

  /// Good accuracy, car standing still.
  func isStandstillFix(_ s: LocationSample) -> Bool {
    isGoodFix(s) && s.speed >= 0 && s.speed <= config.stoppedSpeed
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
  /// 1. the last good-accuracy fix at or before the transition,
  /// 2. else the most accurate fix before it (confidence will be low),
  /// 3. else the stop fix, else the anchor (both vehicle fixes, even if after the transition).
  /// Fixes after the transition are never picked from the buffer: they are walking fixes.
  func pickCandidate(_ trip: Trip, transitionAt: Date) -> LocationSample? {
    var pool: [LocationSample] = []
    for s in [trip.anchor, trip.lastStopFix].compactMap({ $0 }) + trip.buffer where !pool.contains(s) {
      pool.append(s)
    }
    pool.sort { $0.timestamp < $1.timestamp }
    let before = pool.filter { $0.timestamp <= transitionAt }
    if let good = before.last(where: isGoodFix) { return good }
    let valid = before.filter { $0.accuracy >= 0 }
    // Latest among equally accurate fixes.
    if let best = valid.reversed().min(by: { $0.accuracy < $1.accuracy }) { return best }
    if let any = before.last { return any }
    return trip.lastStopFix ?? trip.anchor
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
  /// The altimeter runs exactly in this state.
  var isMaybeParkedState: Bool {
    if case .maybeParked = self { return true }
    return false
  }
}
