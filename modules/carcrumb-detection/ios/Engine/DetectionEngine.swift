import CoreLocation
import CoreMotion
import Foundation
import os

/// Runs the detection state machine against live sensors.
///
/// ## Threading (who runs where)
/// - `queue` (serial, "app.carcrumb.detection.engine", utility QoS) is the single execution
///   context for detection: every event → `DetectionReducer.reduce` → effect application,
///   state persistence, trace recording, store writes and the tick timer. All mutable engine
///   state below is touched only on this queue (`dispatchPrecondition` checks it in DEBUG).
///   A serial queue (not an actor) on purpose: `process` has no suspension points, so events
///   are handled strictly one at a time in arrival (FIFO) order, with no actor reentrancy.
/// - Main thread / main actor: `LocationSensor` (CLLocationManager needs a run-loop thread;
///   CLMonitor + liveUpdates loops are main-actor Tasks). Effects that touch it are sent with
///   `DispatchQueue.main.async`, which is FIFO, so startGPS/stopGPS/setGeofence keep order.
/// - Core Motion handlers: private OperationQueue "carcrumb.motion"; they only enqueue here.
/// - Audio route notifications: AVAudioSession's posting thread; they only enqueue here.
/// - JS bridge: reads `stateName` through a lock (never blocks on `queue`), and receives
///   state changes through observers invoked on `queue`.
///
/// ## Lifecycle
/// `start()` is called from `DetectionAppDelegateSubscriber` in
/// `application(_:didFinishLaunchingWithOptions:)`, i.e. before React Native/JS exists, also
/// when iOS relaunches the terminated app in the background for a location event (`.location`
/// launch key). The module's `OnCreate` calls it too (idempotent) as a safety net.
public final class DetectionEngine: @unchecked Sendable {
  /// SQLite store (Application Support/CarCrumb/carcrumb.sqlite). Opens lazily on the engine
  /// queue at the first use, so creating it here never touches the disk.
  public static let shared = DetectionEngine(store: GRDBDetectionStore())

  let queue = DispatchQueue(label: "app.carcrumb.detection.engine", qos: .utility)

  // Only coordinates-free values are logged: state names, event types, effect names.
  // `os.Logger` spelled out: ExpoModulesCore also exports a `Logger` type.
  private let log = os.Logger(subsystem: "app.carcrumb", category: "detection")

  // MARK: Queue-confined state
  private let reducer = DetectionReducer()
  private var state: DetectionState = .idle
  private var tripID: Int64?
  /// Reducer start of the open trip when `store.beginTrip` failed (database unavailable,
  /// e.g. before the first unlock). The row is written in one go at `endTrip`
  /// (`store.saveClosedTrip`, buffered by the store if still locked), so the trip and its park
  /// are not lost. Memory only: lost if the process dies before the trip ends.
  private var pendingTripStart: Date?
  /// End of the last closed trip; bounds the Core Motion history query of the next one.
  private var lastTripEndedAt: Date?
  private let store: DetectionStore
  /// Route points of the open trip (RouteSampling.swift), written in batches. Begun only when
  /// the trip row exists (`beginTrip` succeeded or a restored trip id): a trip begun while the
  /// database was locked is saved without a route. Pending points (≤ 20 / ~60 s) are lost if
  /// the process dies; the route then has a gap, the trip is unaffected.
  private var route = RouteSampler()
  /// Route retention setting + last purge time (UserDefaults; readable without JS).
  private let retentionSettings = RouteRetentionSettings()
  private let stateFile = StateFile()
  private let recorder = TraceRecorder()
  private var lastPersistAt: Date?
  private var tickTimer: DispatchSourceTimer?
  private var observers: [UUID: @Sendable (String) -> Void] = [:]

  /// Active states are persisted at most this often within the same state (the trip's
  /// ring buffer changes every second while driving).
  private let persistInterval: TimeInterval = 15
  /// Period of `.tick` in every GPS state (MAYBE_DRIVING / DRIVING / MAYBE_PARKED), so the
  /// reducer's timeouts fire even when no sensor data arrives (Karar A/B).
  private let tickInterval: TimeInterval = 15

  // MARK: Main-thread-confined
  private var location: LocationSensor? // created/used on main only

  // MARK: Thread-safe
  private let motion = MotionSensor()
  private let carLink = CarLinkSensor()
  private let snapshotLock = NSLock()
  private var _stateName = "IDLE"
  private var _started = false

  init(store: DetectionStore) {
    self.store = store
  }

  /// Current state name for synchronous reads from JS (no coordinates).
  public var stateName: String {
    snapshotLock.lock(); defer { snapshotLock.unlock() }
    return _stateName
  }

  public var isStarted: Bool {
    snapshotLock.lock(); defer { snapshotLock.unlock() }
    return _started
  }

  // MARK: Start

  /// Idempotent. Must run on the main thread (creates CLLocationManager / CLMonitor).
  @MainActor
  public func start() {
    snapshotLock.lock()
    if _started { snapshotLock.unlock(); return }
    _started = true
    snapshotLock.unlock()

    // 1. Restore first. Enqueued before any sensor can enqueue an event, so FIFO guarantees
    //    the wake event that relaunched us is reduced against the restored state.
    //    Trace housekeeping goes first: release builds delete any traces/ left on disk.
    queue.async {
      self.recorder.prepare(now: Date())
      self.restore()
    }

    // 2. Sensors.
    let location = LocationSensor()
    location.onEvent = { [weak self] event in self?.send(event) }
    location.onAuthorizationChange = { [weak self] in
      // Always / WhenInUse may have just been granted from the permission screen.
      self?.motion.startIfAuthorized()
    }
    self.location = location
    location.start()

    motion.onEvent = { [weak self] event in self?.send(event) }
    motion.startIfAuthorized()

    carLink.onEvent = { [weak self] event in self?.send(event) }
    carLink.start()

    log.info("engine started")
  }

  /// Re-checks permissions that can change in Settings while we were in the background.
  @MainActor
  public func applicationDidBecomeActive() {
    guard isStarted else { return }
    motion.startIfAuthorized()
    // Route notifications may have been missed while suspended.
    queue.async { self.syncCarLinkLevel(now: Date()) }
  }

  // MARK: Events

  /// Thread-safe entry point for sensor events.
  public func send(_ event: DetectionEvent) {
    queue.async { self.process(event, now: Date()) }
  }

  private func process(_ event: DetectionEvent, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    // Before reducing: a wake (relaunch / SLC / visit) and the periodic tick evaluate timeouts
    // and park confirmation, which depend on the car link level. Re-read it first so they never
    // run on a stale level. (Chosen over treating wake as movement evidence: SLC / visit are
    // coarse, also fire at standstill, and would reset the stationary clock while idling.)
    // A walking report may confirm a park right away (late report, Karar C needs the level),
    // so it is synced before reducing as well.
    switch event {
    case .wake, .tick, .motion(.walking, _), .motion(.running, _):
      syncCarLinkLevel(now: now)
    default:
      break
    }
    let effects = reduceAndApply(event, now: now)
    if case .tick = event { purgeExpiredRoutes(now: now, force: false) }
    // After reducing: only a GPS start (IDLE/PARKED → MAYBE_DRIVING creates the state with
    // carLink=false, so the level is unknown until it exists).
    if effects.contains(.startGPS) {
      syncCarLinkLevel(now: now)
    }
  }

  @discardableResult
  private func reduceAndApply(_ event: DetectionEvent, now: Date) -> [Effect] {
    recorder.record(event, at: now) // DEBUG only; no-op in release
    let old = state
    let (next, effects) = reducer.reduce(state, event, now: now)
    state = next
    apply(effects, now: now)
    recordRoute(event, now: now)
    didUpdateState(from: old, cause: event.typeName, now: now)
    return effects
  }

  /// Route recording, after the effects (a confirming fix has just begun the trip; a closing
  /// event has already flushed and ended it). Only fixes whose reduction left the state in
  /// DRIVING are offered: walking / MAYBE_PARKED fixes never become route points (park point
  /// consistency, see `RouteSampler`). The reducer is not affected in any way.
  private func recordRoute(_ event: DetectionEvent, now: Date) {
    if case let .location(sample) = event, case .driving = state {
      route.offer(sample, driving: true)
    }
    if route.shouldFlush(now: now) { flushRoute() }
  }

  /// Writes the pending route points in one transaction. A failed batch is dropped (no
  /// buffering, see `DetectionStore.appendRoutePoints`). Logs counts only, never coordinates.
  private func flushRoute() {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let id = route.tripID else { return }
    let points = route.takePending()
    guard !points.isEmpty else { return }
    do {
      let result = try store.appendRoutePoints(points, tripID: id, maxPoints: route.config.maxPointsPerTrip)
      if result.thinned {
        route.didThin(times: result.thinCount)
        log.info("route thinned \(result.thinCount, privacy: .public)x to \(result.storedCount, privacy: .public) points")
      }
    } catch {
      log.error("store.appendRoutePoints failed (\(Self.storeErrorName(error), privacy: .public)); \(points.count, privacy: .public) points dropped")
    }
  }

  /// Route retention (docs/DECISIONS.md "Rota saklama süresi"): deletes route points of trips
  /// that ended before the limit of the current setting. Runs on the engine queue: at start
  /// (after restore) and on a setting change with `force`, otherwise from the tick path at
  /// most once a day (`RoutePurgeSchedule`). "forever" deletes nothing. The last run is only
  /// recorded on success, so a locked database (before the first unlock) is retried at the
  /// next tick / start. Logs counts only.
  private func purgeExpiredRoutes(now: Date, force: Bool) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard force || RoutePurgeSchedule.isDue(lastRun: retentionSettings.lastPurgeAt, now: now) else { return }
    let retention = retentionSettings.retention
    // Clock-forward guard: a device clock set months ahead must not wipe recent routes for
    // good. The limit is measured from the earlier of `now` and the end of the last trip, so
    // a jump forward deletes nothing new; the trade-off is that the newest trip's route is
    // kept until a newer trip ends (docs/DECISIONS.md "Rota saklama süresi").
    let reference = lastTripEndedAt.map { min(now, $0) } ?? now
    do {
      if let cutoff = retention.cutoff(now: reference) {
        let deleted = try store.purgeExpiredRoutes(olderThan: cutoff)
        if deleted > 0 { log.info("route retention (\(retention.rawValue, privacy: .public)): \(deleted, privacy: .public) points deleted") }
      }
      retentionSettings.lastPurgeAt = now
    } catch {
      log.error("store.purgeExpiredRoutes failed (\(Self.storeErrorName(error), privacy: .public))")
    }
  }

  /// `CarLinkSensor` reports changes only. After a wake or a GPS start the reducer may not
  /// know the current level (e.g. CarPlay connected before MAYBE_DRIVING timed out to IDLE,
  /// or a fresh process after relaunch), so re-read the route and feed the level as a normal,
  /// recorded `.carLink` event when it differs from what the state believes. Nothing is
  /// reduced or recorded when the level is unchanged, or in IDLE / PARKED (route changes there
  /// still arrive through the sensor's own change events).
  private func syncCarLinkLevel(now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let known = state.knownCarLinkLevel else { return }
    let level = carLink.refresh()
    guard level != known else { return }
    reduceAndApply(.carLink(connected: level), now: now)
  }

  private func restore() {
    dispatchPrecondition(condition: .onQueue(queue))
    let now = Date()
    let persisted = stateFile.load()
    // Recorded so a field trace replays across the relaunch (TraceReplayer runs the same policy).
    recorder.recordRestore(persisted ?? PersistedDetectionState(state: .idle, savedAt: now), at: now)
    let (restored, effects) = StateRestorePolicy.restore(persisted, now: now, reducer: reducer)
    state = restored
    lastTripEndedAt = persisted?.lastTripEndedAt
    tripID = restored.hasOpenTrip || effects.contains(where: \.isEndTrip) ? persisted?.tripID : nil
    // The restored trip keeps recording into its existing route (seq continues in the store;
    // the spacing restarts from the next fix, at the density the route was thinned to). If
    // `effects` close it, endTrip resets this. Database unavailable: density restarts at 1.
    if let tripID {
      let thinCount = (try? store.routeThinCount(tripID: tripID)) ?? 0
      route.begin(tripID: tripID, thinCount: thinCount)
    } else {
      route.reset()
    }
    // Trips left open by a process death between beginTrip and the state save. The restored
    // trip (`tripID`) is kept open here; if `effects` close it, their endTrip does that.
    // Fails harmlessly while the database is unavailable (retried at the next launch).
    do { try store.abandonOpenTrips(except: tripID) } catch {
      log.error("store.abandonOpenTrips failed (\(Self.storeErrorName(error), privacy: .public))")
    }
    // Route retention at every engine start (also a background relaunch without JS).
    purgeExpiredRoutes(now: now, force: true)
    log.info("restored state \(restored.name, privacy: .public) (persisted: \(persisted?.state.name ?? "none", privacy: .public))")
    apply(effects, now: now)
    didUpdateState(from: .idle, cause: "restore", now: now, forceNotify: true)
    if effects.contains(.startGPS) { syncCarLinkLevel(now: now) }
  }

  // MARK: Effects

  private func apply(_ effects: [Effect], now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    // endTrip and saveParking come together (reducer: stopGPS, endTrip, saveParking,
    // setGeofence); saveParking must still see the trip that endTrip just closed.
    var closedTripID: Int64?
    // Karar D: the park geofence moves only when a new park is written. When the store keeps
    // a higher-confidence park instead (ParkingPolicy), the geofence stays where it is. A
    // deferred write (database unavailable) still moves it: the park was detected.
    var parkingRejected = false
    for effect in effects {
      log.debug("effect \(effect.logName, privacy: .public)")
      switch effect {
      case .startGPS:
        onMain { $0.startGPS() }
      case .stopGPS:
        onMain { $0.stopGPS() }
      case let .beginTrip(startedAt):
        pendingTripStart = nil
        do {
          let id = try store.beginTrip(startedAt: startedAt)
          tripID = id
          route.begin(tripID: id)
          refineTripStart(tripID: id, reducerStart: startedAt, confirmedAt: now)
        } catch {
          tripID = nil
          route.reset() // no trip row: this trip is saved without a route (saveClosedTrip)
          pendingTripStart = startedAt
          log.error("store.beginTrip failed (\(Self.storeErrorName(error), privacy: .public)); written at endTrip")
        }
      case let .endTrip(status, endedAt):
        if tripID == nil, let start = pendingTripStart {
          // beginTrip could not write (e.g. locked since reboot): write the whole trip now.
          // While the database is still unavailable the store buffers it and returns a
          // provisional id; the park below is buffered with that id and linked at replay.
          do {
            closedTripID = try store.saveClosedTrip(startedAt: start, detectedAt: start, endedAt: endedAt, status: status)
          } catch {
            closedTripID = nil
            log.error("store.saveClosedTrip failed (\(Self.storeErrorName(error), privacy: .public))")
          }
        } else {
          // Last route points first: endTrip computes the distance from the stored route.
          flushRoute()
          do { try store.endTrip(tripID: tripID, status: status, endedAt: endedAt) } catch {
            log.error("store.endTrip failed (\(Self.storeErrorName(error), privacy: .public))")
          }
          closedTripID = tripID
        }
        pendingTripStart = nil
        tripID = nil
        route.reset()
        lastTripEndedAt = endedAt
      case let .saveParking(point):
        do {
          let outcome = try store.saveParking(point, tripID: closedTripID ?? tripID)
          parkingRejected = !outcome.wasWritten
          log.info("parking \(outcome.rawValue, privacy: .public)")
        } catch {
          log.error("store.saveParking failed (\(Self.storeErrorName(error), privacy: .public))")
        }
      case let .setGeofence(center, radius):
        if parkingRejected {
          log.info("geofence kept (parking not written)")
          continue
        }
        onMain { $0.setGeofence(center: center, radius: radius) }
      case .clearGeofence:
        onMain { $0.clearGeofence() }
      }
    }
  }

  /// Real trip start from Core Motion history (docs/DECISIONS.md, "Gerçek başlangıç").
  /// The reducer's start is the wake time; the drive often began minutes earlier (the wake
  /// trigger lags). Core Motion keeps 7 days, but the query only covers the last ~2 hours and
  /// never reaches before the previous trip's end (so an old trip's automotive run is never
  /// glued onto this one). The reducer state is not changed (it never uses
  /// `trip.startedAt` for decisions).
  private func refineTripStart(tripID id: Int64, reducerStart: Date, confirmedAt: Date) {
    let from = DriveStartEstimator.queryStart(detectedAt: confirmedAt, lastTripEndedAt: lastTripEndedAt)
    let lookback = confirmedAt.timeIntervalSince(from)
    motion.queryHistory(from: from, to: confirmedAt) { [weak self] spans in
      guard let self else { return }
      guard let estimate = DriveStartEstimator.estimateStart(history: spans, detectedAt: confirmedAt, maxLookback: lookback),
            estimate < reducerStart
      else { return }
      self.queue.async {
        do { try self.store.refineTripStart(tripID: id, startedAt: estimate) } catch {
          self.log.error("store.refineTripStart failed")
        }
        self.log.info("trip start refined by \(Int(reducerStart.timeIntervalSince(estimate)), privacy: .public) s")
      }
    }
  }

  private func onMain(_ body: @escaping @MainActor (LocationSensor) -> Void) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard let location = self.location else { return }
        body(location)
      }
    }
  }

  // MARK: State bookkeeping

  private func didUpdateState(from old: DetectionState, cause: String, now: Date, forceNotify: Bool = false) {
    let changed = old.name != state.name
    persistIfNeeded(changed: changed || forceNotify, now: now)
    guard changed || forceNotify else { return }
    if changed {
      log.info("\(old.name, privacy: .public) -> \(self.state.name, privacy: .public) on \(cause, privacy: .public)")
    }
    updateTickTimer()
    let name = state.name
    snapshotLock.lock(); _stateName = name; snapshotLock.unlock()
    observers.values.forEach { $0(name) }
  }

  private func persistIfNeeded(changed: Bool, now: Date) {
    let due = lastPersistAt.map { now.timeIntervalSince($0) >= persistInterval } ?? true
    guard changed || (state.isGPSState && due) else { return }
    do {
      try stateFile.save(PersistedDetectionState(state: state, savedAt: now, tripID: tripID, lastTripEndedAt: lastTripEndedAt))
      lastPersistAt = now
    } catch {
      log.error("state persist failed")
    }
  }

  private func updateTickTimer() {
    // DRIVING ticks too: the 15 min stationary timeout must fire when no fixes arrive at all.
    let wantsTick = state.isGPSState
    if wantsTick, tickTimer == nil {
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .seconds(2))
      timer.setEventHandler { [weak self] in
        guard let self else { return }
        self.process(.tick, now: Date())
      }
      // NOTE: while the app is suspended the timer does not fire; in GPS states the
      // background activity session keeps the process running, which is what makes ticks
      // (and the timeouts) reliable there.
      timer.resume()
      tickTimer = timer
    } else if !wantsTick, let timer = tickTimer {
      timer.cancel()
      tickTimer = nil
    }
  }

  // MARK: Bridge support

  /// Runs a store read on the engine queue (the store is confined to it); `completion` is
  /// called on that queue. Results may contain coordinates: callers must not log them.
  public func readStore<T>(
    _ body: @escaping (DetectionStore) throws -> T,
    completion: @escaping (Result<T, Error>) -> Void
  ) {
    queue.async {
      completion(Result { try body(self.store) })
    }
  }

  /// Current route retention setting (UserDefaults is thread-safe; no queue hop needed).
  public var routeRetention: RouteRetention {
    retentionSettings.retention
  }

  /// Stores the setting and purges right away with the new limit, on the engine queue
  /// (ordered with route writes). `completion` runs on that queue after the purge attempt; a
  /// failed purge (database unavailable) is retried at the next start / daily run.
  public func setRouteRetention(_ value: RouteRetention, completion: @escaping @Sendable () -> Void) {
    queue.async {
      self.retentionSettings.retention = value
      self.log.info("route retention set to \(value.rawValue, privacy: .public)")
      self.purgeExpiredRoutes(now: Date(), force: true)
      completion()
    }
  }

  /// "Geçmişi sil" (docs/DECISIONS.md, "Geçmişi silme kontrol listesi"), in this order:
  /// 1. engine to IDLE in memory (GPS off, open trip dropped), so no event re-creates data,
  /// 2. SQLite rows + VACUUM + WAL checkpoint(TRUNCATE) (`store.deleteAllHistory`),
  /// 3. `state.json` deleted (it can hold the ring buffer = coordinates),
  /// 4. CLMonitor park condition (`lastPark`) removed, awaited and verified: the completion
  ///    is called only after the monitor answered; without a monitor (no location
  ///    permission) the step succeeds (`GeofenceClearPolicy`),
  /// 5. debug trace directory `traces/` deleted.
  /// Every step runs even if an earlier one fails; the completion reports the first failure
  /// in this order (step name only, never paths or coordinates). Runs on the engine queue, so
  /// it is ordered with sensor events: events already queued are reduced before, later ones
  /// start from IDLE. A park written after the deletion sets a new geofence after the removal
  /// (the geofence operations run strictly in call order).
  public func deleteAllHistory(completion: @escaping @Sendable (Result<Void, DeleteHistoryError>) -> Void) {
    queue.async {
      var databaseFailed = false
      var stateFileFailed = false
      var tracesFailed = false

      // 1. Engine state. Not persisted here: state.json is deleted below and written again
      //    (IDLE, no trip data) only at the next state change.
      let old = self.state
      self.state = .idle
      self.tripID = nil
      self.route.reset() // pending route points are dropped, never written after the deletion
      self.pendingTripStart = nil
      self.lastTripEndedAt = nil
      self.lastPersistAt = nil
      if old.isGPSState { self.onMain { $0.stopGPS() } }

      // 2. Database.
      do { try self.store.deleteAllHistory() } catch { databaseFailed = true }

      // 3. state.json.
      do { try self.stateFile.delete() } catch { stateFileFailed = true }

      // 5. Traces (before the asynchronous step 4).
      do { try self.recorder.deleteAll() } catch { tracesFailed = true }

      if old.name != self.state.name {
        self.updateTickTimer()
        let name = self.state.name
        self.snapshotLock.lock(); self._stateName = name; self.snapshotLock.unlock()
        self.observers.values.forEach { $0(name) }
      }

      // 4. Park geofence on the main actor, FIFO after the stopGPS above; completes after
      //    CLMonitor answered. Without a monitor (konumsuz mod) the step succeeds; only a
      //    condition that is provably still registered fails it (GeofenceClearPolicy).
      let syncFailure: DeleteHistoryError? =
        databaseFailed ? .database : stateFileFailed ? .stateFile : nil
      let tracesFailure: DeleteHistoryError? = tracesFailed ? .traces : nil
      let finish: @Sendable (GeofenceClearResult) -> Void = { result in
        self.queue.async {
          let geofenceFailure: DeleteHistoryError? = GeofenceClearPolicy.succeeded(result) ? nil : .geofence
          let failure: DeleteHistoryError? = syncFailure ?? geofenceFailure ?? tracesFailure
          self.log.info("history deleted (was \(old.name, privacy: .public), geofence: \(result.rawValue, privacy: .public), failed step: \(failure?.rawValue ?? "none", privacy: .public))")
          completion(failure.map { .failure($0) } ?? .success(()))
        }
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let location = self.location else {
            // Engine not started: this process never opened the monitor, so it cannot have
            // registered a condition through it (see GeofenceClearPolicy).
            finish(.monitorUnavailable)
            return
          }
          Task { @MainActor in
            finish(await location.clearGeofenceVerified())
          }
        }
      }
    }
  }

  // MARK: Manual edits (docs/DECISIONS.md "Manuel düzeltmeler")

  /// A user correction of the history. Applied by `applyManualEdit`.
  public enum ManualEdit: Sendable {
    case setTripConfirmed(tripID: Int64, confirmed: Bool)
    /// `tripID` nil: the store picks the trip (12 h rule); given: that trip (must be the newest).
    case setManualParking(latitude: Double, longitude: Double, tripID: Int64?)
    case addManualTrip(startedAt: Date, endedAt: Date, distanceMeters: Double?)
    case deleteTrip(tripID: Int64)
    case splitTrip(tripID: Int64, pointIndex: Int)
    case mergeTrips(Int64, Int64)

    /// For logs: the kind only, never ids' content or coordinates.
    var logName: String {
      switch self {
      case .setTripConfirmed(_, let confirmed): return confirmed ? "confirmTrip" : "unconfirmTrip"
      case .setManualParking: return "setManualParking"
      case .addManualTrip: return "addManualTrip"
      case .deleteTrip: return "deleteTrip"
      case .splitTrip: return "splitTrip"
      case .mergeTrips: return "mergeTrips"
      }
    }
  }

  /// Applies a manual edit on the engine queue, i.e. ordered with sensor events and store
  /// writes (one transaction in the store, see `DetectionStore`). Then:
  /// - if the current park changed, the park geofence moves to the new current park, or is
  ///   removed when no park is left (DECISIONS: "geofence ona taşınır ya da kalkar");
  /// - a resting state follows the store: PARKED takes the new current park (or becomes IDLE
  ///   when none is left), so `state.json` never keeps a deleted / corrected point; IDLE
  ///   becomes PARKED after a manual park. The reducer does not read the PARKED point (IDLE
  ///   and PARKED reduce alike), so detection is unaffected; this is the same kind of
  ///   engine-level state reset as `deleteAllHistory`, not a reducer transition (not traced).
  /// A manual park or an added trip while a trip is open (DRIVING / MAYBE_PARKED, also one whose row could not
  /// be written yet) is refused with `ManualEditError.tripOpen`: the car is moving, and the
  /// trip's own park would follow anyway. Trip edits on the open trip are refused by the
  /// store (no status yet). `completion` runs on the engine queue. Logs the kind only.
  public func applyManualEdit(
    _ edit: ManualEdit,
    completion: @escaping @Sendable (Result<ManualEditResult, Error>) -> Void
  ) {
    queue.async {
      let now = Date()
      let result = Result<ManualEditResult, Error> {
        switch edit {
        case let .setTripConfirmed(tripID, confirmed):
          return try self.store.setTripConfirmed(tripID: tripID, confirmed: confirmed)
        case let .setManualParking(latitude, longitude, tripID):
          if self.state.hasOpenTrip || self.pendingTripStart != nil { throw ManualEditError.tripOpen }
          return try self.store.setManualParking(latitude: latitude, longitude: longitude, tripID: tripID, now: now)
        case let .addManualTrip(startedAt, endedAt, distanceMeters):
          // Same guard as the manual park: no trip may be added while one is being detected
          // (also one whose row could not be written yet). The store checks open rows too.
          if self.state.hasOpenTrip || self.pendingTripStart != nil { throw ManualEditError.tripOpen }
          return try self.store.addManualTrip(startedAt: startedAt, endedAt: endedAt, distanceMeters: distanceMeters, now: now)
        case let .deleteTrip(tripID):
          return try self.store.deleteTrip(tripID: tripID)
        case let .splitTrip(tripID, pointIndex):
          return try self.store.splitTrip(tripID: tripID, pointIndex: pointIndex)
        case let .mergeTrips(a, b):
          return try self.store.mergeTrips(a, b)
        }
      }
      switch result {
      case let .success(value):
        self.afterManualEdit(value, edit: edit, now: now)
        self.log.info("manual edit \(edit.logName, privacy: .public): ok (current park changed: \(value.currentParkingChanged, privacy: .public))")
      case let .failure(error):
        let reason = (error as? ManualEditError)?.rawValue ?? Self.storeErrorName(error)
        self.log.info("manual edit \(edit.logName, privacy: .public) refused (\(reason, privacy: .public))")
      }
      completion(result)
    }
  }

  private func afterManualEdit(_ result: ManualEditResult, edit: ManualEdit, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    if result.currentParkingChanged {
      if let park = result.currentParking {
        let center = park.parkPoint.location
        let radius = reducer.config.geofenceRadius
        onMain { $0.setGeofence(center: center, radius: radius) }
      } else {
        onMain { $0.clearGeofence() }
      }
    }
    let old = state
    switch state {
    case .parked:
      state = result.currentParking.map { .parked($0.parkPoint) } ?? .idle
    case .idle:
      if case .setManualParking = edit, let park = result.currentParking {
        state = .parked(park.parkPoint)
      }
    case .maybeDriving, .driving, .maybeParked:
      break // the running detection owns these; its own park will follow
    }
    if state != old {
      // Forced: PARKED → PARKED with another point must still be persisted (state.json).
      didUpdateState(from: old, cause: "manualEdit", now: now, forceNotify: true)
    }
  }

  /// Which step of history deletion failed (no paths, no error text).
  /// `geofence`: the monitor is open but still lists the `lastPark` condition after removal.
  /// Not used when the monitor cannot be opened (no location permission): see
  /// `GeofenceClearPolicy`.
  public enum DeleteHistoryError: String, Error {
    case database, stateFile, geofence, traces
  }

  /// Error kind for logs: never the error text (it can contain the container path).
  static func storeErrorName(_ error: Error) -> String {
    (error as? StoreError) == .unavailable ? "unavailable" : "error"
  }

  /// Observer is called on the engine queue with the new state name. Returns a token.
  public func addStateObserver(_ observer: @escaping @Sendable (String) -> Void) -> UUID {
    let id = UUID()
    queue.async { self.observers[id] = observer }
    return id
  }

  public func removeStateObserver(_ id: UUID) {
    queue.async { self.observers[id] = nil }
  }

  @MainActor
  public func requestWhenInUseAuthorization() async -> String {
    guard let location else { return "unavailable" }
    return Self.name(of: await location.requestWhenInUse())
  }

  @MainActor
  public func requestAlwaysAuthorization() async -> String {
    guard let location else { return "unavailable" }
    return Self.name(of: await location.requestAlways())
  }

  public func requestMotionAuthorization(completion: @escaping @Sendable (String) -> Void) {
    motion.requestAuthorization { completion(Self.name(of: $0)) }
  }

  /// Flags and names only. Never coordinates (docs/DECISIONS.md: "Ham koordinat loglanmaz").
  @MainActor
  public func diagnostics() async -> [String: Any] {
    var locationInfo: [String: Any] = ["authorization": "unavailable"]
    var serviceSession: Any = NSNull()
    var liveUpdates: Any = NSNull()
    var gpsActive = false
    var gpsRequested = false
    var geofenceActive = false
    if let location {
      locationInfo = [
        "authorization": Self.name(of: location.authorizationStatus),
        "accuracy": location.accuracyAuthorization == .fullAccuracy ? "full" : "reduced",
      ]
      serviceSession = location.lastServiceDiagnostic?.dictionary ?? NSNull()
      liveUpdates = location.lastLiveFlags?.dictionary ?? NSNull()
      gpsActive = location.isGPSActive
      gpsRequested = location.isGPSRequested
      geofenceActive = location.geofenceActive
    }
    // Class method that Apple warns against calling on the main thread.
    let servicesEnabled = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
      queue.async { cont.resume(returning: CLLocationManager.locationServicesEnabled()) }
    }
    locationInfo["servicesEnabled"] = servicesEnabled

    return [
      "engine": [
        "started": isStarted,
        "state": stateName,
        "gpsActive": gpsActive,
        "gpsRequested": gpsRequested,
        "geofenceActive": geofenceActive,
        "carLinkConnected": carLink.isConnected,
        "traceRecording": TraceRecorder.isEnabled,
      ] as [String: Any],
      "location": locationInfo,
      "serviceSession": serviceSession,
      "liveUpdates": liveUpdates,
      "motion": [
        "available": MotionSensor.isAvailable,
        "authorization": Self.name(of: MotionSensor.authorizationStatus),
      ] as [String: Any],
    ]
  }

  static func name(of status: CLAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: return "notDetermined"
    case .restricted: return "restricted"
    case .denied: return "denied"
    case .authorizedAlways: return "always"
    case .authorizedWhenInUse: return "whenInUse"
    @unknown default: return "unknown"
    }
  }

  static func name(of status: CMAuthorizationStatus) -> String {
    switch status {
    case .notDetermined: return "notDetermined"
    case .restricted: return "restricted"
    case .denied: return "denied"
    case .authorized: return "authorized"
    @unknown default: return "unknown"
    }
  }
}

// MARK: - Small helpers (no coordinates in any of these strings)

extension DetectionState {
  /// GPS is on in these states (they are entered with startGPS and left with stopGPS).
  var isGPSState: Bool {
    switch self {
    case .maybeDriving, .driving, .maybeParked: return true
    case .idle, .parked: return false
    }
  }

  var hasOpenTrip: Bool {
    switch self {
    case .driving, .maybeParked: return true
    default: return false
    }
  }

  /// Car link level the state believes in; nil where the reducer does not track it.
  var knownCarLinkLevel: Bool? {
    switch self {
    case let .maybeDriving(_, carLink): return carLink
    case let .driving(trip): return trip.carLinkConnected
    case let .maybeParked(trip, _, _): return trip.carLinkConnected
    case .idle, .parked: return nil
    }
  }
}

extension Effect {
  var isEndTrip: Bool {
    if case .endTrip = self { return true }
    return false
  }

  var logName: String {
    switch self {
    case .startGPS: return "startGPS"
    case .stopGPS: return "stopGPS"
    case .beginTrip: return "beginTrip"
    case .endTrip(let status, _): return "endTrip(\(status.rawValue))"
    case .saveParking(let p): return "saveParking(\(p.confidence.rawValue))"
    case .setGeofence: return "setGeofence"
    case .clearGeofence: return "clearGeofence"
    }
  }
}
