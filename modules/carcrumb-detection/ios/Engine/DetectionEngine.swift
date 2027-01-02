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
/// - Core Motion handlers: private OperationQueues "carcrumb.motion" / "carcrumb.altimeter"
///   (CMPedometer: its own internal queue);
///   they only enqueue here.
/// - `probeCarAudio`: its own serial queue (blocking AVAudioSession calls), never main or
///   `queue`; the car link sensor is paused around it.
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
  /// "Park bildirimi" (docs/DECISIONS.md, 22 Dec 2026): setting (UserDefaults, default on) and
  /// the local notification poster. Posted after an automatic park was written (`apply`).
  private let parkNotificationSettings = ParkNotificationSettings()
  private let parkNotifier = ParkNotifier()
  /// Notification of a park whose write the store deferred (database locked): posted only
  /// when the replay really writes it (`handleDeferredParking`), never for a rejected one.
  private var deferredParkNotification = DeferredParkNotification()
  private let stateFile = StateFile()
  private let recorder = TraceRecorder()
  private var lastPersistAt: Date?
  private var tickTimer: DispatchSourceTimer?
  private var observers: [UUID: @Sendable (String) -> Void] = [:]
  /// Accepted car devices were read from the store and handed to `carLink` (retried at
  /// restore / wake / tick while the database is unavailable, e.g. before the first unlock;
  /// until then only `.carAudio` counts as car link).
  private var carDevicesLoaded = false
  /// Bluetooth audio devices seen in the route since the current GPS session began
  /// (MAYBE_DRIVING → … → trip end), id → name. Written to the trip (`trip_bt_ports`) as soon
  /// as the trip row exists, and once more at `endTrip` (insert or ignore). Cleared whenever
  /// the state leaves the GPS states. Device ids / names: never logged.
  private var sessionDevices: [String: String] = [:]
  /// Fixes of a DRIVING state with a pending short stop ("Kısa durak"): the car may already be
  /// on the next trip, so they are held instead of recorded into the trip that the split will
  /// close at the walking start. A split gives them to the new trip; any other end of the trip
  /// records them into it before it closes. Bounded (`maxHeldRouteFixes`, oldest dropped).
  private var heldRouteFixes: [LocationSample] = []
  private static let maxHeldRouteFixes = 3600
  /// "Bekleme çemberi": latest fix of the running GPS session with a usable accuracy, the
  /// candidate when the session ends without a park. Memory only; never logged.
  private var lastSessionFix: LocationSample?
  /// The latest live update of the running GPS session said `stationary`. iOS then stops sending
  /// fixes, so `lastSessionFix` may be old although the phone is still there.
  private var sessionStationary = false
  /// CLVisit arrival reported while a GPS session runs, judged again when it ends without a park.
  /// Memory only; never logged. Cleared by a trip start, a written park, a visit departure and
  /// the deletions.
  private var heldArrival: RestGeofencePolicy.HeldArrival?
  /// When a GPS session last placed the rest geofence (`RestGeofencePolicy.gpsSessionInterval`).
  private var lastRestPlacementAfterGPS: Date?
  /// "Kurtarma": how far the motion history has been scanned and the deleted trips' times.
  private let missedTripFile = MissedTripLedgerFile()
  private var lastMissedTripScanAt: Date?
  /// Bumped by every scan and by every deletion: the result of an older query is dropped, so a
  /// query in flight cannot write a trip the user has just deleted.
  private var missedTripGeneration = 0
  /// "Çok kısa yolculuk": when to ask the motion history during MAYBE_DRIVING.
  private var shortTrip = ShortTripGate()
  /// A MAYBE_DRIVING lasts minutes; its drive cannot lie further back than this.
  private static let shortTripLookback: TimeInterval = 2 * 60 * 60

  /// "Karar günlüğü" (docs/DECISIONS.md). Written only through `note`, never read by the detection.
  private let decisionLog = DecisionLogFile()
  private var decisionLogSaveQueued = false
  /// Bumped by "Geçmişi sil": an entry decided before it but arriving later is dropped.
  private var decisionLogGeneration = 0
  /// Highest known speed (m/s) of the running GPS session.
  private var sessionMaxSpeed: Double?
  /// Height of the park for the decision log; the detection never reads it. Reset when the
  /// altimeter starts and stops (startGPS / stopGPS).
  private var parkElevation = ParkElevationTracker()
  /// The `.wake(.geofenceExit)` that comes next is from the rest geofence.
  private var leftRestGeofence = false
  /// "Otopark notu" written before the park: the place it belongs to (`PendingParkNoteRule`). The
  /// text itself is only in the store. nil: no note is waiting.
  private var pendingNotePlace: LocationSample?
  /// The waiting note belongs to the park in the effects being applied; else `endTrip` drops it.
  private var noteGoesToPark = false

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
  /// Runs from startGPS to stopGPS; reports to the reducer only while MAYBE_PARKED (reducer
  /// effects `startAltimeter` / `stopAltimeter`).
  private let altimeter = AltimeterSensor()
  /// Step counts ("GPS'siz park" walking evidence); runs only while MAYBE_PARKED (same effects).
  private let pedometer = PedometerSensor()
  private let carLink = CarLinkSensor()
  /// Serial queue of `probeCarAudio` (one probe at a time; blocking audio session calls).
  private let probeQueue = DispatchQueue(label: "app.carcrumb.carAudioProbe", qos: .userInitiated)
  private let snapshotLock = NSLock()
  private var _stateName = "IDLE"
  private var _started = false

  init(store: DetectionStore) {
    self.store = store
    // Called synchronously inside a store call on `queue` (buffer replay after the first
    // unlock); re-dispatched so engine state is never touched from inside the store.
    store.setDeferredParkingHandler { [weak self] point, outcome in
      guard let self else { return }
      self.queue.async { self.handleDeferredParking(point, outcome: outcome) }
    }
    store.setDeferredWriteHandler { [weak self] result in
      guard let self else { return }
      let generation = self.decisionLogGeneration
      self.queue.async { self.note(result.logCode, value: result.logValue, at: Date(), generation: generation) }
    }
  }

  // MARK: Decision log (docs/DECISIONS.md "Karar günlüğü")

  /// Newest first. While the phone is locked since boot: only the entries of this process.
  /// `completion` runs on the engine queue.
  public func decisionLogEntries(completion: @escaping @Sendable ([DecisionLogEntry]) -> Void) {
    queue.async { completion(self.decisionLog.entries(now: Date())) }
  }

  private func note(_ entries: [DecisionLogEntry], now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !entries.isEmpty else { return }
    decisionLog.append(entries, now: now)
    // Right after the current event, once for all of its entries.
    guard !decisionLogSaveQueued else { return }
    decisionLogSaveQueued = true
    queue.async {
      self.decisionLogSaveQueued = false
      self.decisionLog.saveIfNeeded(now: Date())
    }
  }

  private func note(_ code: DecisionLogCode, value: Double? = nil, at now: Date) {
    note([DecisionLogEntry(at: now, code: code, value: value)], now: now)
  }

  /// For results that arrive later: `generation` is `decisionLogGeneration` at the decision.
  private func note(_ code: DecisionLogCode, value: Double? = nil, at now: Date, generation: Int) {
    guard generation == decisionLogGeneration else { return }
    note(code, value: value, at: now)
  }

  /// `.unavailable` is not a failure: the write is deferred and its result is noted at the
  /// replay (`setDeferredWriteHandler`), or it is tried again later.
  private func noteStoreFailure(_ error: Error, at now: Date) {
    if (error as? StoreError) != .unavailable { note(.storeFailed, at: now) }
  }

  /// "Park bildirimi" for a park the store wrote only at its buffer replay.
  private func handleDeferredParking(_ point: ParkPoint, outcome: ParkingWriteOutcome?) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let content = deferredParkNotification.replayed(
      point, outcome: outcome, enabled: parkNotificationSettings.enabled,
      strings: .localized(in: .main)) else { return }
    log.info("deferred parking written: notifying")
    parkNotifier.post(content)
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

    // Before the restore is enqueued: a restored GPS state starts the altimeter from the
    // engine queue right away, and its first reading (MAYBE_PARKED: the baseline) must not be
    // dropped.
    altimeter.onEvent = { [weak self] event in self?.send(event) }
    altimeter.onReading = { [weak self] meters, time in
      guard let self else { return }
      self.queue.async { self.parkElevation.addReading(meters, at: time) }
    }
    pedometer.onEvent = { [weak self] event in self?.send(event) }

    // 1. Restore first. Enqueued before any sensor can enqueue an event, so FIFO guarantees
    //    the wake event that relaunched us is reduced against the restored state.
    //    Trace housekeeping goes first: loads the recording switch (expired → off) and deletes
    //    trace files past retention, so the restore record below is written only when on.
    queue.async {
      self.recorder.prepare(now: Date())
      self.restore()
    }

    // 2. Sensors.
    let location = LocationSensor()
    location.onEvent = { [weak self] event in self?.send(event) }
    location.onRestGeofenceExit = { [weak self] in
      guard let self else { return }
      self.queue.async { self.leftRestGeofence = true } // before the event itself (FIFO)
    }
    location.onVisitArrival = { [weak self] place in self?.offerRestGeofence(place, source: .visitArrival) }
    location.onStationaryChange = { [weak self] stationary in
      guard let self else { return }
      self.queue.async {
        self.sessionStationary = stationary
        self.recorder.recordLiveStationary(stationary, at: Date())
      }
    }
    location.onAuthorizationChange = { [weak self] in
      // Always / WhenInUse may have just been granted from the permission screen.
      self?.motion.startIfAuthorized()
      self?.offerCurrentLocationForRest()
    }
    self.location = location
    location.start()

    motion.onEvent = { [weak self] event in self?.send(event) }
    motion.startIfAuthorized()
    // The altimeter is started by the `startGPS` effect, the pedometer by `startAltimeter`
    // (MAYBE_PARKED only).

    carLink.onEvent = { [weak self] event in self?.send(event) }
    carLink.onRouteChange = { [weak self] snapshot in
      guard let self else { return }
      self.queue.async { self.routeChanged(snapshot, now: Date()) }
    }
    carLink.start()

    log.info("engine started")
  }

  /// Re-checks permissions that can change in Settings while we were in the background.
  @MainActor
  public func applicationDidBecomeActive() {
    guard isStarted else { return }
    motion.startIfAuthorized()
    // Route notifications may have been missed while suspended.
    queue.async {
      self.syncCarLinkLevel(now: Date())
      self.scanForMissedTrips(now: Date())
      self.decisionLog.prune(now: Date()) // also repeats an earlier failed write (locked)
    }
    offerCurrentLocationForRest()
  }

  // MARK: Missed trips (docs/DECISIONS.md "Kurtarma")

  /// At engine start (after the restore) and when the app becomes active, at most every 10 min:
  /// looks for drives in the motion history since the mark. Only while resting. The detection
  /// state, the parks and the geofences are not touched, and nothing is notified.
  private func scanForMissedTrips(now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard (try? store.trips(limit: 1)) != nil else { return } // before the first unlock
    var ledger: MissedTripLedger
    switch missedTripFile.load() {
    case .unreadable:
      return
    case .missing: // first run: motion from before it is never read
      saveMissedTripLedger(MissedTripLedger(mark: now))
      return
    case let .ledger(stored):
      ledger = stored
      // Always, not only with a scan: without a motion permission answer none follows for days.
      if ledger.prune(now: now) { saveMissedTripLedger(ledger) }
    }
    guard !Self.motionDenied, let from = ledger.scanStart(now: now) else {
      // Permission refused: the days without it are not read later either. Or the clock was set
      // back: the mark must not block every scan until then.
      missedTripGeneration += 1
      ledger.mark = now
      saveMissedTripLedger(ledger)
      return
    }
    // Not asked yet: the mark stays, so the days until the answer are not skipped.
    guard !state.isGPSState, MotionSensor.isAvailable, MotionSensor.authorizationStatus == .authorized,
          MissedTripFinder.isScanDue(lastRun: lastMissedTripScanAt, now: now)
    else { return }
    lastMissedTripScanAt = now
    missedTripGeneration += 1
    let generation = missedTripGeneration
    motion.queryMissedTripHistory(from: from, to: now) { [weak self] history in
      guard let self else { return }
      self.queue.async { self.saveMissedTrips(history, from: from, queriedAt: now, generation: generation) }
    }
  }

  /// The mark moves only after a successful write. A failed or dropped scan may be repeated at
  /// the next occasion without waiting for the interval.
  private func saveMissedTrips(_ history: [MotionHistoryEntry]?, from: Date, queriedAt: Date, generation: Int) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard generation == missedTripGeneration else { return }
    guard let history, !state.isGPSState, case var .ledger(ledger) = missedTripFile.load() else {
      lastMissedTripScanAt = nil
      return
    }
    let scan = MissedTripFinder.scan(history: history, from: from, now: queriedAt)
    let candidates = MissedTripFinder.excluding(scan.candidates, known: ledger.deleted)
    do {
      let ids = try store.saveRecoveredTrips(candidates, now: Date())
      ledger.mark = scan.nextMark
      ledger.prune(now: queriedAt)
      saveMissedTripLedger(ledger)
      log.info("missed trips: \(candidates.count, privacy: .public) found, \(ids.count, privacy: .public) written")
      if !ids.isEmpty {
        note(.tripsRecovered, value: Double(ids.count), at: Date())
        notifyObservers() // the trip list refreshes
      }
    } catch {
      lastMissedTripScanAt = nil
      noteStoreFailure(error, at: Date())
      log.error("store.saveRecoveredTrips failed (\(Self.storeErrorName(error), privacy: .public))")
    }
  }

  private static var motionDenied: Bool {
    let status = MotionSensor.authorizationStatus
    return status == .denied || status == .restricted
  }

  /// If the ledger cannot be written, the old one is removed: it could bring deleted trips
  /// back, whereas without a file the next scan starts from then. false: neither worked.
  @discardableResult
  private func saveMissedTripLedger(_ ledger: MissedTripLedger) -> Bool {
    do {
      try missedTripFile.save(ledger)
      return true
    } catch {
      log.error("missed trip ledger not written")
      return (try? missedTripFile.delete()) != nil
    }
  }

  /// A deleted trip must not be found again, nor be added by a query already in flight.
  private func rememberDeletedTrip(_ trip: TripInterval, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    missedTripGeneration += 1
    // No (readable) ledger: starting from now keeps the trip out as well.
    var ledger = MissedTripLedger(mark: now)
    if case let .ledger(stored) = missedTripFile.load() { ledger = stored }
    ledger.addDeleted(trip, now: now)
    saveMissedTripLedger(ledger)
  }

  // MARK: Very short trip (docs/DECISIONS.md "Çok kısa yolculuk")

  /// Motion history → steps during and after the drive → `.shortTrip`. Asynchronous;
  /// `finishShortTripQuery` is always reached unless Core Motion never answers, in which case
  /// `ShortTripGate` lets the timeout pass after `shortTripQueryTimeout`.
  private func queryShortTrip(now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard case let .maybeDriving(_, _, departure) = state, let departure else { return }
    let generation = shortTrip.beginQuery(now: now)
    // After every known trip as well (also one the user added by hand).
    let ends = ((try? store.trips(limit: 5)) ?? []).compactMap(\.endedAt) + [lastTripEndedAt].compactMap { $0 }
    let after = ends.filter { $0 <= now }.reduce(departure.parkedAt, max)
    let from = max(after, now.addingTimeInterval(-Self.shortTripLookback))
    guard from < now else { return finishShortTripQuery(.failure(.noDrive), generation: generation) }
    let deleted: [TripInterval] = {
      if case let .ledger(ledger) = missedTripFile.load() { return ledger.deleted }
      return []
    }()
    motion.queryMissedTripHistory(from: from, to: now) { [weak self] history in
      guard let self else { return }
      self.queue.async {
        guard self.shortTrip.isCurrent(generation) else { return }
        guard let history else { return self.finishShortTripQuery(.failure(.noAnswer), generation: generation) }
        let drive: ShortTripFinder.Drive
        switch ShortTripFinder.findDrive(
          in: history, after: after, deleted: deleted, now: now, config: self.reducer.config) {
        case let .success(found): drive = found
        case let .failure(rejection):
          return self.finishShortTripQuery(.failure(rejection), generation: generation)
        }
        guard PedometerSensor.isAvailable, PedometerSensor.isAuthorized else {
          return self.judgeShortTrip(drive, steps: nil, stepsDuring: nil, generation: generation)
        }
        self.pedometer.queryCount(from: drive.start, to: drive.end) { [weak self] stepsDuring in
          self?.pedometer.queryCount(from: drive.end, to: Date()) { [weak self] steps in
            guard let self else { return }
            self.queue.async {
              self.judgeShortTrip(drive, steps: steps ?? 0, stepsDuring: stepsDuring, generation: generation)
            }
          }
        }
      }
    }
  }

  private func judgeShortTrip(_ drive: ShortTripFinder.Drive, steps: Int?, stepsDuring: Int?, generation: Int) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard shortTrip.isCurrent(generation), case let .maybeDriving(since, _, departure) = state, let departure else { return }
    finishShortTripQuery(
      ShortTripFinder.judge(
        drive: drive, session: since, departure: departure, fixes: shortTrip.fixes, hadCarLink: shortTrip.linkSeen,
        steps: steps, stepsDuring: stepsDuring, timedOut: shortTrip.isHolding, config: reducer.config),
      generation: generation)
  }

  private func finishShortTripQuery(_ result: Result<ShortTripEvidence, ShortTripRejection>, generation: Int) {
    dispatchPrecondition(condition: .onQueue(queue))
    let rejection: ShortTripRejection? = { if case let .failure(reason) = result { return reason } else { return nil } }()
    guard shortTrip.answer(generation, rejection: rejection) else { return }
    if case let .success(evidence) = result {
      log.info("very short trip found")
      process(.shortTrip(evidence), now: Date())
    }
    // The timeout waited for this answer: let it happen now (GPS off).
    if shortTrip.isHolding, case .maybeDriving = state { process(.tick, now: Date()) }
  }

  // MARK: Rest geofence (docs/DECISIONS.md "Bekleme çemberi")

  /// Time for a pending geofence exit to arrive before the current location is offered.
  private static let restOfferDelay: TimeInterval = 5

  /// The location the system already has, as a candidate; never starts GPS. Foreground only and
  /// not at engine start: placing the circle removes the old one, and with it an exit iOS has
  /// not delivered yet, i.e. the very event that relaunched us in the background. The same can
  /// happen when the user opens the app just after leaving the circle, hence the delay: the
  /// exit then starts MAYBE_DRIVING first and the candidate is refused by the state.
  @MainActor
  private func offerCurrentLocationForRest() {
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Self.restOfferDelay))
      guard let self, let location = self.location, !location.isAppInBackground,
            let sample = location.lastKnownSample
      else { return }
      self.offerRestGeofence(sample, source: .appOpen)
    }
  }

  /// Thread-safe. The decision runs on the engine queue, where the state lives.
  private func offerRestGeofence(_ candidate: LocationSample, source: RestGeofencePolicy.Source) {
    queue.async {
      let now = Date()
      if source == .visitArrival {
        // During a GPS session it is refused below; keep it for the end of the session.
        self.heldArrival = self.state.isGPSState ? .init(place: candidate, receivedAt: now) : nil
      }
      self.placeRestGeofence(candidate, source: source, now: now)
    }
  }

  /// Decides on the engine queue, sets on main. Order: the decision, the trip start, a written
  /// park and "Geçmişi sil" all run on this serial queue and each dispatches its set / clear to
  /// main from there. Main runs those blocks in the same order, and each block puts its monitor
  /// operation into `LocationSensor`'s chain before it returns. So a circle decided before one of
  /// them is cleared by it, and a candidate that arrives after a trip start is refused by the
  /// state. Not covered: a candidate that arrives after a written park or a deletion is judged
  /// like any other (the park distance rule applies; after a deletion it is a new place).
  /// true: a circle was offered.
  @discardableResult
  private func placeRestGeofence(_ candidate: LocationSample, source: RestGeofencePolicy.Source, now: Date) -> Bool {
    dispatchPrecondition(condition: .onQueue(queue))
    let park: LocationSample?
    do {
      park = try store.geofenceParking()?.parkPoint.location
    } catch {
      // Database locked (before the first unlock): only the remembered park is known. Without
      // one we cannot tell whether a park geofence exists; the next candidate decides.
      guard case let .parked(point) = state else { return false }
      park = point.location
    }
    guard let radius = RestGeofencePolicy.radius(
      isResting: !state.isGPSState, candidate: candidate, source: source,
      isStationary: sessionStationary, lastPark: park,
      lastGPSSessionPlacement: lastRestPlacementAfterGPS, now: now)
    else { return false }
    if source == .gpsSessionEnd { lastRestPlacementAfterGPS = now }
    log.info("rest geofence offered (\(source.rawValue, privacy: .public))")
    let generation = decisionLogGeneration
    onMain {
      $0.setRestGeofence(center: candidate, radius: radius) { [weak self] in
        guard let self else { return }
        self.queue.async { self.note(.restGeofenceSet, at: Date(), generation: generation) }
      }
    }
    return true
  }

  // MARK: Events

  /// Thread-safe entry point for sensor events.
  public func send(_ event: DetectionEvent) {
    queue.async { self.process(event, now: Date()) }
  }

  private func process(_ event: DetectionEvent, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    defer { if case .wake = event { leftRestGeofence = false } }
    // Before reducing: a wake (relaunch / SLC / visit) and the periodic tick evaluate timeouts
    // and park confirmation, which depend on the car link level. Re-read it first so they never
    // run on a stale level. (Chosen over treating wake as movement evidence: SLC / visit are
    // coarse, also fire at standstill, and would reset the stationary clock while idling.)
    // A walking report may confirm a park right away (late report, Karar C needs the level),
    // and so may an altitude reading ("GPS'siz park": floor change), so they are synced
    // before reducing as well.
    switch event {
    case .wake, .tick:
      // Accepted car devices may not be loaded yet (database locked at launch).
      loadCarDevicesIfNeeded()
      syncCarLinkLevel(now: now)
      syncPedometerAvailability(now: now)
      // "Kurtarma": keeps the mark current while motion access is refused, also if the app is
      // never opened in that time.
      if case .wake = event, Self.motionDenied { scanForMissedTrips(now: now) }
    case .motion(.walking, _), .motion(.running, _), .altitude, .locationSignal, .steps, .stopSteps, .shortTrip:
      syncCarLinkLevel(now: now)
      syncPedometerAvailability(now: now)
    case .motion, .carLink:
      syncPedometerAvailability(now: now)
    case .location, .pedometerAvailability:
      break
    }
    let step = shortTrip.admit(
      event, state: state, now: now,
      motionAvailable: MotionSensor.isAvailable && MotionSensor.authorizationStatus == .authorized,
      config: reducer.config)
    if step == .hold || step == .holdAndQuery {
      noteSessionFix(event)
      if step == .holdAndQuery { queryShortTrip(now: now) }
      return
    }
    let effects = reduceAndApply(event, now: now)
    if step == .reduceAndQuery { queryShortTrip(now: now) }
    if case .tick = event { purgeExpiredRoutes(now: now, force: false) }
    // After reducing: only a GPS start (IDLE/PARKED → MAYBE_DRIVING creates the state with
    // carLink=false, so the level is unknown until it exists). The route read here is also
    // written to the sensor trace (`route`, reason gpsStart).
    if effects.contains(.startGPS) {
      syncCarLinkLevel(now: now, traceReason: .gpsStart)
    }
  }

  private func noteSessionFix(_ event: DetectionEvent) {
    guard case let .location(sample) = event else { return }
    if sample.speed >= 0 { sessionMaxSpeed = max(sessionMaxSpeed ?? 0, sample.speed) }
    if RestGeofencePolicy.hasUsableAccuracy(sample, source: .gpsSessionEnd) { lastSessionFix = sample }
    parkElevation.addFix(sample, goodAccuracy: reducer.config.goodAccuracy)
  }

  @discardableResult
  private func reduceAndApply(_ event: DetectionEvent, now: Date) -> [Effect] {
    recorder.record(event, at: now) // only while the "Sensör kaydı" switch is on
    if case .wake(.visit) = event { heldArrival = nil } // departure (arrivals are not wakes)
    let old = state
    let (next, effects) = reducer.reduce(state, event, now: now)
    state = next
    let splitting = effects.isShortStopSplit
    // Before this event's fix: it is taken after the walking start, or belongs to the next trip.
    let elevation = parkElevation.elevation(from: old, event: event, effects: effects, now: now)
    if splitting { parkElevation.beginNextTrip() }
    noteSessionFix(event)
    let decisions = DecisionLogRules.transition(
      from: old, to: next, event: event, effects: effects, leftRestGeofence: leftRestGeofence,
      maxSpeed: sessionMaxSpeed, shortTrip: shortTrip, config: reducer.config, now: now)
    // `apply` notes the written trip and park; a trip that begins after a short stop follows them.
    if !splitting { note(decisions, now: now) }
    settlePendingParkNote(effects: effects)
    let parkGeofenceSet = apply(effects, parkElevation: elevation, now: now)
    if splitting { note(decisions, now: now) }
    // The GPS session is over (trip ended or never confirmed): its devices are written.
    if !state.isGPSState {
      sessionDevices.removeAll()
      if old.isGPSState { shortTrip.reset() } // its fixes are not kept while resting
      if old.isGPSState, !parkGeofenceSet {
        // The session's own last fix is the more precise one; else the arrival held meanwhile.
        let placed = lastSessionFix.map { placeRestGeofence($0, source: .gpsSessionEnd, now: now) } ?? false
        if !placed, let held = heldArrival,
           let place = RestGeofencePolicy.place(ofHeld: held, lastFix: lastSessionFix, now: now) {
          placeRestGeofence(place, source: .visitArrival, now: now)
        }
      }
      heldArrival = nil
      lastSessionFix = nil
      sessionMaxSpeed = nil
      sessionStationary = false
    }
    recordRoute(event, now: now)
    // A short stop ("Kısa durak") ends one trip and begins the next while the state name stays
    // DRIVING: persist right away (state.json must not keep the closed trip's id) and notify
    // observers so the history refreshes.
    let tripChanged = effects.contains { $0.isEndTrip || $0.isBeginTrip }
    didUpdateState(from: old, cause: event.typeName, now: now, forceNotify: tripChanged)
    return effects
  }

  /// "Otopark notu": before `effects` are applied, so `saveParking` only finds a note that belongs
  /// to the park it writes. `state` is already the next one, `tripID` still the old trip.
  private func settlePendingParkNote(effects: [Effect]) {
    dispatchPrecondition(condition: .onQueue(queue))
    noteGoesToPark = false
    guard let place = pendingNotePlace else { return }
    let keeps = PendingParkNoteRule.keepsNote(of: place, to: state, effects: effects)
    noteGoesToPark = keeps && effects.contains(where: \.isSaveParking)
    // Not cleared (e.g. disk full): decided again with the next event.
    let cleared = keeps || tripID.map(clearPendingParkNote) ?? true
    if (!keeps && cleared) || effects.contains(where: \.isEndTrip) { pendingNotePlace = nil }
  }

  /// false: the note is still there. A deferred write (database locked) counts as done.
  private func clearPendingParkNote(tripID: Int64) -> Bool {
    do { try store.clearPendingParkNote(tripID: tripID) } catch {
      log.error("store.clearPendingParkNote failed (\(Self.storeErrorName(error), privacy: .public))")
      return (error as? StoreError) == .unavailable
    }
    return true
  }

  /// Route recording, after the effects (a confirming fix has just begun the trip; a closing
  /// event has already flushed and ended it). Only fixes whose reduction left the state in
  /// DRIVING are offered: walking / MAYBE_PARKED fixes never become route points (park point
  /// consistency, see `RouteSampler`). The reducer is not affected in any way.
  private func recordRoute(_ event: DetectionEvent, now: Date) {
    if case let .location(sample) = event, case let .driving(trip) = state {
      if trip.pendingStop != nil {
        heldRouteFixes.append(sample)
        if heldRouteFixes.count > Self.maxHeldRouteFixes { heldRouteFixes.removeFirst() }
      } else {
        // After a split: the held fixes belong to the new trip (route begun in `apply`).
        releaseHeldRouteFixes()
        route.offer(sample, driving: true)
      }
    }
    if route.shouldFlush(now: now) { flushRoute() }
  }

  /// Offers the held fixes (pending short stop) to the current route, oldest first.
  private func releaseHeldRouteFixes() {
    guard !heldRouteFixes.isEmpty else { return }
    for fix in heldRouteFixes { route.offer(fix, driving: true) }
    heldRouteFixes.removeAll()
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
  /// next tick / start. Logs counts only. Also runs the sensor trace retention.
  private func purgeExpiredRoutes(now: Date, force: Bool) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard force || RoutePurgeSchedule.isDue(lastRun: retentionSettings.lastPurgeAt, now: now) else { return }
    // Sensor trace retention (14 days) and switch expiry run on the same daily schedule, so a
    // process that lives for weeks without a restart still prunes (security review). No database.
    recorder.prepare(now: now)
    decisionLog.prune(now: now)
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
  /// The level is `CarLinkRule.isConnected`: `.carAudio` or an accepted car device.
  /// `traceReason`: also write the route to the sensor trace (GPS start).
  private func syncCarLinkLevel(now: Date, traceReason: AudioRouteTrace.Reason? = nil) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let known = state.knownCarLinkLevel else { return }
    let snapshot = carLink.refresh()
    if let traceReason { recorder.recordRoute(snapshot.trace(traceReason), at: now) }
    noteDevices(snapshot)
    let level = snapshot.connected
    guard level != known else { return }
    reduceAndApply(.carLink(connected: level), now: now)
  }

  /// "Adım şartı" (DECISIONS "GPS'siz park"): the reducer needs to know whether CMPedometer
  /// can count steps (available AND authorized) to require steps for a park without car link.
  /// Fed as a normal, recorded event to an open trip (DRIVING / MAYBE_PARKED) when it differs
  /// from what the trip believes (nil after a trip begins or in an older state). Not on
  /// location fixes (1 Hz); a walking report, wake and tick always sync it before reducing,
  /// so it is known before any park decision. Permission can change in Settings any time.
  private func syncPedometerAvailability(now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let known = state.knownPedometerAvailability else { return }
    let available = PedometerSensor.isAvailable && PedometerSensor.isAuthorized
    guard known != .some(available) else { return }
    reduceAndApply(.pedometerAvailability(available: available), now: now)
  }

  /// Every route-change notification (the level itself arrives separately as a `.carLink`
  /// event from the sensor). Sensor trace + the trip's Bluetooth devices.
  private func routeChanged(_ snapshot: AudioRouteSnapshot, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    recorder.recordRoute(snapshot.trace(.change), at: now) // only while recording is on
    noteDevices(snapshot)
  }

  // MARK: Car devices (docs/DECISIONS.md "Araç Bluetooth'u")

  /// Remembers the Bluetooth audio devices of the route while a GPS session runs, and writes
  /// new ones to the open trip right away (so they survive a process death mid-trip).
  private func noteDevices(_ snapshot: AudioRouteSnapshot) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard state.isGPSState else { return }
    var added: [BluetoothAudioDevice] = []
    for device in snapshot.bluetoothDevices where sessionDevices[device.uid] == nil {
      sessionDevices[device.uid] = device.name
      added.append(device)
    }
    if !added.isEmpty, state.hasOpenTrip, let tripID { writeTripDevices(added, tripID: tripID) }
  }

  private func writeTripDevices(_ devices: [BluetoothAudioDevice], tripID: Int64) {
    // Provisional (negative) ids belong to a buffered trip: the database is locked anyway.
    guard !devices.isEmpty, tripID > 0 else { return }
    do { try store.recordTripBluetoothDevices(devices, tripID: tripID) } catch {
      log.error("store.recordTripBluetoothDevices failed (\(Self.storeErrorName(error), privacy: .public))")
    }
  }

  private var sessionDeviceList: [BluetoothAudioDevice] {
    sessionDevices.map { BluetoothAudioDevice(uid: $0.key, name: $0.value) }
  }

  /// Reads the accepted devices and hands them to the sensor (which re-evaluates the route
  /// and emits `.carLink` if the level changed). Count only in the log.
  private func loadCarDevicesIfNeeded() {
    dispatchPrecondition(condition: .onQueue(queue))
    guard !carDevicesLoaded else { return }
    reloadCarDevices()
  }

  private func reloadCarDevices() {
    do {
      let ids = Set(try store.carDevices(state: .accepted).map(\.uid))
      carDevicesLoaded = true
      carLink.setAcceptedDevices(ids)
      log.info("accepted car devices: \(ids.count, privacy: .public)")
    } catch {
      log.debug("car devices not loaded (\(Self.storeErrorName(error), privacy: .public))")
    }
  }

  /// "Bu senin araban mı?" answer. `true`: the device counts as a car link from now on,
  /// also for the running trip if it is connected right now (the sensor emits `.carLink`).
  /// `false`: never suggested again. Observers get the current state name afterwards, so the
  /// UI refreshes. `completion` runs on the engine queue. Never logs the id or the name.
  public func answerCarDevice(uid: String, isCar: Bool, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    queue.async {
      let fallbackName = self.carLink.snapshot?.bluetoothDevices.first(where: { $0.uid == uid })?.name
      let result = Result<Void, Error> {
        _ = try self.store.answerCarDevice(uid: uid, isCar: isCar, fallbackName: fallbackName, now: Date())
      }
      if case .success = result {
        self.log.info("car device answered (\(isCar ? "accepted" : "rejected", privacy: .public))")
        self.reloadCarDevices()
        self.notifyObservers()
      }
      completion(result)
    }
  }

  /// Forgets the answer (Ayarlar → kaldır). A removed accepted device stops counting as car
  /// link (the sensor emits `.carLink(false)` if it was the only link).
  public func removeCarDevice(uid: String, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    queue.async {
      let result = Result<Void, Error> { try self.store.removeCarDevice(uid: uid) }
      if case .success = result {
        self.log.info("car device removed")
        self.reloadCarDevices()
        self.notifyObservers()
      }
      completion(result)
    }
  }

  private func notifyObservers() {
    dispatchPrecondition(condition: .onQueue(queue))
    let name = state.name
    observers.values.forEach { $0(name) }
  }

  private func restore() {
    dispatchPrecondition(condition: .onQueue(queue))
    let now = Date()
    note(.engineStarted, at: now)
    let persisted = stateFile.load()
    // Recorded so a field trace replays across the relaunch (TraceReplayer runs the same policy).
    recorder.recordRestore(persisted ?? PersistedDetectionState(state: .idle, savedAt: now), at: now)
    let (restored, effects) = StateRestorePolicy.restore(persisted, now: now, reducer: reducer)
    state = restored
    // Too old to resume: given up without this process having seen a speed or asked the history.
    if case .maybeDriving = persisted?.state, !restored.isGPSState {
      note([DecisionLogRules.driveNotConfirmed(maxSpeed: nil, config: reducer.config, now: now)], now: now)
    }
    // The app did not run while the trip ended.
    if effects.contains(where: \.isEndTrip), !effects.contains(where: \.isSaveParking) {
      note(.parkSkippedInterrupted, at: now)
    }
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
    // "Otopark notu": a note the restored trip may still have.
    if let tripID, let old = persisted?.state {
      pendingNotePlace = PendingParkNoteRule.place(of: old)
      if pendingNotePlace == nil { _ = clearPendingParkNote(tripID: tripID) }
      settlePendingParkNote(effects: effects)
    }
    // Route retention at every engine start (also a background relaunch without JS).
    purgeExpiredRoutes(now: now, force: true)
    log.info("restored state \(restored.name, privacy: .public) (persisted: \(persisted?.state.name ?? "none", privacy: .public))")
    apply(effects, now: now)
    didUpdateState(from: .idle, cause: "restore", now: now, forceNotify: true)
    // Accepted car devices before the first level sync, so a resumed trip sees a connected
    // car Bluetooth device right away (fails harmlessly while the database is locked;
    // retried at wake / tick).
    loadCarDevicesIfNeeded()
    if effects.contains(.startGPS) { syncCarLinkLevel(now: now, traceReason: .gpsStart) }
    // A restored open trip (older state: availability unknown) learns it before the first
    // park decision ("Adım şartı").
    syncPedometerAvailability(now: now)
    scanForMissedTrips(now: now)
  }

  // MARK: Effects

  /// Returns whether the park geofence was moved to a new park. `parkElevation`: measured height
  /// of the park in `effects`, noted only if that park is written now.
  @discardableResult
  private func apply(_ effects: [Effect], parkElevation elevation: Double? = nil, now: Date) -> Bool {
    dispatchPrecondition(condition: .onQueue(queue))
    var parkGeofenceSet = false
    // endTrip and saveParking come together (reducer: stopGPS, endTrip, saveParking,
    // setGeofence); saveParking must still see the trip that endTrip just closed.
    // A short stop ("Kısa durak") appends beginTrip to the same list (GPS stays on):
    // endTrip flushes and closes the old route, saveParking / setGeofence use `closedTripID`
    // (beginTrip comes after them), then beginTrip opens the new row and route, so the fix that
    // caused the split is recorded into the new trip (`recordRoute` runs after `apply`).
    // `lastTripEndedAt` (set by endTrip) bounds the new trip's Core Motion start refinement.
    var closedTripID: Int64?
    var closedTripStatus: TripStatus?
    // Karar D: the park geofence moves only when a new park is written. When the store keeps
    // a higher-confidence park instead (ParkingPolicy), the geofence stays where it is. A
    // deferred write (database unavailable) still moves it: the park was detected.
    // An unlinked park (uncertain trip, "Bağlantısız park") moves it too, as a wake source
    // only (22 Dec 2026): the most recent park owns the single park condition.
    var parkingRejected = false
    // A short-stop split ends and begins a trip in one list: held fixes go to the new trip.
    let splitting = effects.isShortStopSplit
    // "Çok kısa yolculuk": begins and ends here, written as one closed row at endTrip.
    let wholeTrip = effects.isWholeTrip
    for effect in effects {
      log.debug("effect \(effect.logName, privacy: .public)")
      switch effect {
      case .startGPS:
        sessionStationary = false
        parkElevation.reset()
        altimeter.start()
        onMain { $0.startGPS() }
      case .stopGPS:
        altimeter.stop()
        parkElevation.reset()
        onMain { $0.stopGPS() }
      case let .beginTrip(startedAt, startPoint):
        pendingTripStart = nil
        // The car moves again: a "park yerin kaydedildi" notification is stale now, also one
        // still waiting for a deferred write (its replay may even run inside beginTrip below).
        parkNotifier.remove()
        deferredParkNotification.cancel()
        heldArrival = nil
        onMain { $0.clearRestGeofence() }
        // After a short-stop split the session list was handed to the closed trip and
        // cleared; the devices in the route right now belong to the new trip.
        if let devices = carLink.snapshot?.bluetoothDevices {
          for device in devices where sessionDevices[device.uid] == nil { sessionDevices[device.uid] = device.name }
        }
        if wholeTrip {
          // No route and no start refinement: both times already come from the motion history.
          tripID = nil
          route.reset()
          pendingTripStart = startedAt
          continue
        }
        do {
          let id = try store.beginTrip(startedAt: startedAt)
          tripID = id
          route.begin(tripID: id)
          // "Başlangıç noktası": the departure park chosen by the reducer is the first route
          // point (the confirming fix is offered right after `apply`, in `recordRoute`).
          if let startPoint, route.seedStart(startPoint, before: heldRouteFixes.first?.timestamp) { log.info("route starts at the departure park") }
          writeTripDevices(sessionDeviceList, tripID: id) // seen since MAYBE_DRIVING
          refineTripStart(tripID: id, reducerStart: startedAt, confirmedAt: now)
        } catch {
          tripID = nil
          route.reset() // no trip row: this trip is saved without a route (saveClosedTrip)
          pendingTripStart = startedAt
          noteStoreFailure(error, at: now)
          log.error("store.beginTrip failed (\(Self.storeErrorName(error), privacy: .public)); written at endTrip")
        }
      case let .setTripStartPoint(startPoint):
        // Deferred "Başlangıç noktası": the fix that decided it is offered right after `apply`.
        // No route (trip row not written) or a route that already has points: not taken.
        if route.seedStart(startPoint) { log.info("route starts at the departure park (deferred)") }
      case let .endTrip(status, endedAt):
        if tripID == nil, let start = pendingTripStart {
          // A very short trip, or beginTrip could not write (e.g. locked since reboot): write
          // the whole trip now.
          // While the database is still unavailable the store buffers it and returns a
          // provisional id; the park below is buffered with that id and linked at replay.
          do {
            let id = try store.saveClosedTrip(startedAt: start, detectedAt: start, endedAt: endedAt, status: status)
            closedTripID = id
            if wholeTrip { note(.shortTripRecorded, at: now) }
            // Provisional id: noted when the buffer is replayed.
            if id > 0 { note(StoreWriteResult.trip(status, written: true).logCode, at: now) }
          } catch {
            closedTripID = nil
            noteStoreFailure(error, at: now)
            log.error("store.saveClosedTrip failed (\(Self.storeErrorName(error), privacy: .public))")
          }
        } else {
          // Last route points first: endTrip computes the distance from the stored route.
          // Fixes held for a pending short stop that never split belong to this trip.
          if !splitting { releaseHeldRouteFixes() }
          flushRoute()
          do {
            // Any other note still in the row is dropped, never given to this park.
            try store.endTrip(
              tripID: tripID, status: status, endedAt: endedAt, parkFollows: noteGoesToPark)
            // Without an id (its row was never written before a relaunch) nothing was stored.
            note(StoreWriteResult.trip(status, written: tripID != nil).logCode, at: now)
          } catch {
            noteStoreFailure(error, at: now)
            log.error("store.endTrip failed (\(Self.storeErrorName(error), privacy: .public))")
          }
          closedTripID = tripID
        }
        closedTripStatus = status
        // Devices of the whole GPS session (insert or ignore: the ones already written while
        // driving are skipped). Not for a provisional id (database locked).
        if let closedTripID { writeTripDevices(sessionDeviceList, tripID: closedTripID) }
        // Written: a trip that begins in the same effect list (short stop) starts a new list.
        sessionDevices.removeAll()
        pendingTripStart = nil
        tripID = nil
        route.reset()
        if !splitting { heldRouteFixes.removeAll() }
        lastTripEndedAt = endedAt
      case let .saveParking(point):
        if closedTripStatus == .uncertain, (closedTripID ?? tripID) == nil {
          // An unlinked park is only meaningful with its trip (the uncertain status marks it
          // "Olası park"); without a trip row it would look like a normal park. Dropped.
          parkingRejected = true
          note(.parkNotSaved, at: now)
          log.info("unlinked parking dropped (no trip row)")
          continue
        }
        do {
          let outcome = try store.saveParking(point, tripID: closedTripID ?? tripID)
          parkingRejected = !outcome.wasWritten
          let result = StoreWriteResult.parking(
            point.confidence, unlinked: closedTripStatus == .uncertain, outcome: outcome,
            accuracy: point.location.accuracy)
          note(result.logCode, value: result.logValue, at: now)
          if outcome.wasWritten, let elevation { note(.parkElevation, value: elevation, at: now) }
          log.info("parking \(outcome.rawValue, privacy: .public)")
          // "Park bildirimi": automatic park only (manual pins are manual edits, not effects),
          // not for a short-stop split (the next trip began in the same list).
          // Texts in the device language from the app bundle (`<lang>.lproj/Localizable.strings`,
          // written by Expo prebuild from locales/*.json), read natively so it works without JS.
          if let content = ParkNotificationPolicy.content(
            for: point, outcome: outcome, splitting: splitting, enabled: parkNotificationSettings.enabled,
            strings: .localized(in: .main)) {
            parkNotifier.post(content)
          }
        } catch {
          noteStoreFailure(error, at: now)
          log.error("store.saveParking failed (\(Self.storeErrorName(error), privacy: .public))")
          // Deferred (database locked, buffered by the store): announced only if the replay
          // writes it (`handleDeferredParking`). Any other failure: nothing was written.
          if (error as? StoreError) == .unavailable {
            deferredParkNotification.deferred(point, splitting: splitting)
          }
        }
      case let .setGeofence(center, radius):
        if parkingRejected {
          log.info("geofence kept (parking not written)")
          continue
        }
        parkGeofenceSet = true
        heldArrival = nil
        onMain {
          $0.setGeofence(center: center, radius: radius)
          $0.clearRestGeofence()
        }
      case .clearGeofence:
        onMain { $0.clearGeofence() }
      case let .startAltimeter(since):
        altimeter.startReporting()
        pedometer.start(from: since)
      case .stopAltimeter:
        altimeter.stopReporting()
        pedometer.stop()
      case let .queryStopSteps(since):
        // Always answered; without an answer from Core Motion the reducer stops waiting itself.
        pedometer.queryCount(from: min(since, now), to: now) { [weak self] count in
          self?.send(.stopSteps(since: since, count: count))
        }
      }
    }
    return parkGeofenceSet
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

  // MARK: Park notification (docs/DECISIONS.md "Park bildirimi")

  /// "Park bildirimi" setting (UserDefaults, default true). Thread-safe.
  public var parkNotificationsEnabled: Bool {
    get { parkNotificationSettings.enabled }
    set {
      parkNotificationSettings.enabled = newValue
      if !newValue { parkNotifier.remove() }
    }
  }

  /// Notification authorization: "notDetermined" | "denied" | "authorized" | "provisional".
  /// `completion` runs on the notification center's queue.
  public func notificationAuthorization(completion: @escaping @Sendable (String) -> Void) {
    parkNotifier.authorization(completion: completion)
  }

  /// System prompt (alert + sound). UI only (foreground); the engine never asks by itself.
  public func requestNotificationAuthorization(completion: @escaping @Sendable (String) -> Void) {
    parkNotifier.requestAuthorization(completion: completion)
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
  /// 4. CLMonitor park and rest conditions (`lastPark`, `rest`) removed, awaited and verified: the completion
  ///    is called only after the monitor answered; without a monitor (no location
  ///    permission) the step succeeds (`GeofenceClearPolicy`),
  /// 5. the "Sensör kaydı" switch is turned off too (security review S5), which deletes `traces/`,
  /// 6. the delivered / pending park notification is removed ("gönderilmiş park bildirimi
  ///    kaldırılır"), a post still in flight or waiting for a deferred write is cancelled;
  ///    no failure is reported for it (the notification center gives no result),
  /// 7. the "Kurtarma" mark is set to now, the list of deleted trips is emptied and a motion
  ///    query in flight is dropped (done first, with step 1), so deleted trips are not found
  ///    again. A failure is reported as `stateFile`,
  /// 8. the "Karar günlüğü" is emptied (memory and file, after step 2) and entries still on
  ///    their way are dropped. A failure is reported as `stateFile`.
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
      self.heldRouteFixes.removeAll()
      self.pendingTripStart = nil
      self.lastTripEndedAt = nil
      self.lastPersistAt = nil
      self.sessionDevices.removeAll()
      self.sessionMaxSpeed = nil
      self.leftRestGeofence = false
      self.pendingNotePlace = nil
      self.noteGoesToPark = false
      self.lastSessionFix = nil // an old point must not come back as a rest geofence
      self.heldArrival = nil
      self.lastRestPlacementAfterGPS = nil
      self.missedTripGeneration += 1
      self.shortTrip.reset()
      if !self.saveMissedTripLedger(MissedTripLedger(mark: Date())) { stateFileFailed = true }
      if old.isGPSState { self.onMain { $0.stopGPS() } }
      self.altimeter.stop() // no-op unless it was a GPS state
      self.parkElevation.reset()
      self.pedometer.stop() // no-op unless it was MAYBE_PARKED

      // 2. Database.
      do { try self.store.deleteAllHistory() } catch { databaseFailed = true }

      // 3. state.json.
      do { try self.stateFile.delete() } catch { stateFileFailed = true }
      // 8. Decision log.
      self.decisionLogGeneration += 1
      do { try self.decisionLog.deleteAll() } catch { stateFileFailed = true }

      // 5. Traces (before the asynchronous step 4): the recording switch goes off too
      //    (security review S5), which deletes `traces/`.
      do { try self.recorder.setEnabled(false, now: Date()) } catch { tracesFailed = true }
      // 6. A delivered park notification refers to a park that no longer exists; a post still
      //    in flight is cancelled too (ParkNotifier gate), and so is one waiting for a
      //    deferred write (the store dropped its buffer in step 2).
      self.parkNotifier.remove()
      self.deferredParkNotification.cancel()

      if old.name != self.state.name {
        self.updateTickTimer()
        let name = self.state.name
        self.snapshotLock.lock(); self._stateName = name; self.snapshotLock.unlock()
        self.observers.values.forEach { $0(name) }
      }

      // 4. Park and rest geofences on the main actor, FIFO after the stopGPS above; completes after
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
            // Engine not started: this process never opened the monitor. A condition from an
            // earlier process is removed when the monitor opens.
            LocationSensor.clearPending = true
            finish(.monitorUnavailable)
            return
          }
          location.clearGeofenceVerified { finish($0) }
        }
      }
    }
  }

  // MARK: Sensor recording (docs/DECISIONS.md "Saha sensör kaydı")

  /// "Sensör kaydı" switch, on the engine queue (ordered with recording). On: records for 7
  /// days and writes the current state as a `restore` record first, so a trace begun mid-trip
  /// replays from the right state (IDLE / PARKED: name only, no coordinates). Off: stops and
  /// deletes `traces/`; `.failure` only when that deletion failed (the switch is off anyway).
  /// `completion` runs on the engine queue. Never logs paths.
  public func setTraceRecording(_ enabled: Bool, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    queue.async {
      let now = Date()
      let result = Result<Void, Error> { try self.recorder.setEnabled(enabled, now: now) }
      if case .failure = result { self.log.error("trace deletion failed") }
      if enabled {
        self.recorder.recordRestore(
          PersistedDetectionState(state: self.state, savedAt: now, tripID: self.tripID, lastTripEndedAt: self.lastTripEndedAt),
          at: now)
      }
      completion(result)
    }
  }

  /// "Kayıtları sil": deletes `traces/` without touching the switch (if recording is on, the
  /// next event starts a new file). `.failure` when the directory could not be removed.
  /// `completion` runs on the engine queue. Never logs paths.
  public func deleteTraces(completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
    queue.async {
      let result = Result<Void, Error> { try self.recorder.deleteAll() }
      if case .failure = result { self.log.error("trace deletion failed") }
      completion(result)
    }
  }

  // MARK: Car audio probe (docs/DECISIONS.md "CarPlay denemesi")

  /// "Araç sesini dene": see `CarAudioProbe`. Runs on `probeQueue`; the car link sensor is
  /// paused meanwhile and re-reads the route afterwards (a real change during the probe is then
  /// reported normally). `completion` runs on `probeQueue`. Port kinds only, nothing logged.
  func probeCarAudio(completion: @escaping @Sendable (CarAudioProbe.Result) -> Void) {
    probeQueue.async {
      self.carLink.pause()
      let result = CarAudioProbe.run()
      self.carLink.resume()
      completion(result)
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
  /// - if the geofence park changed (`ManualEditResult.geofenceParking`: the newest park, also
  ///   an unlinked one as a wake source, 22 Dec 2026), the park geofence moves to it, or is
  ///   removed when there is none (DECISIONS: "geofence ona taşınır ya da kalkar");
  /// - a resting state follows the store: PARKED takes the new current park (or becomes IDLE
  ///   when none is left), so `state.json` never keeps a deleted / corrected point; IDLE
  ///   becomes PARKED after a manual park; MAYBE_DRIVING refreshes its `departure` the same way
  ///   (`ManualEditStatePolicy`), so a deleted / corrected park is neither restored to PARKED
  ///   by an unconfirmed wake nor used as the trip's start point. The reducer only reads the
  ///   park as a start point candidate (IDLE and PARKED reduce alike otherwise), so detection is unaffected; this is the same kind of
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
        self.log.info("manual edit \(edit.logName, privacy: .public): ok (current park changed: \(value.currentParkingChanged, privacy: .public), geofence park changed: \(value.geofenceParkingChanged, privacy: .public))")
      case let .failure(error):
        let reason = (error as? ManualEditError)?.rawValue ?? Self.storeErrorName(error)
        self.log.info("manual edit \(edit.logName, privacy: .public) refused (\(reason, privacy: .public))")
      }
      completion(result)
    }
  }

  private func afterManualEdit(_ result: ManualEditResult, edit: ManualEdit, now: Date) {
    dispatchPrecondition(condition: .onQueue(queue))
    shortTrip.invalidateQuery() // it was judged against the parks and trips before the edit
    if let trip = result.deletedTrip { rememberDeletedTrip(trip, now: now) }
    // The rest geofence may mark where the deleted trip ended.
    if result.deletedNewestTrip {
      heldArrival = nil
      onMain { $0.clearRestGeofence() }
    }
    let manualPark: Bool = { if case .setManualParking = edit { return true } else { return false } }()
    if manualPark { note(.parkSetManually, value: result.correctedMeters, at: now) }
    if result.geofenceParkingChanged {
      if let park = result.geofenceParking {
        let center = park.parkPoint.location
        let radius = reducer.config.geofenceRadius
        if manualPark { heldArrival = nil }
        onMain {
          $0.setGeofence(center: center, radius: radius)
          // A new park; falling back to an older one (delete) keeps the rest geofence.
          if manualPark { $0.clearRestGeofence() }
        }
      } else {
        onMain { $0.clearGeofence() }
      }
    }
    let old = state
    // PARKED / IDLE / MAYBE_DRIVING (its `departure`) follow the store, so a deleted or
    // corrected park is never restored to PARKED nor used as the next trip's start point.
    state = ManualEditStatePolicy.state(
      after: state, currentParking: result.currentParking?.parkPoint, manualPark: manualPark)
    if state != old {
      // Forced: PARKED → PARKED with another point must still be persisted (state.json).
      didUpdateState(from: old, cause: "manualEdit", now: now, forceNotify: true)
    }
  }

  /// "Otopark notu": on the engine queue, ordered with every other store write. Neither the state
  /// nor a geofence changes. `completion` runs on that queue. Logs the outcome only, never the
  /// text or the id.
  public func setParkingNote(
    parkingID: Int64, note text: String?, completion: @escaping @Sendable (Result<Void, Error>) -> Void
  ) {
    queue.async {
      let result = Result<Void, Error> { try self.store.setParkingNote(parkingID: parkingID, note: text) }
      self.logParkNote(result)
      completion(result)
    }
  }

  /// The same for the park of a trip; in MAYBE_PARKED also before that park is written (the note
  /// then waits in the open trip, see `settlePendingParkNote`).
  public func setTripParkingNote(
    tripID id: Int64, note text: String?, completion: @escaping @Sendable (Result<Void, Error>) -> Void
  ) {
    queue.async {
      let place: LocationSample? = {
        guard id == self.tripID, case let .maybeParked(_, candidate, _) = self.state else { return nil }
        return candidate
      }()
      let result = Result<Void, Error> {
        try self.store.setTripParkingNote(tripID: id, note: text, beingParked: place != nil)
      }
      if case .success = result, let place { self.pendingNotePlace = place }
      self.logParkNote(result)
      completion(result)
    }
  }

  private func logParkNote(_ result: Result<Void, Error>) {
    switch result {
    case .success:
      log.info("park note: ok")
    case let .failure(error):
      let reason = (error as? ParkingNoteError)?.rawValue ?? Self.storeErrorName(error)
      log.info("park note refused (\(reason, privacy: .public))")
    }
  }

  /// Which step of history deletion failed (no paths, no error text).
  /// `geofence`: the monitor is open but still lists `lastPark` or `rest` after removal.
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
    var restGeofenceActive = false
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
      restGeofenceActive = location.restGeofenceActive
    }
    // Class method that Apple warns against calling on the main thread.
    let servicesEnabled = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
      queue.async { cont.resume(returning: CLLocationManager.locationServicesEnabled()) }
    }
    locationInfo["servicesEnabled"] = servicesEnabled
    // Route kind and flag only, never device names / ids.
    let audioRoute = carLink.snapshot

    return [
      "engine": [
        "started": isStarted,
        "state": stateName,
        "gpsActive": gpsActive,
        "gpsRequested": gpsRequested,
        "geofenceActive": geofenceActive,
        "restGeofenceActive": restGeofenceActive,
        "carLinkConnected": carLink.isConnected,
        "traceRecording": TraceRecorder.status(now: Date()).enabled,
      ] as [String: Any],
      "carLink": [
        "route": (audioRoute?.routeKind ?? .other).rawValue,
        "knownCarConnected": audioRoute?.knownCarConnected ?? false,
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

  /// Pedometer availability an open trip believes in: `.some(nil)` = unknown yet; nil outside
  /// an open trip (not tracked).
  var knownPedometerAvailability: Bool?? {
    switch self {
    case let .driving(trip): return .some(trip.pedometerAvailable)
    case let .maybeParked(trip, _, _): return .some(trip.pedometerAvailable)
    case .idle, .maybeDriving, .parked: return nil
    }
  }

  /// Car link level the state believes in; nil where the reducer does not track it.
  var knownCarLinkLevel: Bool? {
    switch self {
    case let .maybeDriving(_, carLink, _): return carLink
    case let .driving(trip): return trip.carLinkConnected
    case let .maybeParked(trip, _, _): return trip.carLinkConnected
    case .idle, .parked: return nil
    }
  }
}

extension Effect {
  var logName: String {
    switch self {
    case .startGPS: return "startGPS"
    case .stopGPS: return "stopGPS"
    case .beginTrip(_, let start): return start == nil ? "beginTrip" : "beginTrip(fromPark)"
    case .setTripStartPoint: return "setTripStartPoint"
    case .endTrip(let status, _): return "endTrip(\(status.rawValue))"
    case .saveParking(let p): return "saveParking(\(p.confidence.rawValue))"
    case .setGeofence: return "setGeofence"
    case .clearGeofence: return "clearGeofence"
    case .startAltimeter: return "startAltimeter"
    case .stopAltimeter: return "stopAltimeter"
    case .queryStopSteps: return "queryStopSteps"
    }
  }
}
