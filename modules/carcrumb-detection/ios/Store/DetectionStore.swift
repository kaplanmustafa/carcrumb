import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

/// Persistence boundary for trips and parking. Swift is the only writer (docs/DECISIONS.md).
///
/// Threading: every method is called synchronously on the engine's serial queue
/// (`DetectionEngine.queue`), never concurrently; JS reads are routed through that queue too.
/// Implementations must be fast and must not call back into the engine synchronously.
///
/// Implementations: `GRDBDetectionStore` (SQLite, WAL; the app) and `InMemoryDetectionStore`
/// (tests). Parking rules: `ParkingPolicy`.
///
/// Store code is Foundation (+ GRDB) only, no CoreLocation, so it is tested with `swift test`.
public protocol DetectionStore: AnyObject {
  /// Opens a trip. `startedAt` is the reducer's start; `refineTripStart` may move it earlier.
  /// Returns the trip id. Ids are persistent and never reused (also not after
  /// `deleteAllHistory`), so a `tripID` kept in `state.json` across a relaunch always refers
  /// to the same row or to no row.
  func beginTrip(startedAt: Date) throws -> Int64
  /// Corrects the start from Core Motion history (DriveStartEstimator). Only moves it earlier.
  /// Ignored if the trip is gone.
  func refineTripStart(tripID: Int64, startedAt: Date) throws
  /// Closes the trip. `distanceMeters` keeps the total accumulated by `appendRoutePoints`
  /// (it is not recomputed from the possibly thinned route, which would be shorter): the
  /// larger of that total and the stored route's haversine sum is written (the sum only wins
  /// for a route begun by an older build, before the total existed). Flush pending route
  /// points before calling it.
  /// The trip's waiting note (`setTripParkingNote`) is dropped, unless `parkFollows`: the caller
  /// writes the trip's park right after this call and `saveParking` takes the note.
  func endTrip(tripID: Int64?, status: TripStatus, endedAt: Date, parkFollows: Bool) throws
  /// Writes a whole, already closed trip in one go. Used when `beginTrip` could not write
  /// (database unavailable before the first unlock), so the trip is not lost.
  /// Returns the trip id to pass to `saveParking` for this trip's park. While the database is
  /// still unavailable the trip is buffered and a **provisional negative id** is returned
  /// (valid only for this store instance); a park buffered with it is linked to the real row
  /// when the buffer is replayed. Never throws `.unavailable`. For an `uncertain` trip whose
  /// row cannot be resolved at replay (buffered trip evicted or failed), its (unlinked) park is
  /// dropped, never written without trip (it would then count as a linked park).
  func saveClosedTrip(startedAt: Date, detectedAt: Date, endedAt: Date, status: TripStatus) throws -> Int64
  /// Applies `ParkingPolicy`. A rejected park is not an error; see the outcome. When it replaces
  /// the automatic park of the same trip, that park's note moves to the new row ("Otopark notu").
  /// The trip's waiting note (`setTripParkingNote`) moves to the new row in the same transaction
  /// and wins over that one; it is dropped when the park is rejected or cannot be written.
  @discardableResult
  func saveParking(_ point: ParkPoint, tripID: Int64?) throws -> ParkingWriteOutcome
  /// Called for every park whose `saveParking` was deferred (threw `.unavailable`) when the
  /// buffer is replayed, with the replay's outcome (nil: the write failed). Runs synchronously
  /// inside the store call that opened the database (engine queue): the handler must not call
  /// back into the store or the engine synchronously (the engine re-dispatches). Stores that
  /// never defer (in-memory) never call it (default implementation).
  func setDeferredParkingHandler(_ handler: @escaping (ParkPoint, ParkingWriteOutcome?) -> Void)
  /// Called for every trip and park write that was deferred, in write order, when the buffer is
  /// replayed ("Karar günlüğü"). Same calling rules as `setDeferredParkingHandler`.
  func setDeferredWriteHandler(_ handler: @escaping (StoreWriteResult) -> Void)
  /// Launch housekeeping: trips still open (no status) other than `tripID` were orphaned by a
  /// process death between `beginTrip` and the state save, or by a dropped buffered `endTrip`.
  /// They are closed as `uncertain` (out of statistics, like any trip we cannot vouch for),
  /// ending at their start. A park attached to such a trip is kept but detached
  /// (`tripId = NULL`): it was not written as an unlinked park (rule 1 would refuse a high one),
  /// so it keeps its meaning as a normal park. Waiting notes of every trip but `tripID` go.
  func abandonOpenTrips(except tripID: Int64?) throws
  /// "Kurtarma" (docs/DECISIONS.md): writes trips found in the motion history as closed rows
  /// with status `recovered`, source `auto` and no route, park or distance, in ONE transaction.
  /// `detectedAt = startedAt`: detection never opened them, and the column is not the time of the
  /// recovery. Candidates overlapping a trip recorded before this call
  /// (`MissedTripFinder.excluding`, an open trip lasts until `now`) are skipped, checked inside
  /// the transaction, so repeating a call adds nothing. Listed by start time
  /// (`ManualEdits.manualTripListKey`). Returns the new ids, oldest trip first. Not buffered:
  /// throws `.unavailable` before the first unlock (the engine scans again later).
  func saveRecoveredTrips(_ trips: [TripInterval], now: Date) throws -> [Int64]

  // MARK: Route (RouteSampling.swift)

  /// Appends route points (route order, oldest first) to an existing trip in ONE transaction
  /// (the engine batches them, see `RouteSampler`). In the same transaction:
  /// `trips.distanceMeters` grows by `RouteDistance.increment` (segment from the last stored
  /// point + segments of the batch, computed before thinning; it stays nil until the trip has
  /// a first segment), so the distance is current while the trip is open and survives an
  /// abandoned trip; then, if the trip has more than `maxPoints` points, its route is thinned
  /// (`RouteThinning`, `RouteAppendResult.thinCount` halvings).
  /// Unknown trip: nothing written. Never buffered: while the database is unavailable this
  /// throws `.unavailable` and the points are lost (route recording is best effort; a trip
  /// begun before the first unlock has no trip row and therefore no route, see
  /// `DetectionEngine`).
  @discardableResult
  func appendRoutePoints(_ points: [RoutePoint], tripID: Int64, maxPoints: Int) throws -> RouteAppendResult
  /// The trip's route in route order (empty if none / unknown trip). Contains raw coordinates.
  func tripRoute(tripID: Int64) throws -> [RoutePoint]
  /// How many times the trip's stored route has been thinned (0 for none / unknown trip).
  /// Restores `RouteSampler.spacingScale` for a trip that continues after a relaunch.
  func routeThinCount(tripID: Int64) throws -> Int
  /// Route retention (docs/DECISIONS.md "Rota saklama süresi", `RouteRetention`): deletes the
  /// route points of closed trips whose `endedAt` is strictly before `cutoff`. The trip rows
  /// (dates, status, `distanceMeters`) stay. Open trips (no `endedAt`) are never touched.
  /// When something was deleted, the WAL is checkpointed and truncated (`secure_delete`
  /// already zeroes the freed content); otherwise nothing is written. Returns the number of
  /// deleted points. Not buffered: throws `.unavailable` before the first unlock (the engine
  /// retries at the next start / daily run).
  @discardableResult
  func purgeExpiredRoutes(olderThan cutoff: Date) throws -> Int

  // MARK: Reads (JS bridge)

  /// The current park ("Arabam nerede"): the newest written row (see `ParkingPolicy`), also
  /// an unlinked one (`StoredParking.unlinked`).
  func lastParking() throws -> StoredParking?
  /// Up to `ParkingPolicy.keepCount` parks, current first.
  func recentParkings() throws -> [StoredParking]
  /// The park the geofence belongs to: the newest park, also an unlinked one (wake source only,
  /// 22 Dec 2026; `ParkingPolicy.geofenceParking`). nil: no geofence.
  func geofenceParking() throws -> StoredParking?
  /// Newest first by write order (row id), not by `startedAt`: the device clock can jump,
  /// write order cannot (same reasoning as `ParkingPolicy`). The second part of a split is
  /// listed right after its original (list key, `ManualEdits.listKeyAfter`), not at the top;
  /// a manually added or recovered trip is listed by its start time (`ManualEdits.manualTripListKey`).
  func trips(limit: Int) throws -> [StoredTrip]

  // MARK: Manual edits (ManualEdits.swift; docs/DECISIONS.md "Manuel düzeltmeler")
  //
  // Each one is a single write transaction (all or nothing), never buffered: before the first
  // unlock they throw `StoreError.unavailable`. A refused edit throws `ManualEditError` and
  // writes nothing. Edits apply only to closed trips (`ManualEditError.tripOpen` otherwise).
  // When an edit removed coordinates (park, route points, trip), the WAL is checkpointed and
  // truncated afterwards (`secure_delete` zeroes the freed content). The result carries the
  // current park after the edit, so the engine can move the geofence.

  /// "Bu benim aracımdı" (`true`): uncertain / recovered → confirmed; no park is written retroactively,
  /// but the trip's unlinked park (if any) becomes a normal park, so the geofence moves to it
  /// when it is the newest (`ManualEditResult.geofenceParkingChanged`).
  /// "Benim aracım değildi" (`false`): → uncertain, and the trip's park is deleted, also when the trip
  /// was already uncertain (the unlinked "Olası park" goes away; docs/DECISIONS.md "Bağlantısız
  /// park"). Confirmed again: no-op.
  @discardableResult
  func setTripConfirmed(tripID: Int64, confirmed: Bool) throws -> ManualEditResult
  /// The user's park point: a high-confidence park with source `manual`, parked at `now`.
  /// Attached trip (it then replaces that trip's automatic park), docs/DECISIONS.md "Elle park
  /// bağı":
  /// - `tripID` nil: the newest trip when it is closed, confirmed and ended within the
  ///   last 12 h, else no trip (`ManualEdits.manualParkingTrip(newest:now:)`); `tripOpen`
  ///   when the newest trip is open.
  /// - `tripID` given: that trip, which must exist (`tripNotFound`), be closed (`tripOpen`),
  ///   confirmed and the newest in list order (`notNewestTrip`); no time window
  ///   (`ManualEdits.manualParkingTrip(requested:newest:)`).
  /// `ParkingPolicy` applies (rule 5 + keep last 3). Coordinates are validated first.
  /// A pin that corrects the same park takes over its note (`ManualEdits.carriedNote`).
  @discardableResult
  func setManualParking(latitude: Double, longitude: Double, tripID: Int64?, now: Date) throws -> ManualEditResult
  /// "Yolculuk ekle" (docs/DECISIONS.md "Konumsuz mod araçları"): writes a closed, confirmed
  /// trip with source `manual`, `detectedAt = startedAt`, the given distance, no route points
  /// and no park. Checks in order: `ManualEdits.validateManualTrip` (`invalidTime`), no open
  /// trip (`tripOpen`), no overlap with any trip's [startedAt, endedAt ?? now] (`tripOverlap`,
  /// touching endpoints allowed). Listed by its start time (`ManualEdits.manualTripListKey`).
  /// `tripID` of the result: the new trip; the current park is unchanged.
  @discardableResult
  func addManualTrip(startedAt: Date, endedAt: Date, distanceMeters: Double?, now: Date) throws -> ManualEditResult
  /// Deletes the trip, its route points, its park and its Bluetooth sightings. `tripID` of the
  /// result: the deleted id.
  @discardableResult
  func deleteTrip(tripID: Int64) throws -> ManualEditResult
  /// Splits the trip at route position `pointIndex` (as in `tripRoute`): the trip keeps its id
  /// and becomes the first part [start, point time]; a new row (AUTOINCREMENT id, same status)
  /// is the second part [point time, end] with the later points; the split point is in both.
  /// The park moves to the second part. Distances: `ManualEdits.splitPlan`. Bluetooth
  /// sightings stay with the first part only (one drive must not count as two for the car
  /// device suggestion).
  /// `tripID` of the result: the new second part.
  @discardableResult
  func splitTrip(tripID: Int64, pointIndex: Int) throws -> ManualEditResult
  /// Merges two closed trips that are adjacent in list order (either argument order). The
  /// LATER trip's row is kept (its id and park); it gets the earlier trip's start, the routes
  /// joined in order, `ManualEdits.mergedDistance` and `mergedStatus`. The earlier trip's park
  /// is deleted; an uncertain result deletes the later one's too. The earlier row is deleted;
  /// its Bluetooth sightings move to the merged trip.
  /// `tripID` of the result: the merged (later) trip's id.
  @discardableResult
  func mergeTrips(_ firstID: Int64, _ secondID: Int64) throws -> ManualEditResult

  /// "Otopark notu": sets the park's note after `ParkingNote.normalize`; nil or empty removes
  /// it. Throws `ParkingNoteError` (`tooLong` before the park is looked up, `parkingNotFound`).
  /// Not buffered. The replaced text is removed from the WAL too. Never log the note.
  func setParkingNote(parkingID: Int64, note: String?) throws
  /// The same for the park of a trip. No park yet, the trip is open and `beingParked` (the
  /// engine's MAYBE_PARKED): the note waits in `StoredTrip.pendingParkNote` for `saveParking`.
  /// Otherwise `parkingNotFound`. Not buffered.
  func setTripParkingNote(tripID: Int64, note: String?, beingParked: Bool) throws
  /// Drops the trip's waiting note (`PendingParkNoteRule`); no-op without one. Buffered.
  func clearPendingParkNote(tripID: Int64) throws

  /// History deletion, store part (docs/DECISIONS.md, "Geçmişi silme kontrol listesi"):
  /// all history rows (route points and Bluetooth sightings included), then `VACUUM`, then WAL
  /// checkpoint(TRUNCATE). Also drops writes buffered while the database was unavailable.
  /// The car device answers (`car_devices`) are settings, not history, and are kept.
  func deleteAllHistory() throws

  // MARK: Car devices (CarDevices.swift; docs/DECISIONS.md "Araç Bluetooth'u")
  //
  // Not buffered: before the first unlock they throw `StoreError.unavailable`. Ids and names
  // are personal identifiers: never log them.

  /// Remembers that these Bluetooth audio devices were connected during the trip (insert or
  /// ignore, so calling it again for the same trip is harmless; the first name seen is kept).
  /// Invalid ids are skipped (`CarDevices.recordable`); an unknown trip writes nothing.
  func recordTripBluetoothDevices(_ devices: [BluetoothAudioDevice], tripID: Int64) throws
  /// Devices recorded for the trip, ordered by id.
  func tripBluetoothDevices(tripID: Int64) throws -> [BluetoothAudioDevice]
  /// "Bu senin araban mı?" candidate (`CarDevices.suggestion` over closed trips), or nil.
  func carDeviceSuggestion() throws -> CarDeviceSuggestion?
  /// Stores the answer ('accepted' / 'rejected', replacing an earlier one) with the name from
  /// the device's most recent trip, else `fallbackName` (the name in the current route).
  /// Throws `CarDeviceError.invalidDevice` for an invalid id, `.unknownDevice` when no name
  /// is known.
  @discardableResult
  func answerCarDevice(uid: String, isCar: Bool, fallbackName: String?, now: Date) throws -> CarDevice
  /// Answered devices in that state, most recently decided first.
  func carDevices(state: CarDeviceState) throws -> [CarDevice]
  /// Every answered device for Settings (`listCarDevices`), in `CarDevices.listOrder`:
  /// accepted first, then rejected, each most recently decided first. Rejected ones are
  /// listed too so the user can see and forget a "Hayır" device's name (privacy).
  func allCarDevices() throws -> [CarDevice]
  /// Forgets the answer (neither accepted nor rejected; it may be suggested again). Unknown
  /// id: no-op.
  func removeCarDevice(uid: String) throws
}

extension DetectionStore {
  /// Never deferring stores ignore the handler.
  public func setDeferredParkingHandler(_ handler: @escaping (ParkPoint, ParkingWriteOutcome?) -> Void) {}

  public func setDeferredWriteHandler(_ handler: @escaping (StoreWriteResult) -> Void) {}

  /// Without a park to follow.
  public func endTrip(tripID: Int64?, status: TripStatus, endedAt: Date) throws {
    try endTrip(tripID: tripID, status: status, endedAt: endedAt, parkFollows: false)
  }

  /// Manual park without a named trip (12 h rule, see the protocol requirement).
  @discardableResult
  public func setManualParking(latitude: Double, longitude: Double, now: Date) throws -> ManualEditResult {
    try setManualParking(latitude: latitude, longitude: longitude, tripID: nil, now: now)
  }
}

public enum StoredTripStatus: String, Codable, Sendable, CaseIterable {
  case confirmed
  case uncertain
  /// Reconstructed from Core Motion history (docs/DECISIONS.md "Kurtarma", `saveRecoveredTrips`):
  /// no route, out of statistics until the user confirms it.
  case recovered

  public init(_ status: TripStatus) {
    switch status {
    case .confirmed: self = .confirmed
    case .uncertain: self = .uncertain
    }
  }
}

public struct StoredTrip: Equatable, Codable, Sendable {
  public var id: Int64
  /// Real start (refined from Core Motion history when possible).
  public var startedAt: Date
  /// When detection opened the trip (the reducer's start); `startedAt <= detectedAt`.
  public var detectedAt: Date
  /// nil while the trip is open.
  public var endedAt: Date?
  /// nil while the trip is open.
  public var status: StoredTripStatus?
  /// Driven distance in metres: haversine sum of the route points as they were written
  /// (accumulated per batch, before thinning; kept when the route is later purged by the
  /// retention setting). Current while the trip is open. nil for trips without a route
  /// segment (fewer than 2 points: database locked at the start, no usable GPS,
  /// `saveClosedTrip`).
  public var distanceMeters: Double?
  /// Detection or the user ("Elle eklendi", `addManualTrip`). Schema v4; older rows are `auto`.
  public var source: TripSource
  /// Note waiting for this open trip's park ("Otopark notu", `setTripParkingNote`); nil: none, and
  /// always for a closed trip. Schema v7. Never log it.
  public var pendingParkNote: String?

  enum CodingKeys: String, CodingKey {
    case id, startedAt, detectedAt, endedAt, status, distanceMeters, source, pendingParkNote
  }

  public init(
    id: Int64, startedAt: Date, detectedAt: Date, endedAt: Date? = nil,
    status: StoredTripStatus? = nil, distanceMeters: Double? = nil, source: TripSource = .auto,
    pendingParkNote: String? = nil
  ) {
    self.id = id
    self.startedAt = startedAt
    self.detectedAt = detectedAt
    self.endedAt = endedAt
    self.status = status
    self.distanceMeters = distanceMeters
    self.source = source
    self.pendingParkNote = pendingParkNote
  }

  /// `source` is optional when decoding (a row read without the v4 column is `auto`), and
  /// `pendingParkNote` (v7 column).
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    startedAt = try c.decode(Date.self, forKey: .startedAt)
    detectedAt = try c.decode(Date.self, forKey: .detectedAt)
    endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
    status = try c.decodeIfPresent(StoredTripStatus.self, forKey: .status)
    distanceMeters = try c.decodeIfPresent(Double.self, forKey: .distanceMeters)
    source = try c.decodeIfPresent(TripSource.self, forKey: .source) ?? .auto
    pendingParkNote = try c.decodeIfPresent(String.self, forKey: .pendingParkNote)
  }
}

/// A stored park point. Contains raw coordinates: never log it; it may go to JS only for display.
public struct StoredParking: Equatable, Codable, Sendable {
  public var id: Int64
  public var tripID: Int64?
  public var latitude: Double
  public var longitude: Double
  /// Horizontal accuracy (m) of the chosen fix.
  public var accuracy: Double
  public var confidence: Confidence
  /// When the car was parked (the automotive → walking transition).
  public var parkedAt: Date
  /// Timestamp of the chosen fix (can be slightly before `parkedAt`).
  public var fixAt: Date
  /// Detection or the user ("Elle düzeltildi"). Schema v3; older rows are `auto`.
  public var source: ParkingSource
  /// The park belongs to an `uncertain` trip ("Olası park (araç bağlantısı yok)"). Not a
  /// column: derived on every read from the trip's status, so confirming the trip
  /// ("Bu benim aracımdı") clears it. The newest park owns the park geofence, also an
  /// unlinked one, then as a wake source only (22 Dec 2026, `ParkingPolicy.geofenceParking`).
  public var unlinked: Bool
  /// The user's own text ("Otopark notu", `ParkingNote`); nil: none. Schema v6. Never log it.
  public var note: String?

  // Column names (SQL) differ only for the trip reference. `unlinked` is a computed column
  // of the read query (`GRDBDetectionStore.parkingColumns`).
  enum CodingKeys: String, CodingKey {
    case id, tripID = "tripId", latitude, longitude, accuracy, confidence, parkedAt, fixAt, source, unlinked, note
  }

  public init(
    id: Int64, tripID: Int64?, point: ParkPoint, source: ParkingSource = .auto, unlinked: Bool = false, note: String? = nil
  ) {
    self.id = id
    self.tripID = tripID
    self.latitude = point.location.latitude
    self.longitude = point.location.longitude
    self.accuracy = point.location.accuracy
    self.confidence = point.confidence
    self.parkedAt = point.parkedAt
    self.fixAt = point.location.timestamp
    self.source = source
    self.unlinked = unlinked
    self.note = note
  }

  /// `source` is optional when decoding (a row read without the v3 column is `auto`);
  /// `unlinked` too (absent / NULL = false, e.g. a park without trip), and `note` (v6 column).
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    tripID = try c.decodeIfPresent(Int64.self, forKey: .tripID)
    latitude = try c.decode(Double.self, forKey: .latitude)
    longitude = try c.decode(Double.self, forKey: .longitude)
    accuracy = try c.decode(Double.self, forKey: .accuracy)
    confidence = try c.decode(Confidence.self, forKey: .confidence)
    parkedAt = try c.decode(Date.self, forKey: .parkedAt)
    fixAt = try c.decode(Date.self, forKey: .fixAt)
    source = try c.decodeIfPresent(ParkingSource.self, forKey: .source) ?? .auto
    unlinked = try c.decodeIfPresent(Bool.self, forKey: .unlinked) ?? false
    note = try c.decodeIfPresent(String.self, forKey: .note)
  }
}

public enum ParkingWriteOutcome: String, Equatable, Sendable {
  case inserted
  /// Replaced the park of the same trip (equal or lower confidence before).
  case replaced
  /// Not written: the trip is `uncertain` (no car link) and the park is high or manual; an
  /// uncertain trip only takes a low automatic park (ParkingPolicy rule 1).
  case rejectedUncertainTrip
  /// Not written: it would have displaced a high-confidence park of the same trip, or (no
  /// trip) the latest high-confidence park it is not newer than. See `ParkingPolicy`.
  case keptHigherConfidence
  /// Not written: the same trip already has a manual park (the user's correction wins over
  /// any automatic park of that trip). `ParkingPolicy` rule 5.
  case keptManual
  /// Written but removed by the "keep last 3" pruning in the same transaction, so it is not
  /// stored. Should not happen with write-order pruning (a new row is always the newest);
  /// checked after pruning so the outcome always matches the stored data (Karar D: the
  /// engine moves the geofence only for a stored park).
  case notKept

  /// True only if the park is in the store after the call.
  public var wasWritten: Bool { self == .inserted || self == .replaced }
}

/// What the store did with a closed trip or an automatic park. No coordinates.
public enum StoreWriteResult: Equatable, Sendable {
  case trip(TripStatus, written: Bool)
  /// `unlinked`: the park's trip is uncertain. `outcome` nil: the write failed.
  /// `accuracy`: horizontal accuracy (m) of the chosen fix; negative: invalid.
  case parking(Confidence, unlinked: Bool, outcome: ParkingWriteOutcome?, accuracy: Double)

  public var logCode: DecisionLogCode {
    switch self {
    case .trip(_, written: false): return .storeFailed
    case .trip(.confirmed, written: true): return .tripSavedConfirmed
    case .trip(.uncertain, written: true): return .tripSavedUncertain
    case let .parking(confidence, unlinked, outcome, _):
      guard let outcome else { return .storeFailed }
      guard outcome.wasWritten else { return .parkNotSaved }
      if unlinked { return .parkSavedUnlinked }
      return confidence == .high ? .parkSavedHigh : .parkSavedLow
    }
  }

  /// The GPS error of a park that was written, in metres.
  public var logValue: Double? {
    guard case let .parking(_, _, outcome?, accuracy) = self, outcome.wasWritten, accuracy >= 0 else { return nil }
    return accuracy
  }
}

public enum StoreError: Error, Equatable {
  /// The database cannot be opened right now, typically before the first unlock after a
  /// reboot (file protection). The store retries at the next call; writes that do not need
  /// a result are buffered in memory meanwhile.
  case unavailable
}

// MARK: - In-memory store (tests)

/// Same rules as the SQLite store (`ParkingPolicy`), memory only. For tests / previews.
public final class InMemoryDetectionStore: DetectionStore {
  public private(set) var tripRows: [StoredTrip] = []
  /// Unordered; read through `recentParkings()`. `unlinked` is not kept here (always false);
  /// it is derived from the trip's status at every read, like the SQL query does.
  public private(set) var parkingRows: [StoredParking] = []
  /// `trip_bt_ports` twin: trip id → device id → name.
  private var tripDevices: [Int64: [String: String]] = [:]
  /// `car_devices` twin.
  private var carDeviceRows: [String: CarDevice] = [:]
  /// Route points per trip id, route order.
  public private(set) var routeRows: [Int64: [RoutePoint]] = [:]
  /// Halvings per trip (the SQLite store derives it from `seq` gaps instead).
  private var thinCounts: [Int64: Int] = [:]
  private var nextTripID: Int64 = 1
  private var nextParkingID: Int64 = 1

  public init() {}

  public func beginTrip(startedAt: Date) throws -> Int64 {
    let id = nextTripID
    nextTripID += 1
    tripRows.append(StoredTrip(id: id, startedAt: startedAt, detectedAt: startedAt))
    return id
  }

  public func refineTripStart(tripID: Int64, startedAt: Date) throws {
    guard let i = tripRows.firstIndex(where: { $0.id == tripID }), startedAt < tripRows[i].startedAt else { return }
    tripRows[i].startedAt = startedAt
  }

  public func endTrip(tripID: Int64?, status: TripStatus, endedAt: Date, parkFollows: Bool) throws {
    guard let tripID, let i = tripRows.firstIndex(where: { $0.id == tripID }) else { return }
    tripRows[i].endedAt = endedAt
    tripRows[i].status = StoredTripStatus(status)
    tripRows[i].distanceMeters = RouteDistance.closing(
      accumulated: tripRows[i].distanceMeters, routeSum: RouteDistance.meters(routeRows[tripID] ?? []))
    if !parkFollows { tripRows[i].pendingParkNote = nil }
  }

  public func saveClosedTrip(startedAt: Date, detectedAt: Date, endedAt: Date, status: TripStatus) throws -> Int64 {
    let id = nextTripID
    nextTripID += 1
    tripRows.append(StoredTrip(
      id: id, startedAt: startedAt, detectedAt: detectedAt, endedAt: endedAt, status: StoredTripStatus(status)))
    return id
  }

  @discardableResult
  public func saveParking(_ point: ParkPoint, tripID: Int64?) throws -> ParkingWriteOutcome {
    var pendingNote: String?
    if let i = tripRows.firstIndex(where: { $0.id == tripID }) {
      pendingNote = tripRows[i].pendingParkNote
      tripRows[i].pendingParkNote = nil // also when the park is rejected below
    }
    return writeParking(point, tripID: tripID, source: .auto, newNote: pendingNote)
  }

  /// `newNote`: note of a manual pin (`ManualEdits.carriedNote`) or the trip's waiting note.
  private func writeParking(
    _ point: ParkPoint, tripID: Int64?, source: ParkingSource, newNote: String? = nil
  ) -> ParkingWriteOutcome {
    var note = newNote
    // An unknown trip id is stored as "no trip" (same as the SQLite foreign key handling).
    let trip = tripID.flatMap { id in tripRows.first { $0.id == id } }
    let tripID = trip?.id
    let sameTrip = tripID.flatMap { id in parkingRows.first { $0.tripID == id } }
    let latestHigh = parkingRows.filter { $0.confidence == .high }.max { $0.id < $1.id }
    let outcome: ParkingWriteOutcome
    switch ParkingPolicy.decision(
      for: point, source: source, tripID: tripID, tripStatus: trip?.status, sameTrip: sameTrip, latestHigh: latestHigh) {
    case let .reject(rejection):
      return rejection
    case let .replace(existingID):
      // Re-inserted: the replacement is the newest write.
      parkingRows.removeAll { $0.id == existingID }
      if source == .auto { note = newNote ?? sameTrip?.note } // the same park event, written again
      outcome = .replaced
    case .insert:
      outcome = .inserted
    }
    let newID = nextParkingID
    nextParkingID += 1
    parkingRows.append(StoredParking(id: newID, tripID: tripID, point: point, source: source, note: note))
    prune()
    return parkingRows.contains { $0.id == newID } ? outcome : .notKept
  }

  /// SQL twin: `unlinked` = the park's trip is uncertain.
  private func withLink(_ p: StoredParking) -> StoredParking {
    var p = p
    p.unlinked = p.tripID.map { id in tripRows.first { $0.id == id }?.status == .uncertain } ?? false
    return p
  }

  /// All parks, newest first, `unlinked` set.
  private func parksNewestFirst() -> [StoredParking] {
    parkingRows.map(withLink).sorted { ParkingPolicy.isNewer($0, than: $1) }
  }

  private func parks() throws -> ManualEditResult.Parks {
    let all = parksNewestFirst()
    return ManualEditResult.Parks(current: all.first, geofence: ParkingPolicy.geofenceParking(newestFirst: all))
  }

  public func abandonOpenTrips(except tripID: Int64?) throws {
    for i in tripRows.indices where tripRows[i].id != tripID { tripRows[i].pendingParkNote = nil }
    for i in tripRows.indices where tripRows[i].status == nil && tripRows[i].id != tripID {
      tripRows[i].status = .uncertain
      tripRows[i].endedAt = tripRows[i].startedAt
      let abandoned = tripRows[i].id
      for p in parkingRows.indices where parkingRows[p].tripID == abandoned {
        parkingRows[p].tripID = nil
      }
    }
  }

  public func saveRecoveredTrips(_ trips: [TripInterval], now: Date) throws -> [Int64] {
    let candidates = trips.filter { $0.start < $0.end }.sorted { $0.start < $1.start }
    let known = tripRows.map { TripInterval(start: $0.startedAt, end: $0.endedAt ?? max(now, $0.startedAt)) }
    return MissedTripFinder.excluding(candidates, known: known).map { trip in
      let key = listKey(forStart: trip.start)
      let id = nextTripID
      nextTripID += 1
      if let key { listKeys[id] = key }
      tripRows.append(StoredTrip(
        id: id, startedAt: trip.start, detectedAt: trip.start, endedAt: trip.end, status: .recovered))
      return id
    }
  }

  @discardableResult
  public func appendRoutePoints(_ points: [RoutePoint], tripID: Int64, maxPoints: Int) throws -> RouteAppendResult {
    guard let i = tripRows.firstIndex(where: { $0.id == tripID }) else { return RouteAppendResult(storedCount: 0, thinCount: 0) }
    let stored = routeRows[tripID] ?? []
    if let added = RouteDistance.increment(after: stored.last, appending: points) {
      tripRows[i].distanceMeters = (tripRows[i].distanceMeters ?? 0) + added
    }
    let (route, passes) = RouteThinning.thinCounting(stored + points, maxCount: maxPoints)
    routeRows[tripID] = route
    thinCounts[tripID, default: 0] += passes
    return RouteAppendResult(storedCount: route.count, thinCount: passes)
  }

  public func tripRoute(tripID: Int64) throws -> [RoutePoint] {
    routeRows[tripID] ?? []
  }

  public func routeThinCount(tripID: Int64) throws -> Int {
    (routeRows[tripID]?.count ?? 0) >= 2 ? thinCounts[tripID] ?? 0 : 0
  }

  @discardableResult
  public func purgeExpiredRoutes(olderThan cutoff: Date) throws -> Int {
    var deleted = 0
    for trip in tripRows where trip.status != nil {
      guard let endedAt = trip.endedAt, endedAt < cutoff, let route = routeRows[trip.id] else { continue }
      deleted += route.count
      routeRows[trip.id] = nil
      thinCounts[trip.id] = nil
    }
    return deleted
  }

  public func lastParking() throws -> StoredParking? {
    try recentParkings().first
  }

  public func recentParkings() throws -> [StoredParking] {
    Array(parksNewestFirst().prefix(ParkingPolicy.keepCount))
  }

  public func geofenceParking() throws -> StoredParking? {
    ParkingPolicy.geofenceParking(newestFirst: parksNewestFirst())
  }

  public func trips(limit: Int) throws -> [StoredTrip] {
    Array(tripsNewestFirst().prefix(max(0, limit)))
  }

  public func deleteAllHistory() throws {
    tripRows.removeAll()
    parkingRows.removeAll()
    routeRows.removeAll()
    thinCounts.removeAll()
    listKeys.removeAll()
    tripDevices.removeAll()
    // Ids keep increasing (same as SQLite AUTOINCREMENT). Car device answers are settings: kept.
  }

  // MARK: Car devices (same rules as GRDBDetectionStore)

  public func recordTripBluetoothDevices(_ devices: [BluetoothAudioDevice], tripID: Int64) throws {
    guard tripRows.contains(where: { $0.id == tripID }) else { return }
    for device in CarDevices.recordable(devices) where tripDevices[tripID]?[device.uid] == nil {
      tripDevices[tripID, default: [:]][device.uid] = device.name
    }
  }

  public func tripBluetoothDevices(tripID: Int64) throws -> [BluetoothAudioDevice] {
    (tripDevices[tripID] ?? [:]).map { BluetoothAudioDevice(uid: $0.key, name: $0.value) }.sorted { $0.uid < $1.uid }
  }

  public func carDeviceSuggestion() throws -> CarDeviceSuggestion? {
    let closed = Dictionary(tripRows.filter { $0.status != nil }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var sightings: [TripDeviceSighting] = []
    for (trip, devices) in tripDevices {
      guard let row = closed[trip] else { continue }
      for (uid, name) in devices {
        sightings.append(TripDeviceSighting(tripID: trip, uid: uid, name: name,
                                            tripStartedAt: row.startedAt, tripEndedAt: row.endedAt))
      }
    }
    return CarDevices.suggestion(sightings: sightings, decided: Set(carDeviceRows.keys))
  }

  @discardableResult
  public func answerCarDevice(uid: String, isCar: Bool, fallbackName: String?, now: Date) throws -> CarDevice {
    guard CarDevices.isValidUID(uid) else { throw CarDeviceError.invalidDevice }
    // SQL twin: the name of the highest trip id with this device.
    let lastTripName = tripDevices.filter { $0.value[uid] != nil }.max { $0.key < $1.key }?.value[uid]
    let name = try CarDevices.answerName(lastTripName: lastTripName, fallbackName: fallbackName)
    let device = CarDevice(uid: uid, name: name, state: isCar ? .accepted : .rejected, decidedAt: now)
    carDeviceRows[uid] = device
    return device
  }

  public func carDevices(state: CarDeviceState) throws -> [CarDevice] {
    // SQL twin: ORDER BY decidedAt DESC, uid.
    carDeviceRows.values.filter { $0.state == state }.sorted {
      $0.decidedAt != $1.decidedAt ? $0.decidedAt > $1.decidedAt : $0.uid < $1.uid
    }
  }

  public func allCarDevices() throws -> [CarDevice] {
    CarDevices.listOrder(Array(carDeviceRows.values))
  }

  public func removeCarDevice(uid: String) throws {
    carDeviceRows[uid] = nil
  }

  // MARK: Manual edits (same rules and order of checks as GRDBDetectionStore)
  //
  // Not transactional by nature: every check runs before the first mutation, so a refused
  // edit leaves everything untouched (the SQLite store gets that from its transaction).

  /// List key (SQL: `COALESCE(listOrder, id)`); only split parts, manual and recovered trips have an explicit one.
  private var listKeys: [Int64: Double] = [:]

  private func listKey(_ id: Int64) -> Double { listKeys[id] ?? Double(id) }

  /// `ManualEdits.manualTripListKey` for a trip about to be inserted.
  private func listKey(forStart startedAt: Date) -> Double? {
    // SQL twin: WHERE startedAt < ? ORDER BY startedAt DESC, key DESC, id DESC LIMIT 1.
    let previous = tripRows.filter { $0.startedAt < startedAt }.max { a, b in
      (a.startedAt, listKey(a.id), a.id) < (b.startedAt, listKey(b.id), b.id)
    }
    let keys = tripRows.map { listKey($0.id) }
    let previousKey = previous.map { listKey($0.id) }
    return ManualEdits.manualTripListKey(
      previousKey: previousKey,
      previousIsNewest: previous != nil && tripsNewestFirst().first?.id == previous?.id,
      nextKeyAfterPrevious: previousKey.flatMap { k in keys.filter { $0 > k }.min() },
      minimumKey: keys.min())
  }

  /// SQL twin: `ORDER BY COALESCE(listOrder, id) DESC, id DESC`.
  private func tripsNewestFirst() -> [StoredTrip] {
    tripRows.sorted { a, b in
      let ka = listKey(a.id), kb = listKey(b.id)
      return ka != kb ? ka > kb : a.id > b.id
    }
  }

  private func closedTripIndex(_ id: Int64) throws -> Int {
    guard let i = tripRows.firstIndex(where: { $0.id == id }) else { throw ManualEditError.tripNotFound }
    guard tripRows[i].status != nil, tripRows[i].endedAt != nil else { throw ManualEditError.tripOpen }
    return i
  }

  private func removeParking(ofTrip id: Int64) {
    parkingRows.removeAll { $0.tripID == id }
  }

  @discardableResult
  public func setTripConfirmed(tripID: Int64, confirmed: Bool) throws -> ManualEditResult {
    let i = try closedTripIndex(tripID)
    if !confirmed && tripRows[i].source == .manual { throw ManualEditError.manualTrip }
    let before = try parks()
    if confirmed {
      tripRows[i].status = .confirmed
    } else {
      // Also for an already uncertain trip: "Benim aracım değildi" deletes its unlinked park.
      removeParking(ofTrip: tripID)
      tripRows[i].status = .uncertain
    }
    return .make(tripID: tripID, before: before, after: try parks())
  }

  @discardableResult
  public func setManualParking(latitude: Double, longitude: Double, tripID requested: Int64?, now: Date) throws -> ManualEditResult {
    try ManualEdits.validateCoordinate(latitude: latitude, longitude: longitude)
    let newest = tripsNewestFirst().first
    let tripID: Int64?
    if let requested {
      tripID = try ManualEdits.manualParkingTrip(requested: tripRows.first { $0.id == requested }, newest: newest).get()
    } else {
      tripID = try ManualEdits.manualParkingTrip(newest: newest, now: now).get()
    }
    let before = try parks()
    let point = ManualEdits.manualParkPoint(latitude: latitude, longitude: longitude, at: now)
    let note = ManualEdits.carriedNote(from: before.geofence, to: point, newest: newest)
    if note != nil, let old = before.geofence, let i = parkingRows.firstIndex(where: { $0.id == old.id }) {
      parkingRows[i].note = nil // moved, not copied: the old row may stay as an alternative
    }
    _ = writeParking(point, tripID: tripID, source: .manual, newNote: note) // always written (high, manual)
    var result = ManualEditResult.make(tripID: tripID, before: before, after: try parks())
    result.correctedMeters = ManualEdits.correctedMeters(from: before.geofence, to: point, newestTripID: newest?.id)
    return result
  }

  @discardableResult
  public func addManualTrip(startedAt: Date, endedAt: Date, distanceMeters: Double?, now: Date) throws -> ManualEditResult {
    try ManualEdits.validateManualTrip(startedAt: startedAt, endedAt: endedAt, distanceMeters: distanceMeters, now: now)
    guard !tripRows.contains(where: { $0.status == nil }) else { throw ManualEditError.tripOpen }
    guard !tripRows.contains(where: { ManualEdits.overlaps(start: startedAt, end: endedAt, with: $0, now: now) }) else {
      throw ManualEditError.tripOverlap
    }
    let before = try parks()
    let key = listKey(forStart: startedAt)
    let id = nextTripID
    nextTripID += 1
    if let key { listKeys[id] = key }
    tripRows.append(StoredTrip(
      id: id, startedAt: startedAt, detectedAt: startedAt, endedAt: endedAt, status: .confirmed,
      distanceMeters: distanceMeters, source: .manual))
    return .make(tripID: id, before: before, after: try parks())
  }

  @discardableResult
  public func deleteTrip(tripID: Int64) throws -> ManualEditResult {
    let i = try closedTripIndex(tripID)
    let trip = tripRows[i]
    let wasNewest = tripsNewestFirst().first?.id == tripID
    let before = try parks()
    removeParking(ofTrip: tripID)
    routeRows[tripID] = nil
    thinCounts[tripID] = nil
    listKeys[tripID] = nil
    tripDevices[tripID] = nil
    tripRows.remove(at: i)
    var result = ManualEditResult.make(tripID: tripID, before: before, after: try parks())
    result.deletedTrip = trip.endedAt.map { TripInterval(start: trip.startedAt, end: $0) }
    result.deletedNewestTrip = wasNewest
    return result
  }

  @discardableResult
  public func splitTrip(tripID: Int64, pointIndex: Int) throws -> ManualEditResult {
    let i = try closedTripIndex(tripID)
    let original = tripRows[i]
    guard original.source == .auto else { throw ManualEditError.manualTrip }
    let route = routeRows[tripID] ?? []
    let plan = try ManualEdits.splitPlan(trip: original, route: route, index: pointIndex)
    let before = try parks()

    let key = listKey(tripID)
    let next = tripRows.map { listKey($0.id) }.filter { $0 > key }.min()
    let newID = nextTripID
    nextTripID += 1
    listKeys[newID] = ManualEdits.listKeyAfter(key, next: next)
    tripRows[i].endedAt = plan.splitAt
    tripRows[i].detectedAt = plan.firstDetectedAt
    tripRows[i].distanceMeters = plan.firstDistance
    tripRows.append(StoredTrip(
      id: newID, startedAt: plan.splitAt, detectedAt: plan.splitAt, endedAt: original.endedAt,
      status: original.status, distanceMeters: plan.secondDistance))
    routeRows[tripID] = Array(route[0...plan.index])
    routeRows[newID] = Array(route[plan.index...])
    for p in parkingRows.indices where parkingRows[p].tripID == tripID {
      parkingRows[p].tripID = newID
    }
    return .make(tripID: newID, before: before, after: try parks())
  }

  @discardableResult
  public func mergeTrips(_ firstID: Int64, _ secondID: Int64) throws -> ManualEditResult {
    guard firstID != secondID else { throw ManualEditError.tripsNotAdjacent }
    let ia = try closedTripIndex(firstID)
    let ib = try closedTripIndex(secondID)
    guard tripRows[ia].source == .auto, tripRows[ib].source == .auto else { throw ManualEditError.manualTrip }
    // Earlier / later in list order, whatever the argument order.
    let firstIsEarlier = (listKey(firstID), firstID) < (listKey(secondID), secondID)
    let (earlierIndex, laterIndex) = firstIsEarlier ? (ia, ib) : (ib, ia)
    let earlier = tripRows[earlierIndex]
    let later = tripRows[laterIndex]
    let ordered = Array(tripsNewestFirst().reversed())
    guard let pos = ordered.firstIndex(where: { $0.id == earlier.id }), pos + 1 < ordered.count,
          ordered[pos + 1].id == later.id
    else { throw ManualEditError.tripsNotAdjacent }
    let before = try parks()

    let earlierRoute = routeRows[earlier.id] ?? []
    let laterRoute = routeRows[later.id] ?? []
    // Both closed (checked above), so both statuses are set.
    let status = ManualEdits.mergedStatus(earlier.status ?? .uncertain, later.status ?? .uncertain)
    removeParking(ofTrip: earlier.id)
    if status == .uncertain { removeParking(ofTrip: later.id) }
    tripRows[laterIndex].startedAt = earlier.startedAt
    tripRows[laterIndex].detectedAt = earlier.detectedAt
    tripRows[laterIndex].status = status
    tripRows[laterIndex].distanceMeters = ManualEdits.mergedDistance(
      first: earlier.distanceMeters, second: later.distanceMeters,
      firstLast: earlierRoute.last, secondFirst: laterRoute.first)
    let merged = ManualEdits.mergedRoute(earlierRoute, laterRoute)
    routeRows[later.id] = merged.isEmpty ? nil : merged
    routeRows[earlier.id] = nil
    thinCounts[earlier.id] = nil
    thinCounts[later.id] = nil
    listKeys[earlier.id] = nil
    // SQL twin: INSERT OR IGNORE into the later trip (its own name wins), then delete.
    for (uid, name) in tripDevices[earlier.id] ?? [:] where tripDevices[later.id]?[uid] == nil {
      tripDevices[later.id, default: [:]][uid] = name
    }
    tripDevices[earlier.id] = nil
    tripRows.removeAll { $0.id == earlier.id }
    return .make(tripID: later.id, before: before, after: try parks())
  }

  public func setParkingNote(parkingID: Int64, note: String?) throws {
    let text = try ParkingNote.normalize(note)
    guard let i = parkingRows.firstIndex(where: { $0.id == parkingID }) else { throw ParkingNoteError.parkingNotFound }
    parkingRows[i].note = text
  }

  public func setTripParkingNote(tripID: Int64, note: String?, beingParked: Bool) throws {
    let text = try ParkingNote.normalize(note)
    if let i = parkingRows.firstIndex(where: { $0.tripID == tripID }) {
      parkingRows[i].note = text
      return
    }
    guard beingParked, let i = tripRows.firstIndex(where: { $0.id == tripID && $0.status == nil })
    else { throw ParkingNoteError.parkingNotFound }
    tripRows[i].pendingParkNote = text
  }

  public func clearPendingParkNote(tripID: Int64) throws {
    guard let i = tripRows.firstIndex(where: { $0.id == tripID }) else { return }
    tripRows[i].pendingParkNote = nil
  }

  /// Rule 4 (`ParkingPolicy.keptIDs`).
  private func prune() {
    let kept = Set(ParkingPolicy.keptIDs(newestFirst: parksNewestFirst()))
    parkingRows.removeAll { !kept.contains($0.id) }
  }
}
