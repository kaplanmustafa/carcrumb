import ExpoModulesCore

// Bridge only. Detection runs in Swift (DetectionEngine) even when JS is not loaded
// (background wake, started by DetectionAppDelegateSubscriber). JS listens to events and
// queries state/diagnostics. Only the history reads (parks, trip routes) return
// coordinates, for display; nothing here logs them.
//
// Keep in sync with src/CarCrumbDetection.types.ts and src/CarCrumbDetectionModule.ts.
public class CarCrumbDetectionModule: Module {
  private var observerToken: UUID?

  public func definition() -> ModuleDefinition {
    Name("CarCrumbDetection")

    Events("onStateChange")

    OnCreate {
      // Safety net if the app delegate subscriber did not run; start() is idempotent.
      DispatchQueue.main.async {
        MainActor.assumeIsolated { DetectionEngine.shared.start() }
      }
      // Observer runs on the engine queue; sendEvent is safe to call from any thread.
      self.observerToken = DetectionEngine.shared.addStateObserver { [weak self] name in
        self?.sendEvent("onStateChange", ["state": name])
      }
    }

    OnDestroy {
      if let token = self.observerToken {
        DetectionEngine.shared.removeStateObserver(token)
      }
    }

    Function("getState") { () -> String in
      DetectionEngine.shared.stateName
    }

    /// Resolves with "notDetermined" | "restricted" | "denied" | "whenInUse" | "always".
    AsyncFunction("requestWhenInUseAuthorization") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(await DetectionEngine.shared.requestWhenInUseAuthorization())
      }
    }

    AsyncFunction("requestAlwaysAuthorization") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(await DetectionEngine.shared.requestAlwaysAuthorization())
      }
    }

    /// Resolves with "notDetermined" | "restricted" | "denied" | "authorized".
    AsyncFunction("requestMotionAuthorization") { (promise: Promise) in
      DetectionEngine.shared.requestMotionAuthorization { status in
        promise.resolve(status)
      }
    }

    AsyncFunction("getDiagnostics") { (promise: Promise) in
      Task { @MainActor in
        promise.resolve(await DetectionEngine.shared.diagnostics())
      }
    }

    // MARK: History (SQLite; Swift is the only writer, these only read)
    //
    // Parks contain coordinates: they go to JS for display ("Arabam nerede", map link) and are
    // never logged on either side. Store reads run on the engine queue.

    /// Current park or null. Rejects with ERR_STORE_UNAVAILABLE before the first unlock.
    AsyncFunction("getLastParking") { (promise: Promise) in
      DetectionEngine.shared.readStore({ try $0.lastParking() }) { result in
        switch result {
        case let .success(parking):
          if let parking { promise.resolve(BridgeValues.parking(parking)) } else { promise.resolve(NSNull()) }
        case let .failure(error):
          BridgeValues.reject(promise, error)
        }
      }
    }

    /// Up to 3 parks, current first (alternatives when the current one has low confidence).
    AsyncFunction("listRecentParkings") { (promise: Promise) in
      DetectionEngine.shared.readStore({ try $0.recentParkings() }) { result in
        switch result {
        case let .success(parkings): promise.resolve(parkings.map(BridgeValues.parking))
        case let .failure(error): BridgeValues.reject(promise, error)
        }
      }
    }

    /// Newest first. `limit` is a JS number: rounded to the nearest integer and clamped to
    /// 1...500 (non-finite → 50). Taken as Double so 10.5 or 1e3 never fail the conversion.
    AsyncFunction("listTrips") { (limit: Double, promise: Promise) in
      let clamped = limit.isFinite ? Int(min(max(limit.rounded(), 1), 500)) : 50
      DetectionEngine.shared.readStore({ try $0.trips(limit: clamped) }) { result in
        switch result {
        case let .success(trips): promise.resolve(trips.map(BridgeValues.trip))
        case let .failure(error): BridgeValues.reject(promise, error)
        }
      }
    }

    /// Route of one trip in route order ([] for an unknown trip, a trip without route, or a
    /// `tripId` that is not a non-negative integer). Contains raw coordinates: display only,
    /// never logged on either side.
    AsyncFunction("getTripRoute") { (tripId: Double, promise: Promise) in
      guard tripId.isFinite, tripId >= 0, tripId.rounded() == tripId, tripId < 9_007_199_254_740_992 else {
        promise.resolve([[String: Any]]())
        return
      }
      let id = Int64(tripId)
      DetectionEngine.shared.readStore({ try $0.tripRoute(tripID: id) }) { result in
        switch result {
        case let .success(points): promise.resolve(points.map(BridgeValues.routePoint))
        case let .failure(error): BridgeValues.reject(promise, error)
        }
      }
    }

    /// Deletes all history (docs/DECISIONS.md checklist, see DetectionEngine.deleteAllHistory).
    /// Resolves after the CLMonitor park condition is confirmed removed. Rejects with
    /// ERR_DELETE_HISTORY and the failed step ("database" | "stateFile" | "geofence" | "traces").
    AsyncFunction("deleteAllHistory") { (promise: Promise) in
      DetectionEngine.shared.deleteAllHistory { result in
        switch result {
        case .success: promise.resolve(NSNull())
        case let .failure(step): promise.reject("ERR_DELETE_HISTORY", step.rawValue)
        }
      }
    }

    // MARK: Manual edits (docs/DECISIONS.md "Manuel düzeltmeler")
    //
    // All resolve with `BridgeValues.editResult` ({ tripId, currentParking }) after the store
    // transaction committed and the geofence move was queued. Rejections: fixed code + fixed
    // English message (`BridgeValues.rejectEdit`), never ids, coordinates or paths.
    // Trip ids are JS numbers: anything that is not a non-negative integer rejects with
    // ERR_INVALID_ARGUMENT (nothing changed).

    /// true: "Bu benim aracımdı" (uncertain / recovered → confirmed, no park written retroactively).
    /// false: "Benim aracım değildi" (→ uncertain, the trip's park is deleted).
    AsyncFunction("setTripConfirmed") { (tripId: Double, confirmed: Bool, promise: Promise) in
      guard let id = BridgeValues.tripID(tripId) else { return BridgeValues.rejectInvalidArgument(promise) }
      DetectionEngine.shared.applyManualEdit(.setTripConfirmed(tripID: id, confirmed: confirmed)) {
        BridgeValues.settle(promise, $0)
      }
    }

    /// The user's park point ("Elle düzeltildi"): high confidence, source "manual".
    /// `tripId` omitted / null: attached to the newest trip only if it is closed, not
    /// uncertain and ended within the last 12 h. Given: attached to that trip, which must be
    /// the newest (ERR_NOT_NEWEST_TRIP otherwise). docs/DECISIONS.md "Elle park bağı".
    AsyncFunction("setManualParking") { (latitude: Double, longitude: Double, tripId: Double?, promise: Promise) in
      var id: Int64?
      if let tripId {
        guard let valid = BridgeValues.tripID(tripId) else { return BridgeValues.rejectInvalidArgument(promise) }
        id = valid
      }
      DetectionEngine.shared.applyManualEdit(.setManualParking(latitude: latitude, longitude: longitude, tripID: id)) {
        BridgeValues.settle(promise, $0)
      }
    }

    /// "Yolculuk ekle": a closed, confirmed trip with source "manual" and no route / park.
    /// Times in ms since 1970; distance in metres or null. Resolves with tripId = the new trip
    /// (currentParking unchanged). Rejects ERR_INVALID_TIME (times / distance), ERR_TRIP_OPEN
    /// (a trip is in progress), ERR_TRIP_OVERLAP. docs/DECISIONS.md "Konumsuz mod araçları".
    AsyncFunction("addManualTrip") { (startedAt: Double, endedAt: Double, distanceMeters: Double?, promise: Promise) in
      // Non-finite values become non-finite dates and are refused by ManualEdits.validateManualTrip.
      let edit = DetectionEngine.ManualEdit.addManualTrip(
        startedAt: Date(timeIntervalSince1970: startedAt / 1000),
        endedAt: Date(timeIntervalSince1970: endedAt / 1000),
        distanceMeters: distanceMeters)
      DetectionEngine.shared.applyManualEdit(edit) { BridgeValues.settle(promise, $0) }
    }

    /// Deletes the trip, its route and its park, permanently.
    AsyncFunction("deleteTrip") { (tripId: Double, promise: Promise) in
      guard let id = BridgeValues.tripID(tripId) else { return BridgeValues.rejectInvalidArgument(promise) }
      DetectionEngine.shared.applyManualEdit(.deleteTrip(tripID: id)) { BridgeValues.settle(promise, $0) }
    }

    /// Splits at `pointIndex`, the index of a point in `getTripRoute(tripId)` (not the first
    /// or the last). Resolves with tripId = the new second part.
    AsyncFunction("splitTrip") { (tripId: Double, pointIndex: Double, promise: Promise) in
      guard let id = BridgeValues.tripID(tripId) else { return BridgeValues.rejectInvalidArgument(promise) }
      guard pointIndex.isFinite, pointIndex >= 0, pointIndex.rounded() == pointIndex, pointIndex < 1_000_000_000 else {
        promise.reject("ERR_INVALID_SPLIT_POINT", "This point cannot split the trip.")
        return
      }
      DetectionEngine.shared.applyManualEdit(.splitTrip(tripID: id, pointIndex: Int(pointIndex))) {
        BridgeValues.settle(promise, $0)
      }
    }

    /// Merges two adjacent closed trips (either order). Resolves with tripId = the merged trip
    /// (the later one's id; the earlier id no longer exists).
    AsyncFunction("mergeTrips") { (firstId: Double, secondId: Double, promise: Promise) in
      guard let a = BridgeValues.tripID(firstId), let b = BridgeValues.tripID(secondId) else {
        return BridgeValues.rejectInvalidArgument(promise)
      }
      DetectionEngine.shared.applyManualEdit(.mergeTrips(a, b)) { BridgeValues.settle(promise, $0) }
    }

    // MARK: Park note (docs/DECISIONS.md "Otopark notu")

    /// Sets (or with null / empty removes) the user's note of a park, see `ParkingNote`. Free
    /// text: never logged. Rejects ERR_PARKING_NOT_FOUND, ERR_INVALID_ARGUMENT (id or length),
    /// ERR_STORE_UNAVAILABLE, ERR_STORE.
    AsyncFunction("setParkingNote") { (parkingId: Double, note: String?, promise: Promise) in
      // Same form as a trip id.
      guard let id = BridgeValues.tripID(parkingId) else {
        promise.reject("ERR_INVALID_ARGUMENT", "Invalid park id.")
        return
      }
      DetectionEngine.shared.setParkingNote(parkingID: id, note: note) {
        BridgeValues.settleParkingNote(promise, $0)
      }
    }

    /// The same for the park of a trip; while that trip is being parked (MAYBE_PARKED) the note
    /// waits in `pendingParkNote` until the park is written. Same rejections.
    AsyncFunction("setTripParkingNote") { (tripId: Double, note: String?, promise: Promise) in
      guard let id = BridgeValues.tripID(tripId) else {
        return BridgeValues.rejectInvalidArgument(promise)
      }
      DetectionEngine.shared.setTripParkingNote(tripID: id, note: note) {
        BridgeValues.settleParkingNote(promise, $0)
      }
    }

    // MARK: Route retention (docs/DECISIONS.md "Rota saklama süresi")

    /// "threeMonths" | "twelveMonths" (default) | "forever".
    Function("getRouteRetention") { () -> String in
      DetectionEngine.shared.routeRetention.rawValue
    }

    /// Stores the setting (UserDefaults, read by the engine also without JS) and deletes the
    /// routes that are now expired before resolving. Rejects with ERR_INVALID_ARGUMENT for any
    /// other value (nothing changed). A purge that cannot run yet (database locked) does not
    /// reject: the setting is saved and the purge retried at the next engine start / daily run.
    AsyncFunction("setRouteRetention") { (value: String, promise: Promise) in
      guard let retention = RouteRetention(rawValue: value) else {
        promise.reject("ERR_INVALID_ARGUMENT", "Unknown route retention value.")
        return
      }
      DetectionEngine.shared.setRouteRetention(retention) {
        promise.resolve(NSNull())
      }
    }

    // MARK: Park notification (docs/DECISIONS.md "Park bildirimi")
    //
    // Local notification only (no network). The engine posts it after an automatic park only
    // when authorized and the setting is on; it never asks for permission by itself.

    /// "notDetermined" | "denied" | "authorized" | "provisional".
    AsyncFunction("getNotificationAuthorization") { (promise: Promise) in
      DetectionEngine.shared.notificationAuthorization { promise.resolve($0) }
    }

    /// Shows the system prompt (alert + sound) if it was never shown; resolves with the status
    /// afterwards (same values). Call from a single-button explanation screen ("Devam").
    AsyncFunction("requestNotificationAuthorization") { (promise: Promise) in
      DetectionEngine.shared.requestNotificationAuthorization { promise.resolve($0) }
    }

    /// "Park bildirimi" setting; true until the user turns it off.
    Function("getParkNotificationsEnabled") { () -> Bool in
      DetectionEngine.shared.parkNotificationsEnabled
    }

    /// Saves the setting (UserDefaults, read by the engine also without JS). Off also removes a
    /// delivered park notification.
    Function("setParkNotificationsEnabled") { (enabled: Bool) in
      DetectionEngine.shared.parkNotificationsEnabled = enabled
    }

    // MARK: Car devices (docs/DECISIONS.md "Araç Bluetooth'u")
    //
    // Device ids and names are personal identifiers: they go to JS for display only and are
    // never logged on either side. Ids are validated (non-empty, no surrounding whitespace,
    // ≤ 256 Unicode scalars, as SQLite length()) → ERR_INVALID_ARGUMENT. After an answer /
    // removal the engine emits onStateChange (same state name) so the UI refreshes.

    /// "Bu senin araban mı?" candidate ({ uid, name, trips }) or null.
    AsyncFunction("getCarDeviceSuggestion") { (promise: Promise) in
      DetectionEngine.shared.readStore({ try $0.carDeviceSuggestion() }) { result in
        switch result {
        case let .success(suggestion):
          if let s = suggestion {
            promise.resolve(["uid": s.uid, "name": s.name, "trips": s.trips] as [String: Any])
          } else {
            promise.resolve(NSNull())
          }
        case let .failure(error): BridgeValues.reject(promise, error)
        }
      }
    }

    /// true: "Evet" (counts as car link like CarPlay from now on); false: "Hayır" (never asked
    /// again). Rejects ERR_INVALID_ARGUMENT, ERR_UNKNOWN_DEVICE (never seen: no name),
    /// ERR_STORE_UNAVAILABLE, ERR_STORE.
    AsyncFunction("answerCarDevice") { (uid: String, isCar: Bool, promise: Promise) in
      guard CarDevices.isValidUID(uid) else { return BridgeValues.rejectInvalidDevice(promise) }
      DetectionEngine.shared.answerCarDevice(uid: uid, isCar: isCar) { result in
        BridgeValues.settleCarDevice(promise, result)
      }
    }

    /// Every answered device (accepted first, then rejected; each most recently decided first),
    /// so a "Hayır" device's name is visible and can be forgotten (removeCarDevice).
    AsyncFunction("listCarDevices") { (promise: Promise) in
      DetectionEngine.shared.readStore({ try $0.allCarDevices() }) { result in
        switch result {
        case let .success(devices):
          promise.resolve(devices.map {
            [
              "uid": $0.uid,
              "name": $0.name,
              "decidedAt": BridgeValues.ms($0.decidedAt),
              "isCar": $0.state == .accepted,
            ] as [String: Any]
          })
        case let .failure(error): BridgeValues.reject(promise, error)
        }
      }
    }

    /// Forgets the answer (neither accepted nor rejected). Unknown id: resolves (no-op).
    AsyncFunction("removeCarDevice") { (uid: String, promise: Promise) in
      guard CarDevices.isValidUID(uid) else { return BridgeValues.rejectInvalidDevice(promise) }
      DetectionEngine.shared.removeCarDevice(uid: uid) { result in
        BridgeValues.settleCarDevice(promise, result)
      }
    }

    // MARK: Sensor traces (docs/DECISIONS.md "Saha sensör kaydı"), any build.
    //
    // Traces contain raw coordinates and Bluetooth device names: only the file names and a
    // path for the share sheet cross the bridge; nothing here logs them.

    /// File names, newest first ([] when none). Lists existing traces also after the switch
    /// went off (expired), until they are deleted.
    Function("listTraces") { () -> [String] in
      TraceRecorder.listTraces()
    }

    /// Absolute path of a name from listTraces(), else null.
    Function("getTracePath") { (name: String) -> String? in
      TraceRecorder.path(of: name)
    }

    /// { enabled, until }: `until` = ms since 1970 when recording switches itself off, null
    /// while off. An expired switch reads as off.
    Function("getTraceRecording") { () -> [String: Any] in
      let status = TraceRecorder.status(now: Date())
      return [
        "enabled": status.enabled,
        "until": status.until.map { BridgeValues.ms($0) as Any } ?? NSNull(),
      ]
    }

    /// true: record for 7 days from now (again: restarts the 7 days). false: stop and delete
    /// every trace. Rejects with ERR_TRACE_DELETE when the deletion failed (recording is off
    /// anyway).
    AsyncFunction("setTraceRecording") { (enabled: Bool, promise: Promise) in
      DetectionEngine.shared.setTraceRecording(enabled) { result in
        switch result {
        case .success: promise.resolve(NSNull())
        case .failure: promise.reject("ERR_TRACE_DELETE", "Sensor traces could not be deleted.")
        }
      }
    }

    /// Deletes every trace file (the `traces/` directory) without changing the switch; works
    /// while recording is off. Rejects with ERR_TRACE_DELETE when the deletion failed.
    AsyncFunction("deleteTraces") { (promise: Promise) in
      DetectionEngine.shared.deleteTraces { result in
        switch result {
        case .success: promise.resolve(NSNull())
        case .failure: promise.reject("ERR_TRACE_DELETE", "Sensor traces could not be deleted.")
        }
      }
    }

    // MARK: Decision log (docs/DECISIONS.md "Karar günlüğü")

    /// [{ at, code, value, limit }], newest first. No coordinates, names or ids. Never rejects.
    AsyncFunction("getDecisionLog") { (promise: Promise) in
      DetectionEngine.shared.decisionLogEntries { promise.resolve($0.map(BridgeValues.decision)) }
    }

    // MARK: Car audio probe (docs/DECISIONS.md "CarPlay denemesi")

    /// { current, ambient, inputs }: audio port kinds only (see CarAudioProbe): the route now,
    /// the route while a short mixing ambient session is active (null if it could not be
    /// activated), the available inputs under the current category (null if iOS gives none).
    /// Does not interrupt other audio, never asks for the microphone.
    AsyncFunction("probeCarAudio") { (promise: Promise) in
      DetectionEngine.shared.probeCarAudio { result in
        promise.resolve([
          "current": result.current,
          "ambient": result.ambient.map { $0 as Any } ?? NSNull(),
          "inputs": result.inputs.map { $0 as Any } ?? NSNull(),
        ] as [String: Any])
      }
    }
  }
}

/// JS shapes of store records. Keep in sync with `ParkingRecord` / `TripRecord` in
/// src/CarCrumbDetection.types.ts. Dates are milliseconds since 1970 (JS `Date` friendly).
enum BridgeValues {
  static func ms(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }

  static func parking(_ p: StoredParking) -> [String: Any] {
    [
      "id": Int(p.id),
      "tripId": p.tripID.map { Int($0) as Any } ?? NSNull(),
      "latitude": p.latitude,
      "longitude": p.longitude,
      "accuracy": p.accuracy,
      "confidence": p.confidence.rawValue,
      "parkedAt": ms(p.parkedAt),
      "source": p.source.rawValue,
      "unlinked": p.unlinked,
      "note": p.note.map { $0 as Any } ?? NSNull(),
    ]
  }

  /// Fixed codes and messages; never the note or the id. Keep in sync with
  /// `ParkingNoteErrorCode` (TS).
  static func settleParkingNote(_ promise: Promise, _ result: Result<Void, Error>) {
    switch result {
    case .success:
      promise.resolve(NSNull())
    case let .failure(error):
      switch error as? ParkingNoteError {
      case .parkingNotFound?: promise.reject("ERR_PARKING_NOT_FOUND", "The park no longer exists.")
      case .tooLong?: promise.reject("ERR_INVALID_ARGUMENT", "The note is too long.")
      case nil:
        if (error as? StoreError) == .unavailable {
          promise.reject("ERR_STORE_UNAVAILABLE", "History is not writable yet (device not unlocked since restart).")
        } else {
          promise.reject("ERR_STORE", "The note could not be saved.")
        }
      }
    }
  }

  static func rejectInvalidDevice(_ promise: Promise) {
    promise.reject("ERR_INVALID_ARGUMENT", "Invalid device id.")
  }

  /// Fixed codes and messages; never the id, the name or paths.
  static func settleCarDevice(_ promise: Promise, _ result: Result<Void, Error>) {
    switch result {
    case .success:
      promise.resolve(NSNull())
    case let .failure(error):
      switch error as? CarDeviceError {
      case .invalidDevice?: rejectInvalidDevice(promise)
      case .unknownDevice?: promise.reject("ERR_UNKNOWN_DEVICE", "This device was never seen during a trip.")
      case nil:
        if (error as? StoreError) == .unavailable {
          promise.reject("ERR_STORE_UNAVAILABLE", "History is not writable yet (device not unlocked since restart).")
        } else {
          promise.reject("ERR_STORE", "The car device could not be saved.")
        }
      }
    }
  }

  /// Keep in sync with `ManualEditResult` (TS).
  static func editResult(_ r: ManualEditResult) -> [String: Any] {
    [
      "tripId": r.tripID.map { Int($0) as Any } ?? NSNull(),
      "currentParking": r.currentParking.map { parking($0) as Any } ?? NSNull(),
    ]
  }

  /// A JS number that is a valid trip id (non-negative integer, exactly representable).
  static func tripID(_ value: Double) -> Int64? {
    guard value.isFinite, value >= 0, value.rounded() == value, value < 9_007_199_254_740_992 else { return nil }
    return Int64(value)
  }

  static func rejectInvalidArgument(_ promise: Promise) {
    promise.reject("ERR_INVALID_ARGUMENT", "Invalid trip id.")
  }

  static func settle(_ promise: Promise, _ result: Result<ManualEditResult, Error>) {
    switch result {
    case let .success(value): promise.resolve(editResult(value))
    case let .failure(error): rejectEdit(promise, error)
    }
  }

  /// Fixed code and message per refusal; never record content, ids, coordinates or paths.
  /// Keep in sync with `ManualEditErrorCode` (TS).
  static func rejectEdit(_ promise: Promise, _ error: Error) {
    guard let edit = error as? ManualEditError else {
      if (error as? StoreError) == .unavailable {
        promise.reject("ERR_STORE_UNAVAILABLE", "History is not writable yet (device not unlocked since restart).")
      } else {
        promise.reject("ERR_STORE", "History could not be changed.")
      }
      return
    }
    switch edit {
    case .tripNotFound: promise.reject("ERR_TRIP_NOT_FOUND", "The trip no longer exists.")
    case .tripOpen: promise.reject("ERR_TRIP_OPEN", "A trip in progress cannot be edited.")
    case .invalidSplitPoint: promise.reject("ERR_INVALID_SPLIT_POINT", "This point cannot split the trip.")
    case .tripsNotAdjacent: promise.reject("ERR_TRIPS_NOT_ADJACENT", "Only two consecutive trips can be merged.")
    case .invalidCoordinate: promise.reject("ERR_INVALID_COORDINATE", "The chosen point is not a valid location.")
    case .invalidTime: promise.reject("ERR_INVALID_TIME", "The trip times or distance are not valid.")
    case .tripOverlap: promise.reject("ERR_TRIP_OVERLAP", "The trip overlaps another trip.")
    case .notNewestTrip: promise.reject("ERR_NOT_NEWEST_TRIP", "A park can only be attached to the newest trip.")
    case .manualTrip: promise.reject("ERR_MANUAL_TRIP", "A manually added trip cannot be changed this way.")
    }
  }

  static func trip(_ t: StoredTrip) -> [String: Any] {
    [
      "id": Int(t.id),
      "startedAt": ms(t.startedAt),
      "endedAt": t.endedAt.map { ms($0) as Any } ?? NSNull(),
      "status": t.status?.rawValue ?? "open",
      "distanceMeters": t.distanceMeters.map { $0 as Any } ?? NSNull(),
      "source": t.source.rawValue,
      "pendingParkNote": t.pendingParkNote.map { $0 as Any } ?? NSNull(),
    ]
  }

  /// Keep in sync with `DecisionLogEntry` (TS).
  static func decision(_ e: DecisionLogEntry) -> [String: Any] {
    [
      "at": ms(e.at),
      "code": e.code.rawValue,
      "value": e.value.map { $0 as Any } ?? NSNull(),
      "limit": e.limit.map { $0 as Any } ?? NSNull(),
    ]
  }

  /// Raw coordinates: display only, never logged. Keep in sync with `RoutePoint` (TS).
  static func routePoint(_ p: RoutePoint) -> [String: Any] {
    [
      "latitude": p.latitude,
      "longitude": p.longitude,
      "timestamp": ms(p.timestamp),
    ]
  }

  /// Error code only; never the error text (paths) or any record content.
  static func reject(_ promise: Promise, _ error: Error) {
    if (error as? StoreError) == .unavailable {
      promise.reject("ERR_STORE_UNAVAILABLE", "History is not readable yet (device not unlocked since restart).")
    } else {
      promise.reject("ERR_STORE", "History could not be read.")
    }
  }
}
