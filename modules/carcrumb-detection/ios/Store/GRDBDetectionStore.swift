import Foundation
import GRDB
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

extension StoredTrip: FetchableRecord {}
extension StoredParking: FetchableRecord {}
extension RoutePoint: FetchableRecord {}

/// Trips and parking in SQLite (GRDB), `Application Support/CarCrumb/carcrumb.sqlite`.
///
/// ## Single writer: `DatabaseQueue`, not `DatabasePool`
/// Swift is the only writer and every call arrives on the engine's serial queue
/// (`DetectionEngine.queue`); JS reads are routed through that queue as well. There is never
/// a concurrent reader to serve, so a pool's extra reader connections buy nothing, while a
/// single serialized connection keeps the single-writer rule structural (no second
/// connection can exist in the process), uses one file handle, and makes `VACUUM` and
/// `checkpoint(TRUNCATE)` deterministic (a pool reader holding a WAL snapshot would make
/// TRUNCATE return BUSY). Writes are small and rare: a few per trip, plus one route batch
/// (≤ `RouteSamplingConfig.flushBatchSize` points, one transaction) about once a minute while
/// driving.
///
/// ## WAL
/// Enabled per connection in `prepareDatabase` (docs/DECISIONS.md: "SQLite (GRDB, WAL)").
/// A write that is interrupted by the process being killed in the background (jetsam) never
/// leaves a half-written main file, and commits are cheaper than rollback-journal fsyncs.
/// Removed coordinates must not linger in the WAL: `secure_delete` zeroes them in the page
/// images, every write that deletes coordinates (park replace / prune, route thinning, route
/// retention purge) is followed by `checkpoint(TRUNCATE)` (cheap here: tiny database, serial queue, no readers), and
/// `journal_size_limit = 0` truncates the WAL whenever SQLite itself resets it.
///
/// ## File protection / backup
/// The `CarCrumb/` directory is created with `completeUntilFirstUserAuthentication` and is
/// excluded from backup; `-wal` / `-shm` are created inside it and inherit the class. After
/// opening, the class is also set explicitly on the db, `-wal` and `-shm`.
///
/// ## Locked device (before first unlock after a reboot)
/// Opening is lazy and retried at every call; it never crashes. Until it succeeds,
/// `beginTrip` and the reads throw `StoreError.unavailable`; `refineTripStart`, `endTrip`,
/// `clearPendingParkNote`, `saveClosedTrip` and `saveParking` are buffered in memory (bounded,
/// in order) and replayed, with the same rules, right after the first successful open. Buffered calls throw
/// `.unavailable` (except `saveClosedTrip`, which returns a provisional id) so the engine knows
/// the write is deferred. Buffered writes are lost if the process dies first.
/// Route points are the exception: `appendRoutePoints` is never buffered (a trip that began
/// while locked has no trip row, so the engine records no route for it; the trip itself is
/// still written by `saveClosedTrip`, "rotasız", with `distanceMeters = NULL`).
///
/// Threading: not thread-safe by itself; confined to the engine queue (see `DetectionStore`).
/// Privacy: no logging here at all; coordinates only go to SQLite.
public final class GRDBDetectionStore: DetectionStore {
  public static let fileName = "carcrumb.sqlite"
  static let maxPendingWrites = 64

  private let directoryProvider: () throws -> URL
  private var dbQueue: DatabaseQueue?
  private var pending: [PendingWrite] = []
  /// Provisional (negative) trip id from `saveClosedTrip` → real row id, filled at replay.
  private var provisionalTripIDs: [Int64: Int64] = [:]
  /// Provisional ids handed out for `uncertain` trips. Kept apart from the buffer so the flag
  /// survives even when the buffered closedTrip itself is evicted (bounded buffer).
  private var uncertainProvisionalIDs: Set<Int64> = []
  private var nextProvisionalID: Int64 = -1
  /// Set by `takePendingNote`: the text must not linger in the WAL.
  private var pendingNoteRemoved = false
  public private(set) var databaseURL: URL?

  /// Application Support/CarCrumb (protected, excluded from backup).
  public convenience init() {
    self.init(directoryProvider: { try ProtectedFiles.directory("CarCrumb") })
  }

  /// `directoryProvider` is called at every open attempt until one succeeds (tests pass a
  /// temporary directory, or a provider that fails first to simulate a locked device).
  public init(directoryProvider: @escaping () throws -> URL) {
    self.directoryProvider = directoryProvider
  }

  public var isOpen: Bool { dbQueue != nil }
  var pendingWriteCount: Int { pending.count }

  // MARK: Open

  private func database() throws -> DatabaseQueue {
    if let dbQueue { return dbQueue }
    let url: URL
    let queue: DatabaseQueue
    do {
      url = try directoryProvider().appendingPathComponent(Self.fileName)
      queue = try DatabaseQueue(path: url.path, configuration: Self.configuration())
      try StoreSchema.migrator.migrate(queue)
    } catch {
      // Typically: data protection before the first unlock. No error text is kept (it can
      // contain the container path); retried at the next call.
      throw StoreError.unavailable
    }
    Self.protectFiles(of: url)
    dbQueue = queue
    databaseURL = url
    flushPending(into: queue)
    return queue
  }

  private struct WALRefused: Error {}

  static func configuration() -> Configuration {
    var config = Configuration()
    config.label = "CarCrumbStore"
    config.foreignKeysEnabled = true
    config.prepareDatabase { db in
      let mode = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
      guard mode?.lowercased() == "wal" else { throw WALRefused() }
      // Deleted content is overwritten with zeros (history deletion, superseded parks).
      try db.execute(sql: "PRAGMA secure_delete = ON")
      // Truncate the WAL to 0 bytes whenever SQLite resets it (no stale frames kept on disk).
      _ = try Int.fetchOne(db, sql: "PRAGMA journal_size_limit = 0")
    }
    return config
  }

  private static func protectFiles(of dbURL: URL) {
    for suffix in ["", "-wal", "-shm"] {
      let url = URL(fileURLWithPath: dbURL.path + suffix)
      try? ProtectedFiles.protectExistingFile(at: url)
    }
    var db = dbURL
    try? ProtectedFiles.excludeFromBackup(&db)
  }

  /// Copies the WAL into the main file and truncates it to 0 bytes. Best effort: the data is
  /// already committed; a failure (BUSY) only delays it to the next one.
  private static func truncateWAL(_ queue: DatabaseQueue) {
    _ = try? queue.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
  }

  // MARK: Buffered writes

  enum PendingWrite {
    case refine(tripID: Int64, startedAt: Date)
    case end(tripID: Int64, status: TripStatus, endedAt: Date, parkFollows: Bool)
    case clearPendingNote(tripID: Int64)
    case closedTrip(provisionalID: Int64, startedAt: Date, detectedAt: Date, endedAt: Date, status: TripStatus)
    /// `uncertainTrip`: `tripID` is a provisional id whose buffered trip is `uncertain`, i.e.
    /// this is an unlinked park ("Bağlantısız park"). Its meaning lives in the trip's status,
    /// so if the id cannot be resolved at replay (the buffered trip was evicted or failed) the
    /// park is dropped instead of being written with `tripId = NULL`, where it would look like
    /// a normal, linked park (geofence anchor, kept by pruning). Same rule as the engine's
    /// "unlinked parking dropped (no trip row)".
    case park(ParkPoint, tripID: Int64?, uncertainTrip: Bool)
  }

  private func buffer(_ write: PendingWrite) {
    pending.append(write)
    if pending.count > Self.maxPendingWrites {
      // Oldest first. A dropped closedTrip leaves its park without trip; a dropped endTrip
      // leaves the trip open until `abandonOpenTrips` at a later launch.
      pending.removeFirst(pending.count - Self.maxPendingWrites)
    }
  }

  private func flushPending(into queue: DatabaseQueue) {
    let writes = pending
    pending.removeAll()
    guard !writes.isEmpty else { return }
    var replayedParks: [(ParkPoint, ParkingWriteOutcome?)] = []
    var results: [StoreWriteResult] = []
    var uncertainTrips: Set<Int64> = []
    for write in writes {
      // Same rules as a live write; a rejected or failing one is dropped.
      var outcome: ParkingWriteOutcome?
      var written = true
      do {
        outcome = try commit(write, to: queue)
      } catch {
        outcome = nil
        written = false
      }
      switch write {
      case .refine, .clearPendingNote:
        break
      case let .end(tripID, status, _, _), let .closedTrip(tripID, _, _, _, status):
        if status == .uncertain { uncertainTrips.insert(tripID) }
        results.append(.trip(status, written: written))
      case let .park(point, tripID, uncertainTrip):
        replayedParks.append((point, outcome))
        let unlinked = uncertainTrip || tripID.map { uncertainTrips.contains($0) } ?? false
        results.append(.parking(
          point.confidence, unlinked: unlinked, outcome: outcome, accuracy: point.location.accuracy))
      }
    }
    Self.truncateWAL(queue)
    // After the whole replay (the buffer is consistent again); "Park bildirimi" for a deferred
    // park is decided here, with the outcome the park really got.
    if let handler = deferredParkingHandler {
      for (point, outcome) in replayedParks { handler(point, outcome) }
    }
    if let handler = deferredWriteHandler { results.forEach(handler) }
  }

  private var deferredWriteHandler: ((StoreWriteResult) -> Void)?

  public func setDeferredWriteHandler(_ handler: @escaping (StoreWriteResult) -> Void) {
    deferredWriteHandler = handler
  }

  private var deferredParkingHandler: ((ParkPoint, ParkingWriteOutcome?) -> Void)?

  public func setDeferredParkingHandler(_ handler: @escaping (ParkPoint, ParkingWriteOutcome?) -> Void) {
    deferredParkingHandler = handler
  }

  /// Writes now, or buffers and throws `.unavailable` when the database cannot be opened.
  @discardableResult
  private func perform(_ write: PendingWrite) throws -> ParkingWriteOutcome? {
    let queue: DatabaseQueue
    do {
      queue = try database()
    } catch {
      buffer(write)
      throw error
    }
    pendingNoteRemoved = false
    defer { if pendingNoteRemoved { Self.truncateWAL(queue) } }
    let outcome = try commit(write, to: queue)
    if case .park = write, outcome?.wasWritten == true {
      // A replace or prune may have deleted a park: do not leave its frames in the WAL.
      Self.truncateWAL(queue)
    }
    return outcome
  }

  /// One transaction. A park that cannot be written also drops the note that waited for it
  /// (`endTrip` with `parkFollows` left it on the closed trip).
  private func commit(_ write: PendingWrite, to queue: DatabaseQueue) throws -> ParkingWriteOutcome? {
    do {
      return try queue.write { db in try self.apply(write, db) }
    } catch {
      if case let .park(_, tripID?, _) = write {
        _ = try? queue.write { db in try self.takePendingNote(tripID: tripID, db) }
      }
      throw error
    }
  }

  /// Removes the trip's waiting note and returns it, inside the caller's transaction.
  private func takePendingNote(tripID: Int64, _ db: Database) throws -> String? {
    guard let note = try String.fetchOne(
      db, sql: "SELECT pendingParkNote FROM trips WHERE id = ? AND pendingParkNote IS NOT NULL", arguments: [tripID])
    else { return nil }
    try db.execute(sql: "UPDATE trips SET pendingParkNote = NULL WHERE id = ?", arguments: [tripID])
    pendingNoteRemoved = true
    return note
  }

  @discardableResult
  private func apply(_ write: PendingWrite, _ db: Database) throws -> ParkingWriteOutcome? {
    switch write {
    case let .refine(tripID, startedAt):
      // Only ever earlier (the estimator looks back from detection).
      try db.execute(
        sql: "UPDATE trips SET startedAt = ? WHERE id = ? AND startedAt > ?",
        arguments: [startedAt, tripID, startedAt])
      return nil
    case let .end(tripID, status, endedAt, parkFollows):
      // Running total from appendRoutePoints (not the thinned route); the route's own sum
      // only covers a route begun by an older build. Same transaction as the close.
      let accumulated = try Double.fetchOne(db, sql: "SELECT distanceMeters FROM trips WHERE id = ?", arguments: [tripID])
      let distance = try RouteDistance.closing(
        accumulated: accumulated, routeSum: RouteDistance.meters(Self.route(tripID: tripID, db)))
      try db.execute(
        sql: "UPDATE trips SET endedAt = ?, status = ?, distanceMeters = ? WHERE id = ?",
        arguments: [endedAt, StoredTripStatus(status).rawValue, distance, tripID])
      if !parkFollows { _ = try takePendingNote(tripID: tripID, db) }
      return nil
    case let .clearPendingNote(tripID):
      _ = try takePendingNote(tripID: tripID, db)
      return nil
    case let .closedTrip(provisionalID, startedAt, detectedAt, endedAt, status):
      provisionalTripIDs[provisionalID] = try Self.insertClosedTrip(
        startedAt: startedAt, detectedAt: detectedAt, endedAt: endedAt, status: status, db)
      return nil
    case let .park(point, tripID, uncertainTrip):
      // A provisional id resolves to the row its buffered closedTrip created (nil if dropped).
      let resolved = tripID.flatMap { $0 < 0 ? provisionalTripIDs[$0] : $0 }
      if uncertainTrip, resolved == nil {
        // Unlinked park without its trip row: dropped (see `PendingWrite.park`).
        return .rejectedUncertainTrip
      }
      // Taken also when the park is rejected (same transaction).
      let pendingNote = try resolved.flatMap { try takePendingNote(tripID: $0, db) }
      return try Self.saveParking(point, tripID: resolved, newNote: pendingNote, db)
    }
  }

  // MARK: DetectionStore (writes)

  public func beginTrip(startedAt: Date) throws -> Int64 {
    try database().write { db in
      try db.execute(
        sql: "INSERT INTO trips (startedAt, detectedAt) VALUES (?, ?)",
        arguments: [startedAt, startedAt])
      return db.lastInsertedRowID
    }
  }

  public func refineTripStart(tripID: Int64, startedAt: Date) throws {
    try perform(.refine(tripID: tripID, startedAt: startedAt))
  }

  public func endTrip(tripID: Int64?, status: TripStatus, endedAt: Date, parkFollows: Bool) throws {
    guard let tripID else { return }
    try perform(.end(tripID: tripID, status: status, endedAt: endedAt, parkFollows: parkFollows))
  }

  public func saveClosedTrip(startedAt: Date, detectedAt: Date, endedAt: Date, status: TripStatus) throws -> Int64 {
    let queue: DatabaseQueue
    do {
      queue = try database()
    } catch {
      let provisional = nextProvisionalID
      nextProvisionalID -= 1
      if status == .uncertain { uncertainProvisionalIDs.insert(provisional) }
      buffer(.closedTrip(
        provisionalID: provisional, startedAt: startedAt, detectedAt: detectedAt, endedAt: endedAt, status: status))
      return provisional
    }
    return try queue.write { db in
      try Self.insertClosedTrip(startedAt: startedAt, detectedAt: detectedAt, endedAt: endedAt, status: status, db)
    }
  }

  private static func insertClosedTrip(
    startedAt: Date, detectedAt: Date, endedAt: Date, status: TripStatus, _ db: Database
  ) throws -> Int64 {
    try db.execute(
      sql: "INSERT INTO trips (startedAt, detectedAt, endedAt, status) VALUES (?, ?, ?, ?)",
      arguments: [startedAt, detectedAt, endedAt, StoredTripStatus(status).rawValue])
    return db.lastInsertedRowID
  }

  @discardableResult
  public func saveParking(_ point: ParkPoint, tripID: Int64?) throws -> ParkingWriteOutcome {
    // `perform` returns an outcome for every `.park` write it made (a deferred one throws
    // `.unavailable`). The fallback is the conservative "not stored" side, so a park is never
    // announced ("Park bildirimi") or given the geofence without a confirmed write.
    let uncertainTrip = tripID.map { uncertainProvisionalIDs.contains($0) } ?? false
    return try perform(.park(point, tripID: tripID, uncertainTrip: uncertainTrip)) ?? .notKept
  }

  /// `ParkingPolicy` inside one write transaction (decision, write and pruning are atomic).
  /// `newNote`: note of a manual pin (`ManualEdits.carriedNote`) or the trip's waiting note.
  static func saveParking(
    _ point: ParkPoint, tripID requestedTripID: Int64?, source: ParkingSource = .auto, newNote: String? = nil, _ db: Database
  ) throws -> ParkingWriteOutcome {
    var note = newNote
    var tripID: Int64?
    var tripStatus: StoredTripStatus?
    if let id = requestedTripID,
       let row = try Row.fetchOne(db, sql: "SELECT id, status FROM trips WHERE id = ?", arguments: [id]) {
      tripID = id
      tripStatus = (row["status"] as String?).flatMap(StoredTripStatus.init(rawValue:))
    } // Unknown trip (e.g. deleted): stored without trip reference.

    let sameTrip = try tripID.flatMap {
      try StoredParking.fetchOne(db, sql: "SELECT * FROM parkings WHERE tripId = ?", arguments: [$0])
    }
    let latestHigh = try StoredParking.fetchOne(
      db, sql: "SELECT * FROM parkings WHERE confidence = 'high' ORDER BY \(newestFirst) LIMIT 1")

    let outcome: ParkingWriteOutcome
    switch ParkingPolicy.decision(
      for: point, source: source, tripID: tripID, tripStatus: tripStatus, sameTrip: sameTrip, latestHigh: latestHigh) {
    case let .reject(rejection):
      return rejection
    case let .replace(existingID):
      // Delete + insert: the replacement gets a new id, i.e. it is the newest write.
      try db.execute(sql: "DELETE FROM parkings WHERE id = ?", arguments: [existingID])
      if source == .auto { note = newNote ?? sameTrip?.note } // the same park event, written again
      outcome = .replaced
    case .insert:
      outcome = .inserted
    }
    try db.execute(
      sql: """
        INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt, source, note)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        tripID, point.location.latitude, point.location.longitude, point.location.accuracy,
        point.confidence.rawValue, point.parkedAt, point.location.timestamp, source.rawValue, note,
      ])
    let newID = db.lastInsertedRowID
    // Keep the last 3 by write order (same order as ParkingPolicy.isNewer), but never the
    // newest linked park (rule 4, `ParkingPolicy.keptIDs`; decided in Swift, the table is tiny).
    let all = try StoredParking.fetchAll(db, sql: "\(parkingSelect) ORDER BY \(newestFirstParking)")
    let kept = Set(ParkingPolicy.keptIDs(newestFirst: all))
    for park in all where !kept.contains(park.id) {
      try db.execute(sql: "DELETE FROM parkings WHERE id = ?", arguments: [park.id])
    }
    // The outcome must match the stored data (the engine moves the geofence only if written).
    return kept.contains(newID) ? outcome : .notKept
  }

  /// SQL twin of `ParkingPolicy.isNewer`: write order, never the device clock.
  static let newestFirst = "id DESC"
  /// Same order for `parkingSelect` (qualified: the query joins `trips`).
  static let newestFirstParking = "p.id DESC"
  /// Park rows with the derived `unlinked` flag (`StoredParking.unlinked`): 1 when the park's
  /// trip is uncertain, 0 for another trip, NULL (= false) without trip.
  static let parkingSelect = """
    SELECT p.*, (t.status = 'uncertain') AS unlinked
    FROM parkings p LEFT JOIN trips t ON t.id = p.tripId
    """

  public func abandonOpenTrips(except tripID: Int64?) throws {
    let queue = try database()
    let clearedNotes = try queue.write { db -> Int in
      // Detach parks first: the park was not written as an unlinked one (an uncertain trip
      // only takes a low automatic park, rule 1; the trigger only checks park inserts /
      // updates, not a status change of the trip). Detached, it stays a normal park.
      try db.execute(
        sql: """
          UPDATE parkings SET tripId = NULL
          WHERE tripId IN (SELECT id FROM trips WHERE status IS NULL AND (? IS NULL OR id != ?))
          """,
        arguments: [tripID, tripID])
      try db.execute(
        sql: """
          UPDATE trips SET status = 'uncertain', endedAt = COALESCE(endedAt, startedAt)
          WHERE status IS NULL AND (? IS NULL OR id != ?)
          """,
        arguments: [tripID, tripID])
      // Also of a trip closed right before the process died (its park was never written).
      try db.execute(
        sql: "UPDATE trips SET pendingParkNote = NULL WHERE pendingParkNote IS NOT NULL AND (? IS NULL OR id != ?)",
        arguments: [tripID, tripID])
      return db.changesCount
    }
    if clearedNotes > 0 { Self.truncateWAL(queue) }
  }

  public func saveRecoveredTrips(_ trips: [TripInterval], now: Date) throws -> [Int64] {
    let candidates = trips.filter { $0.start < $0.end }.sorted { $0.start < $1.start }
    guard let firstStart = candidates.first?.start, let lastEnd = candidates.map(\.end).max() else { return [] }
    let margin = MissedTripFinder.overlapMargin
    // No coordinates are deleted here, so no WAL checkpoint is needed.
    return try database().write { db in
      // SQL narrows to the possible overlaps; the pure rule decides (same in both stores).
      let known = try StoredTrip.fetchAll(
        db, sql: "SELECT * FROM trips WHERE startedAt < ? AND (endedAt IS NULL OR endedAt > ?)",
        arguments: [lastEnd.addingTimeInterval(margin), firstStart.addingTimeInterval(-margin)]
      ).map { TripInterval(start: $0.startedAt, end: $0.endedAt ?? max(now, $0.startedAt)) }
      var ids: [Int64] = []
      for trip in MissedTripFinder.excluding(candidates, known: known) {
        let key = try Self.listKey(forStart: trip.start, db)
        try db.execute(
          sql: "INSERT INTO trips (startedAt, detectedAt, endedAt, status, listOrder) VALUES (?, ?, ?, 'recovered', ?)",
          arguments: [trip.start, trip.start, trip.end, key])
        ids.append(db.lastInsertedRowID)
      }
      return ids
    }
  }

  // MARK: Route

  @discardableResult
  public func appendRoutePoints(_ points: [RoutePoint], tripID: Int64, maxPoints: Int) throws -> RouteAppendResult {
    // Not `perform`: route points are never buffered (see the type doc).
    let queue = try database()
    let result = try queue.write { db -> RouteAppendResult in
      guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM trips WHERE id = ?)", arguments: [tripID]) == true else {
        return RouteAppendResult(storedCount: 0, thinCount: 0) // deleted / unknown trip
      }
      let maxSeq = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM trip_points WHERE tripId = ?", arguments: [tripID])
      // Running distance BEFORE thinning (the last stored point is never thinned away).
      let previous = try maxSeq.flatMap {
        try RoutePoint.fetchOne(
          db, sql: "SELECT latitude, longitude, accuracy, timestamp FROM trip_points WHERE tripId = ? AND seq = ?",
          arguments: [tripID, $0])
      }
      if let added = RouteDistance.increment(after: previous, appending: points) {
        try db.execute(
          sql: "UPDATE trips SET distanceMeters = COALESCE(distanceMeters, 0) + ? WHERE id = ?",
          arguments: [added, tripID])
      }
      var seq = (maxSeq ?? -1) + 1
      let insert = try db.makeStatement(sql: """
        INSERT INTO trip_points (tripId, seq, timestamp, latitude, longitude, accuracy)
        VALUES (?, ?, ?, ?, ?, ?)
        """)
      for point in points {
        try insert.execute(arguments: [tripID, seq, point.timestamp, point.latitude, point.longitude, point.accuracy])
        seq += 1
      }
      return try Self.thinRoute(tripID: tripID, maxPoints: maxPoints, db)
    }
    if result.thinned {
      // Thinned-out coordinates must not linger in the WAL (same rule as pruned parks).
      Self.truncateWAL(queue)
    }
    return result
  }

  /// `RouteThinning` on the stored rows (route order = seq), inside the caller's transaction.
  static func thinRoute(tripID: Int64, maxPoints: Int, _ db: Database) throws -> RouteAppendResult {
    let ids = try Int64.fetchAll(db, sql: "SELECT id FROM trip_points WHERE tripId = ? ORDER BY seq", arguments: [tripID])
    let (kept, passes) = RouteThinning.thinCounting(ids, maxCount: maxPoints)
    if passes > 0 {
      let keep = Set(kept)
      let delete = try db.makeStatement(sql: "DELETE FROM trip_points WHERE id = ?")
      for id in ids where !keep.contains(id) {
        try delete.execute(arguments: [id])
      }
    }
    return RouteAppendResult(storedCount: kept.count, thinCount: passes)
  }

  public func tripRoute(tripID: Int64) throws -> [RoutePoint] {
    try database().read { db in try Self.route(tripID: tripID, db) }
  }

  /// From the `seq` gap of the first two points (`RouteThinning.thinCount`).
  public func routeThinCount(tripID: Int64) throws -> Int {
    try database().read { db in
      let seqs = try Int64.fetchAll(
        db, sql: "SELECT seq FROM trip_points WHERE tripId = ? ORDER BY seq LIMIT 2", arguments: [tripID])
      guard seqs.count == 2 else { return 0 }
      return RouteThinning.thinCount(firstSeq: seqs[0], secondSeq: seqs[1])
    }
  }

  /// Retention purge. Dates compare correctly as stored text (see StoreSchema).
  @discardableResult
  public func purgeExpiredRoutes(olderThan cutoff: Date) throws -> Int {
    let queue = try database()
    // Closed trips only; an open trip has no endedAt (and no status).
    let expired = "SELECT id FROM trips WHERE status IS NOT NULL AND endedAt IS NOT NULL AND endedAt < ?"
    // Nothing expired (the usual daily case): no write transaction at all.
    let any = try queue.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM trip_points WHERE tripId IN (\(expired)))", arguments: [cutoff])
    } ?? false
    guard any else { return 0 }
    let deleted = try queue.write { db -> Int in
      try db.execute(sql: "DELETE FROM trip_points WHERE tripId IN (\(expired))", arguments: [cutoff])
      return db.changesCount
    }
    if deleted > 0 {
      // Purged coordinates must not linger in the WAL (same rule as thinning / pruned parks).
      Self.truncateWAL(queue)
    }
    return deleted
  }

  static func route(tripID: Int64, _ db: Database) throws -> [RoutePoint] {
    try RoutePoint.fetchAll(
      db, sql: "SELECT latitude, longitude, accuracy, timestamp FROM trip_points WHERE tripId = ? ORDER BY seq",
      arguments: [tripID])
  }

  // MARK: DetectionStore (reads)

  public func lastParking() throws -> StoredParking? {
    try database().read { db in try Self.currentParking(db) }
  }

  public func recentParkings() throws -> [StoredParking] {
    try database().read { db in
      try StoredParking.fetchAll(
        db, sql: "\(Self.parkingSelect) ORDER BY \(Self.newestFirstParking) LIMIT ?",
        arguments: [ParkingPolicy.keepCount])
    }
  }

  public func geofenceParking() throws -> StoredParking? {
    try database().read { db in try Self.geofenceParking(db) }
  }

  public func trips(limit: Int) throws -> [StoredTrip] {
    try database().read { db in
      try StoredTrip.fetchAll(
        db, sql: "SELECT * FROM trips ORDER BY \(Self.tripsNewestFirst) LIMIT ?", // write order, see DetectionStore
        arguments: [max(0, limit)])
    }
  }

  // MARK: Manual edits (ManualEdits.swift; same rules and order of checks as the in-memory store)

  /// List key of a trip: its id, or the explicit key (schema v3) of a split's second part or of a
  /// manually added / recovered trip that is not the newest (`ManualEdits.manualTripListKey`).
  static let tripListKey = "CAST(COALESCE(listOrder, id) AS REAL)"
  /// Trip list order, newest first (SQL twin of `InMemoryDetectionStore.tripsNewestFirst`).
  static let tripsNewestFirst = "\(tripListKey) DESC, id DESC"

  /// One write transaction (rolled back when `body` throws, e.g. a `ManualEditError`), then a
  /// WAL checkpoint(TRUNCATE): an edit may have deleted coordinates (park, route points), and
  /// they must not linger in the WAL. Not buffered: `.unavailable` before the first unlock.
  private func manualEdit(_ body: (Database) throws -> ManualEditResult) throws -> ManualEditResult {
    let queue = try database()
    let result = try queue.write { db in try body(db) }
    Self.truncateWAL(queue)
    return result
  }

  private static func currentParking(_ db: Database) throws -> StoredParking? {
    try StoredParking.fetchOne(db, sql: "\(parkingSelect) ORDER BY \(newestFirstParking) LIMIT 1")
  }

  /// SQL twin of `ParkingPolicy.geofenceParking`: the newest park, also an unlinked one
  /// (wake source only, 22 Dec 2026), i.e. the current park.
  private static func geofenceParking(_ db: Database) throws -> StoredParking? {
    try currentParking(db)
  }

  private static func parks(_ db: Database) throws -> ManualEditResult.Parks {
    ManualEditResult.Parks(current: try currentParking(db), geofence: try geofenceParking(db))
  }

  private static func closedTrip(_ id: Int64, _ db: Database) throws -> StoredTrip {
    guard let trip = try StoredTrip.fetchOne(db, sql: "SELECT * FROM trips WHERE id = ?", arguments: [id]) else {
      throw ManualEditError.tripNotFound
    }
    guard trip.status != nil, trip.endedAt != nil else { throw ManualEditError.tripOpen }
    return trip
  }

  private static func listKey(_ id: Int64, _ db: Database) throws -> Double {
    try Double.fetchOne(db, sql: "SELECT \(tripListKey) FROM trips WHERE id = ?", arguments: [id]) ?? Double(id)
  }

  /// `ManualEdits.manualTripListKey` for a trip about to be inserted.
  private static func listKey(forStart startedAt: Date, _ db: Database) throws -> Double? {
    let previous = try Row.fetchOne(
      db,
      sql: """
        SELECT id, \(tripListKey) AS listKey FROM trips WHERE startedAt < ?
        ORDER BY startedAt DESC, \(tripListKey) DESC, id DESC LIMIT 1
        """,
      arguments: [startedAt])
    let previousID = previous.map { row -> Int64 in row["id"] }
    let previousKey = previous.map { row -> Double in row["listKey"] } // never NULL (COALESCE)
    let newestID = try Int64.fetchOne(db, sql: "SELECT id FROM trips ORDER BY \(tripsNewestFirst) LIMIT 1")
    let next = try previousKey.flatMap {
      try Double.fetchOne(
        db, sql: "SELECT MIN(\(tripListKey)) FROM trips WHERE \(tripListKey) > ?", arguments: [$0])
    }
    let minimum = try Double.fetchOne(db, sql: "SELECT MIN(\(tripListKey)) FROM trips")
    return ManualEdits.manualTripListKey(
      previousKey: previousKey,
      previousIsNewest: previousID != nil && previousID == newestID,
      nextKeyAfterPrevious: next,
      minimumKey: minimum)
  }

  @discardableResult
  public func setTripConfirmed(tripID: Int64, confirmed: Bool) throws -> ManualEditResult {
    try manualEdit { db in
      let trip = try Self.closedTrip(tripID, db)
      if !confirmed && trip.source == .manual { throw ManualEditError.manualTrip }
      let before = try Self.parks(db)
      if confirmed {
        // No retroactive park; an unlinked park of the trip becomes a normal one (the flag is
        // derived from the status), so the geofence may move to it (`parks` after).
        if trip.status != .confirmed {
          try db.execute(sql: "UPDATE trips SET status = 'confirmed' WHERE id = ?", arguments: [tripID])
        }
      } else {
        // "Benim aracım değildi": the trip's park goes, also the unlinked park of an already
        // uncertain trip. Park first (the trigger only guards park inserts / updates, not a
        // status change of the trip; a high park must never sit on an uncertain trip).
        try db.execute(sql: "DELETE FROM parkings WHERE tripId = ?", arguments: [tripID])
        if trip.status != .uncertain {
          try db.execute(sql: "UPDATE trips SET status = 'uncertain' WHERE id = ?", arguments: [tripID])
        }
      }
      return .make(tripID: tripID, before: before, after: try Self.parks(db))
    }
  }

  @discardableResult
  public func setManualParking(latitude: Double, longitude: Double, tripID requested: Int64?, now: Date) throws -> ManualEditResult {
    try ManualEdits.validateCoordinate(latitude: latitude, longitude: longitude)
    return try manualEdit { db in
      let newest = try StoredTrip.fetchOne(db, sql: "SELECT * FROM trips ORDER BY \(Self.tripsNewestFirst) LIMIT 1")
      let tripID: Int64?
      if let requested {
        let row = try StoredTrip.fetchOne(db, sql: "SELECT * FROM trips WHERE id = ?", arguments: [requested])
        tripID = try ManualEdits.manualParkingTrip(requested: row, newest: newest).get()
      } else {
        tripID = try ManualEdits.manualParkingTrip(newest: newest, now: now).get()
      }
      let before = try Self.parks(db)
      let point = ManualEdits.manualParkPoint(latitude: latitude, longitude: longitude, at: now)
      let note = ManualEdits.carriedNote(from: before.geofence, to: point, newest: newest)
      if note != nil, let old = before.geofence {
        // Moved, not copied: the old row may stay as an alternative.
        try db.execute(sql: "UPDATE parkings SET note = NULL WHERE id = ?", arguments: [old.id])
      }
      _ = try Self.saveParking(point, tripID: tripID, source: .manual, newNote: note, db) // high + manual: always written
      var result = ManualEditResult.make(tripID: tripID, before: before, after: try Self.parks(db))
      result.correctedMeters = ManualEdits.correctedMeters(from: before.geofence, to: point, newestTripID: newest?.id)
      return result
    }
  }

  @discardableResult
  public func addManualTrip(startedAt: Date, endedAt: Date, distanceMeters: Double?, now: Date) throws -> ManualEditResult {
    // Validation first: no database needed to refuse it (same as the coordinate check).
    try ManualEdits.validateManualTrip(startedAt: startedAt, endedAt: endedAt, distanceMeters: distanceMeters, now: now)
    return try manualEdit { db in
      guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM trips WHERE status IS NULL)") != true else {
        throw ManualEditError.tripOpen
      }
      // SQL narrows to the candidates (index on startedAt; dates compare as text), the pure
      // rule decides, so both stores share `ManualEdits.overlaps` exactly.
      let candidates = try StoredTrip.fetchAll(
        db, sql: "SELECT * FROM trips WHERE startedAt < ? AND (endedAt IS NULL OR endedAt > ?)",
        arguments: [endedAt, startedAt])
      guard !candidates.contains(where: { ManualEdits.overlaps(start: startedAt, end: endedAt, with: $0, now: now) }) else {
        throw ManualEditError.tripOverlap
      }
      let before = try Self.parks(db)
      let key = try Self.listKey(forStart: startedAt, db)
      try db.execute(
        sql: """
          INSERT INTO trips (startedAt, detectedAt, endedAt, status, distanceMeters, listOrder, source)
          VALUES (?, ?, ?, 'confirmed', ?, ?, 'manual')
          """,
        arguments: [startedAt, startedAt, endedAt, distanceMeters, key])
      return .make(tripID: db.lastInsertedRowID, before: before, after: try Self.parks(db))
    }
  }

  @discardableResult
  public func deleteTrip(tripID: Int64) throws -> ManualEditResult {
    try manualEdit { db in
      let trip = try Self.closedTrip(tripID, db)
      let newestID = try Int64.fetchOne(db, sql: "SELECT id FROM trips ORDER BY \(Self.tripsNewestFirst) LIMIT 1")
      let before = try Self.parks(db)
      // Explicit (not relying on CASCADE / SET NULL): the park must go, not be detached.
      try db.execute(sql: "DELETE FROM trip_points WHERE tripId = ?", arguments: [tripID])
      try db.execute(sql: "DELETE FROM parkings WHERE tripId = ?", arguments: [tripID])
      try db.execute(sql: "DELETE FROM trip_bt_ports WHERE tripId = ?", arguments: [tripID])
      try db.execute(sql: "DELETE FROM trips WHERE id = ?", arguments: [tripID])
      var result = ManualEditResult.make(tripID: tripID, before: before, after: try Self.parks(db))
      result.deletedTrip = trip.endedAt.map { TripInterval(start: trip.startedAt, end: $0) }
      result.deletedNewestTrip = newestID == tripID
      return result
    }
  }

  @discardableResult
  public func splitTrip(tripID: Int64, pointIndex: Int) throws -> ManualEditResult {
    try manualEdit { db in
      let trip = try Self.closedTrip(tripID, db)
      guard trip.source == .auto else { throw ManualEditError.manualTrip }
      let rows = try Row.fetchAll(
        db, sql: "SELECT seq, latitude, longitude, accuracy, timestamp FROM trip_points WHERE tripId = ? ORDER BY seq",
        arguments: [tripID])
      let route = try rows.map { try RoutePoint(row: $0) }
      let plan = try ManualEdits.splitPlan(trip: trip, route: route, index: pointIndex)
      let splitSeq: Int64 = rows[plan.index]["seq"]
      let before = try Self.parks(db)

      let key = try Self.listKey(tripID, db)
      let next = try Double.fetchOne(
        db, sql: "SELECT MIN(\(Self.tripListKey)) FROM trips WHERE \(Self.tripListKey) > ?", arguments: [key])
      try db.execute(
        sql: """
          INSERT INTO trips (startedAt, detectedAt, endedAt, status, distanceMeters, listOrder)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          plan.splitAt, plan.splitAt, trip.endedAt, trip.status?.rawValue, plan.secondDistance,
          ManualEdits.listKeyAfter(key, next: next),
        ])
      let newID = db.lastInsertedRowID
      try db.execute(
        sql: "UPDATE trips SET endedAt = ?, detectedAt = ?, distanceMeters = ? WHERE id = ?",
        arguments: [plan.splitAt, plan.firstDetectedAt, plan.firstDistance, tripID])
      // Later points move with their seq (unique per trip; the new trip had none). The split
      // point stays in the first part and is copied as the second part's first point.
      try db.execute(
        sql: "UPDATE trip_points SET tripId = ? WHERE tripId = ? AND seq > ?", arguments: [newID, tripID, splitSeq])
      let p = route[plan.index]
      try db.execute(
        sql: "INSERT INTO trip_points (tripId, seq, timestamp, latitude, longitude, accuracy) VALUES (?, ?, ?, ?, ?, ?)",
        arguments: [newID, splitSeq, p.timestamp, p.latitude, p.longitude, p.accuracy])
      // The park belongs to the end of the trip, i.e. the second part (same status, so the
      // uncertain-trip trigger cannot fire: an uncertain trip only has a low automatic park).
      try db.execute(sql: "UPDATE parkings SET tripId = ? WHERE tripId = ?", arguments: [newID, tripID])
      return .make(tripID: newID, before: before, after: try Self.parks(db))
    }
  }

  @discardableResult
  public func mergeTrips(_ firstID: Int64, _ secondID: Int64) throws -> ManualEditResult {
    guard firstID != secondID else { throw ManualEditError.tripsNotAdjacent }
    return try manualEdit { db in
      let a = try Self.closedTrip(firstID, db)
      let b = try Self.closedTrip(secondID, db)
      guard a.source == .auto, b.source == .auto else { throw ManualEditError.manualTrip }
      let ka = try Self.listKey(a.id, db), kb = try Self.listKey(b.id, db)
      let (earlier, later, earlierKey) = (ka, a.id) < (kb, b.id) ? (a, b, ka) : (b, a, kb)
      // The trip right after `earlier` in list order must be `later` (open trips count too).
      let following = try Int64.fetchOne(
        db,
        sql: """
          SELECT id FROM trips
          WHERE \(Self.tripListKey) > ? OR (\(Self.tripListKey) = ? AND id > ?)
          ORDER BY \(Self.tripListKey) ASC, id ASC LIMIT 1
          """,
        arguments: [earlierKey, earlierKey, earlier.id])
      guard following == later.id else { throw ManualEditError.tripsNotAdjacent }
      let before = try Self.parks(db)

      let endpoint = "SELECT id, seq, latitude, longitude, accuracy, timestamp FROM trip_points WHERE tripId = ? ORDER BY seq"
      let earlierLast = try Row.fetchOne(db, sql: endpoint + " DESC LIMIT 1", arguments: [earlier.id])
      let laterFirst = try Row.fetchOne(db, sql: endpoint + " ASC LIMIT 1", arguments: [later.id])
      let earlierLastPoint = try earlierLast.map { try RoutePoint(row: $0) }
      let laterFirstPoint = try laterFirst.map { try RoutePoint(row: $0) }
      let status = ManualEdits.mergedStatus(earlier.status ?? .uncertain, later.status ?? .uncertain)
      let distance = ManualEdits.mergedDistance(
        first: earlier.distanceMeters, second: later.distanceMeters,
        firstLast: earlierLastPoint, secondFirst: laterFirstPoint)

      // Parks: the stop in between is gone; an uncertain result has no park at all (also no
      // unlinked one: docs/DECISIONS.md "Birleştirme", sonuç belirsizse park da silinir).
      try db.execute(sql: "DELETE FROM parkings WHERE tripId = ?", arguments: [earlier.id])
      if status == .uncertain {
        try db.execute(sql: "DELETE FROM parkings WHERE tripId = ?", arguments: [later.id])
      }
      // Route: shift the later trip's seqs above both old ranges (no transient UNIQUE clash:
      // every new seq is above the later trip's old maximum), then move the earlier points in.
      let earlierMax = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM trip_points WHERE tripId = ?", arguments: [earlier.id])
      let laterMax = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM trip_points WHERE tripId = ?", arguments: [later.id])
      if let earlierMax, let laterMax {
        try db.execute(
          sql: "UPDATE trip_points SET seq = seq + ? WHERE tripId = ?", arguments: [earlierMax + laterMax + 2, later.id])
      }
      // Copy left by an earlier split (`ManualEdits.mergedRoute`): drop the later's duplicate head.
      if let earlierLastPoint, let laterFirstPoint, earlierLastPoint == laterFirstPoint, let laterFirst {
        try db.execute(sql: "DELETE FROM trip_points WHERE id = ?", arguments: [laterFirst["id"] as Int64])
      }
      try db.execute(sql: "UPDATE trip_points SET tripId = ? WHERE tripId = ?", arguments: [later.id, earlier.id])
      // Bluetooth sightings: the merged trip had every device of both (its own name wins).
      try db.execute(
        sql: "INSERT OR IGNORE INTO trip_bt_ports (tripId, uid, name) SELECT ?, uid, name FROM trip_bt_ports WHERE tripId = ?",
        arguments: [later.id, earlier.id])
      try db.execute(sql: "DELETE FROM trip_bt_ports WHERE tripId = ?", arguments: [earlier.id])
      try db.execute(
        sql: "UPDATE trips SET startedAt = ?, detectedAt = ?, status = ?, distanceMeters = ? WHERE id = ?",
        arguments: [earlier.startedAt, earlier.detectedAt, status.rawValue, distance, later.id])
      try db.execute(sql: "DELETE FROM trips WHERE id = ?", arguments: [earlier.id])
      return .make(tripID: later.id, before: before, after: try Self.parks(db))
    }
  }

  // MARK: Park note (docs/DECISIONS.md "Otopark notu")

  public func setParkingNote(parkingID: Int64, note: String?) throws {
    let text = try ParkingNote.normalize(note)
    let queue = try database()
    try queue.write { db in
      try db.execute(sql: "UPDATE parkings SET note = ? WHERE id = ?", arguments: [text, parkingID])
      guard db.changesCount > 0 else { throw ParkingNoteError.parkingNotFound }
    }
    // The replaced text must not linger in the WAL (same rule as deleted coordinates).
    Self.truncateWAL(queue)
  }

  public func setTripParkingNote(tripID: Int64, note: String?, beingParked: Bool) throws {
    let text = try ParkingNote.normalize(note)
    let queue = try database()
    try queue.write { db in
      try db.execute(sql: "UPDATE parkings SET note = ? WHERE tripId = ?", arguments: [text, tripID])
      if db.changesCount > 0 { return }
      guard beingParked else { throw ParkingNoteError.parkingNotFound }
      try db.execute(
        sql: "UPDATE trips SET pendingParkNote = ? WHERE id = ? AND status IS NULL", arguments: [text, tripID])
      guard db.changesCount > 0 else { throw ParkingNoteError.parkingNotFound }
    }
    Self.truncateWAL(queue)
  }

  public func clearPendingParkNote(tripID: Int64) throws {
    try perform(.clearPendingNote(tripID: tripID))
  }

  // MARK: History deletion

  /// Rows → VACUUM (rebuilds the file without the freed pages) → checkpoint(TRUNCATE)
  /// (copies the WAL into the main file and truncates `-wal` to 0 bytes, so no deleted
  /// content survives in the WAL either). `secure_delete` additionally zeroes freed pages.
  /// `sqlite_sequence` is kept on purpose (ids are never reused, see StoreSchema).
  public func deleteAllHistory() throws {
    pending.removeAll()
    provisionalTripIDs.removeAll()
    uncertainProvisionalIDs.removeAll()
    let queue = try database()
    try queue.write { db in
      // trip_points would also go with the trips (ON DELETE CASCADE); deleted explicitly so
      // the step does not depend on the foreign-key setting of the connection.
      try db.execute(sql: "DELETE FROM trip_points")
      try db.execute(sql: "DELETE FROM parkings")
      try db.execute(sql: "DELETE FROM trip_bt_ports")
      try db.execute(sql: "DELETE FROM trips")
      // car_devices is kept: the user's answers are settings, not trip history.
    }
    try queue.writeWithoutTransaction { db in
      try db.execute(sql: "VACUUM")
      _ = try db.checkpoint(.truncate)
    }
  }

  // MARK: Car devices (CarDevices.swift; same rules as the in-memory store)
  //
  // Not buffered (`database()` throws `.unavailable` before the first unlock). Ids and names
  // are personal identifiers: no logging here at all.

  public func recordTripBluetoothDevices(_ devices: [BluetoothAudioDevice], tripID: Int64) throws {
    let recordable = CarDevices.recordable(devices)
    guard !recordable.isEmpty else { return }
    try database().write { db in
      guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM trips WHERE id = ?)", arguments: [tripID]) == true else {
        return // deleted / unknown trip
      }
      for device in recordable {
        try db.execute(
          sql: "INSERT OR IGNORE INTO trip_bt_ports (tripId, uid, name) VALUES (?, ?, ?)",
          arguments: [tripID, device.uid, device.name])
      }
    }
  }

  public func tripBluetoothDevices(tripID: Int64) throws -> [BluetoothAudioDevice] {
    try database().read { db in
      try Row.fetchAll(db, sql: "SELECT uid, name FROM trip_bt_ports WHERE tripId = ? ORDER BY uid", arguments: [tripID])
        .map { BluetoothAudioDevice(uid: $0["uid"], name: $0["name"]) }
    }
  }

  public func carDeviceSuggestion() throws -> CarDeviceSuggestion? {
    try database().read { db in
      let sightings = try Row.fetchAll(
        db,
        sql: """
          SELECT p.tripId, p.uid, p.name, t.startedAt, t.endedAt FROM trip_bt_ports p JOIN trips t ON t.id = p.tripId
          WHERE t.status IS NOT NULL
          """
      ).map {
        TripDeviceSighting(tripID: $0["tripId"], uid: $0["uid"], name: $0["name"],
                           tripStartedAt: $0["startedAt"], tripEndedAt: $0["endedAt"])
      }
      let decided = Set(try String.fetchAll(db, sql: "SELECT uid FROM car_devices"))
      return CarDevices.suggestion(sightings: sightings, decided: decided)
    }
  }

  @discardableResult
  public func answerCarDevice(uid: String, isCar: Bool, fallbackName: String?, now: Date) throws -> CarDevice {
    guard CarDevices.isValidUID(uid) else { throw CarDeviceError.invalidDevice }
    return try database().write { db in
      let lastTripName = try String.fetchOne(
        db, sql: "SELECT name FROM trip_bt_ports WHERE uid = ? ORDER BY tripId DESC LIMIT 1", arguments: [uid])
      let name = try CarDevices.answerName(lastTripName: lastTripName, fallbackName: fallbackName)
      let device = CarDevice(uid: uid, name: name, state: isCar ? .accepted : .rejected, decidedAt: now)
      try db.execute(
        sql: """
          INSERT INTO car_devices (uid, name, state, decidedAt) VALUES (?, ?, ?, ?)
          ON CONFLICT(uid) DO UPDATE SET name = excluded.name, state = excluded.state, decidedAt = excluded.decidedAt
          """,
        arguments: [uid, name, device.state.rawValue, now])
      return device
    }
  }

  public func carDevices(state: CarDeviceState) throws -> [CarDevice] {
    try database().read { db in
      try Row.fetchAll(
        db, sql: "SELECT uid, name, state, decidedAt FROM car_devices WHERE state = ? ORDER BY decidedAt DESC, uid",
        arguments: [state.rawValue]
      ).compactMap { row in
        guard let state = CarDeviceState(rawValue: row["state"]) else { return nil }
        return CarDevice(uid: row["uid"], name: row["name"], state: state, decidedAt: row["decidedAt"])
      }
    }
  }

  public func allCarDevices() throws -> [CarDevice] {
    let devices = try database().read { db in
      try Row.fetchAll(db, sql: "SELECT uid, name, state, decidedAt FROM car_devices").compactMap { row -> CarDevice? in
        guard let state = CarDeviceState(rawValue: row["state"]) else { return nil }
        return CarDevice(uid: row["uid"], name: row["name"], state: state, decidedAt: row["decidedAt"])
      }
    }
    // Same pure order as the in-memory store (a handful of rows).
    return CarDevices.listOrder(devices)
  }

  public func removeCarDevice(uid: String) throws {
    try database().write { db in
      try db.execute(sql: "DELETE FROM car_devices WHERE uid = ?", arguments: [uid])
    }
  }

  // MARK: Test support

  func read<T>(_ block: (Database) throws -> T) throws -> T {
    try database().read(block)
  }
}
