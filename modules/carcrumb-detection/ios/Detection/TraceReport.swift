import Foundation

/// Off-device analysis of a sensor trace (docs/FIELD_TEST.md "Kayıt tekrar (replay)"): replays
/// the records through the reducer exactly like `TraceReplayer` (`TraceReplayer.step`) and
/// describes when departure / parking were detected, how late, where the park point lies
/// relative to the walking start and the last fix, and whether the trip start point
/// ("Başlangıç noktası") was seeded. The same trace can be re-run after a code change and the
/// outputs compared.
///
/// Pure value type: no I/O, no printing, no logging. It is compiled into the app pod too
/// (ios/Detection) where nothing calls it; the `carcrumb-replay` command-line tool
/// (ios/Replay, SwiftPM only, excluded from the podspec) reads the file and prints it.
///
/// Privacy: the output never contains coordinates (not even anonymised ones; distances in
/// metres only), absolute dates (times are relative to the first record), Bluetooth device
/// names or uids (audio route ports by type only).
public struct TraceReport: Equatable, Sendable {
  /// One timeline line. `offset`: seconds since the first record.
  public struct Entry: Equatable, Codable, Sendable {
    public var offset: Double
    /// state, wake, motion, carLink, signal, route, restore, gps, trip, park, geofence, start, note
    public var kind: String
    public var text: String
  }

  public struct Park: Equatable, Codable, Sendable {
    /// "high" / "low".
    public var confidence: String
    /// When the park was written (relative s).
    public var detectedAt: Double
    /// Timestamp of the park point fix (relative s).
    public var pointAt: Double
    /// Walking start the park belongs to (relative s); nil for timeout parks without walking.
    public var walkingStartAt: Double?
    /// detectedAt - walkingStartAt.
    public var confirmDelaySeconds: Double?
    /// Park point → last fix taken at or before the walking start.
    public var distanceFromWalkStartFixMeters: Int?
    /// Park point → last fix received before the park was written.
    public var distanceFromLastFixMeters: Int?
  }

  public enum StartPointOutcome: String, Codable, Sendable {
    /// `beginTrip(startPoint:)` carried the departure park.
    case seeded
    /// `setTripStartPoint`: a later usable fix decided it.
    case seededDeferred
    /// Still waiting for a usable fix (trace ended or trip still open).
    case pending
    /// Decided negatively: the departure park was too far from the deciding fix.
    case tooFar
    /// No usable fix within `startPointPendingWindow`.
    case expired
    /// The trip ended (or was split) before a usable fix decided it.
    case notDecided
    /// No departure park known in the replay (trip from IDLE; a trace never carries the park
    /// the phone restored at launch).
    case noDeparture
    /// New piece of a short-stop split without a start point (stop too far or too inaccurate);
    /// with one it is `seeded`.
    case shortStopSplit
    /// Trip restored from a `restore` record (began before this trace).
    case restored
  }

  public struct TripSummary: Equatable, Codable, Sendable {
    public var index: Int
    /// "wake", "shortStopSplit", "restore".
    public var origin: String
    public var wakeAt: Double?
    /// First Core Motion `automotive` of this cycle (its `startedAt` when recorded).
    public var firstAutomotiveAt: Double?
    public var maybeDrivingAt: Double?
    /// Driving confirmed (`beginTrip`).
    public var drivingAt: Double?
    /// Reducer trip start (MAYBE_DRIVING since, or the split time).
    public var startAt: Double
    /// drivingAt - firstAutomotiveAt.
    public var confirmDelaySeconds: Double?
    /// maybeDrivingAt - firstAutomotiveAt.
    public var maybeDrivingDelaySeconds: Double?
    public var endedAt: Double?
    public var endDetectedAt: Double?
    /// "confirmed" / "uncertain"; nil while still open at the end of the trace.
    public var status: String?
    public var park: Park?
    public var startPoint: StartPointOutcome
    /// Departure park → the fix that decided (or would have decided) the start point.
    public var startPointDistanceMeters: Int?
  }

  public struct Header: Equatable, Codable, Sendable {
    public var recordCount: Int
    /// Latest minus earliest record time (records are normally in time order; a clock change
    /// on the phone can break that, so this is not simply the last offset).
    public var spanSeconds: Double
    /// Offset of the last record in file order (relative to the first record, may be negative
    /// after a clock change).
    public var lastOffset: Double
    public var recordTypes: [String: Int]
    public var finalState: String
  }

  public var header: Header
  public var timeline: [Entry]
  public var trips: [TripSummary]

  public init(header: Header, timeline: [Entry], trips: [TripSummary]) {
    self.header = header
    self.timeline = timeline
    self.trips = trips
  }
}

extension TraceReport: Codable {}

// MARK: - Analysis

extension TraceReport {
  public static func analyze(
    _ records: [TraceRecord], replayer: TraceReplayer = TraceReplayer(), from start: DetectionState = .idle
  ) -> TraceReport {
    var builder = Builder(replayer: replayer, origin: records.first?.time ?? Date(timeIntervalSince1970: 0), state: start)
    for record in records { builder.apply(record) }
    return builder.finish(recordCount: records.count, records: records)
  }

  public static func analyze(jsonLines data: Data, replayer: TraceReplayer = TraceReplayer()) throws -> TraceReport {
    analyze(try TraceFormat.decodeLines(data), replayer: replayer)
  }
}

private struct Builder {
  let replayer: TraceReplayer
  let origin: Date
  var state: DetectionState
  var timeline: [TraceReport.Entry] = []
  var trips: [TraceReport.TripSummary] = []
  /// Index into `trips` of the trip open in the replay.
  var open: Int?
  /// Fixes seen so far, only to compute distances (never written out).
  var fixes: [LocationSample] = []
  // Current cycle (before a trip begins).
  var cycleWake: Date?
  var cycleAutomotive: Date?
  var cycleMaybeDriving: Date?
  var lastRoute: (carLink: Bool, knownCar: Bool, outputs: [String])?
  var lastCarLinkEvent: Bool?
  var lastSignalDegraded: Bool?
  var now: Double = 0

  init(replayer: TraceReplayer, origin: Date, state: DetectionState) {
    self.replayer = replayer
    self.origin = origin
    self.state = state
  }

  var config: DetectionConfig { replayer.reducer.config }

  func rel(_ date: Date) -> Double { ReportFormat.round1(date.timeIntervalSince(origin)) }

  mutating func add(_ kind: String, _ text: String) {
    timeline.append(TraceReport.Entry(offset: now, kind: kind, text: text))
  }

  mutating func apply(_ record: TraceRecord) {
    now = rel(record.time)
    let fix: LocationSample? = { if case let .location(s)? = record.event { return s } else { return nil } }()
    describeInput(record)
    if let fix { fixes.append(fix) }

    let previous = state
    let (next, effects) = replayer.step(state, record)
    state = next

    if next.name != previous.name {
      add("state", "\(previous.name) → \(next.name) (\(record.typeName)\(Self.detail(record)))")
    }
    if case .maybeDriving = next, !previous.isTripOrMaybeDriving {
      cycleMaybeDriving = record.time
    }

    let splitting = effects.isShortStopSplit
    let sourceTrip: Trip? = {
      if case let .restore(persisted) = record.payload { return persisted.state.reportTrip }
      return previous.reportTrip
    }()
    var closedIndex: Int?
    for effect in effects {
      switch effect {
      case .startGPS:
        add("gps", "GPS açık")
      case .stopGPS:
        add("gps", "GPS kapalı")
      case let .beginTrip(startedAt, _) where effects.isWholeTrip:
        beginShortTrip(startedAt: startedAt)
      case let .beginTrip(startedAt, startPoint):
        beginTrip(startedAt: startedAt, startPoint: startPoint, previous: previous, next: next, fix: fix, splitting: splitting)
      case let .setTripStartPoint(point):
        if let i = open {
          let distance = fix.map { ReportFormat.metres(point.distance(to: $0)) }
          trips[i].startPoint = .seededDeferred
          trips[i].startPointDistanceMeters = distance
          add("start", "Başlangıç noktası eklendi (ertelenmiş karar)\(distance.map { "; park → karar veren konum \($0) m" } ?? "")")
        }
      case let .endTrip(status, endedAt):
        closedIndex = endTrip(status: status, endedAt: endedAt, sourceTrip: sourceTrip, splitting: splitting)
      case let .saveParking(point):
        savePark(point, into: closedIndex ?? open ?? trips.indices.last,
                 walkingStart: Self.walkingStart(previous, record: record, splitting: splitting), record: record)
      case let .setGeofence(_, radius):
        add("geofence", "Uyandırma geofence'i kuruldu (\(ReportFormat.metres(radius)) m)")
      case .clearGeofence:
        add("geofence", "Geofence kaldırıldı")
      case .queryStopSteps:
        add("note", "Yürüme bildirimi yok: duruştan beri atılan adımlar sorgulandı")
      case .startAltimeter, .stopAltimeter:
        break
      }
    }

    noteDroppedPending(previous: previous, next: next, effects: effects, record: record, fix: fix)

    // Restore into an open trip that the replay did not see begin.
    if open == nil, let trip = next.reportTrip, case .restore = record.payload {
      openRestored(trip)
    }
    // Unconfirmed MAYBE_DRIVING fell back, or a restore left the trip without an endTrip.
    if !next.isTripOrMaybeDriving, !effects.contains(where: \.isEndTrip) {
      if case .maybeDriving = previous {
        add("note", "Sürüş doğrulanmadı (MAYBE_DRIVING zaman aşımı)")
        resetCycle()
      }
      if let i = open {
        add("note", "Yolculuk #\(trips[i].index) kayıtta kapanmadan bitti (yeniden başlatma)")
        open = nil
        resetCycle()
      }
    }
  }

  mutating func resetCycle() {
    cycleWake = nil
    cycleAutomotive = nil
    cycleMaybeDriving = nil
  }

  // MARK: Inputs

  mutating func describeInput(_ record: TraceRecord) {
    switch record.payload {
    case let .event(event):
      switch event {
      case let .wake(source):
        add("wake", "Uyanma: \(source.rawValue)")
        if open == nil, !state.isTripOrMaybeDriving { cycleWake = record.time }
      case let .motion(activity, startedAt):
        let began = startedAt ?? record.time
        if activity == .automotive, open == nil, cycleAutomotive == nil {
          cycleAutomotive = began
          add("motion", "İlk automotive (Core Motion), başlangıcı \(ReportFormat.clock(rel(began)))")
        } else if (activity == .walking || activity == .running), state.reportTrip != nil {
          let late = record.time.timeIntervalSince(began)
          add("motion", "\(activity.rawValue) raporu, başlangıcı \(ReportFormat.clock(rel(began))) (\(ReportFormat.seconds(late)) geç)")
        }
      case let .carLink(connected):
        if lastCarLinkEvent != connected {
          add("carLink", connected ? "Araç bağlantısı: bağlandı" : "Araç bağlantısı: koptu")
        }
        lastCarLinkEvent = connected
      case let .locationSignal(degraded):
        if lastSignalDegraded != degraded {
          add("signal", degraded ? "Konum sinyali zayıf (unavailable / accuracy limited)" : "Konum sinyali düzeldi")
        }
        lastSignalDegraded = degraded
      case let .stopSteps(_, count):
        add("note", "Duruştan beri atılan adım: \(count.map(String.init) ?? "okunamadı")")
      case .location, .tick, .altitude, .steps, .pedometerAvailability, .shortTrip:
        break
      }
    case let .restore(persisted):
      add("restore", "Uygulama yeniden başladı, geri yüklenen durum: \(persisted.state.name)")
    case let .restoreResting(name, _):
      // Free text from the file: echoed only when it is one of the two expected names.
      let shown = name == "IDLE" || name == "PARKED" ? name : "?"
      add("restore", "Uygulama yeniden başladı, geri yüklenen durum: \(shown)")
    case let .route(route):
      // Port types only; uid / name are never read here.
      let outputs = route.ports.filter(\.output).map(\.type)
      let changed = lastRoute.map { $0.carLink != route.carLink || $0.knownCar != route.knownCarConnected || $0.outputs != outputs } ?? true
      if changed {
        let link = route.carLink ? "var" : "yok"
        let known = route.knownCarConnected ? ", kayıtlı araç cihazı bağlı" : ""
        let out = outputs.isEmpty ? "-" : outputs.joined(separator: ", ")
        add("route", "Ses yolu (\(route.reason.rawValue)): araç bağlantısı \(link)\(known); çıkış: \(out)")
      }
      lastRoute = (route.carLink, route.knownCarConnected, outputs)
    case .liveStationary:
      break
    }
  }

  static func detail(_ record: TraceRecord) -> String {
    guard let event = record.event else { return "" }
    switch event {
    case let .location(s):
      let speed = s.speed < 0 ? "hız ?" : "hız \(ReportFormat.dec1(s.speed)) m/s"
      let accuracy = s.accuracy < 0 ? "doğruluk ?" : "±\(ReportFormat.metres(s.accuracy)) m"
      return ": \(speed), \(accuracy)"
    case let .motion(activity, _): return ": \(activity.rawValue)"
    case let .wake(source): return ": \(source.rawValue)"
    case let .carLink(connected): return connected ? ": bağlandı" : ": koptu"
    case let .locationSignal(degraded): return degraded ? ": zayıf" : ": düzeldi"
    case .tick, .altitude, .steps, .stopSteps, .pedometerAvailability, .shortTrip: return ""
    }
  }

  // MARK: Trips

  mutating func beginTrip(
    startedAt: Date, startPoint: LocationSample?, previous: DetectionState, next: DetectionState,
    fix: LocationSample?, splitting: Bool
  ) {
    let index = trips.count + 1
    var trip = TraceReport.TripSummary(index: index, origin: splitting ? "shortStopSplit" : "wake",
                                drivingAt: now, startAt: rel(startedAt), startPoint: .noDeparture)
    if splitting {
      trip.startPoint = startPoint == nil ? .shortStopSplit : .seeded
      add("trip", "Kısa durak: yolculuk bölündü, #\(index) başladı (başlangıcı \(ReportFormat.clock(trip.startAt)))")
      if let startPoint {
        let distance = fix.map { ReportFormat.metres(startPoint.distance(to: $0)) }
        trip.startPointDistanceMeters = distance
        add("start", "Başlangıç noktası eklendi: durak noktası → ilk hızlı konum \(distance.map { "\($0) m" } ?? "?")")
      } else {
        add("start", "Başlangıç noktası yok: durak noktası uzak ya da doğruluğu kötü")
      }
    } else {
      trip.wakeAt = cycleWake.map { rel($0) }
      trip.firstAutomotiveAt = cycleAutomotive.map { rel($0) }
      trip.maybeDrivingAt = cycleMaybeDriving.map { rel($0) }
      if let automotive = trip.firstAutomotiveAt {
        trip.confirmDelaySeconds = ReportFormat.round1(now - automotive)
        trip.maybeDrivingDelaySeconds = trip.maybeDrivingAt.map { ReportFormat.round1($0 - automotive) }
      }
      let delay = trip.confirmDelaySeconds.map { "; ilk automotive'den \(ReportFormat.seconds($0)) sonra" } ?? ""
      add("trip", "Yolculuk #\(index) başladı: sürüş doğrulandı, yolculuk başlangıcı \(ReportFormat.clock(trip.startAt))\(delay)")

      let departure: ParkPoint? = { if case let .maybeDriving(_, _, d) = previous { return d } else { return nil } }()
      if let departure {
        let distance = fix.map { ReportFormat.metres(departure.location.distance(to: $0)) }
        trip.startPointDistanceMeters = distance
        let park = departure.confidence == .high ? "yüksek güvenli" : "düşük güvenli"
        let metres = distance.map { "\($0) m" } ?? "?"
        if startPoint != nil {
          trip.startPoint = .seeded
          add("start", "Başlangıç noktası eklendi: \(park) park → doğrulayan konum \(metres)")
        } else if next.reportTrip?.pendingDeparture != nil {
          trip.startPoint = .pending
          let accuracy = fix.map { $0.accuracy < 0 ? "geçersiz" : "±\(ReportFormat.metres($0.accuracy)) m" } ?? "?"
          add("start", "Başlangıç noktası bekliyor: doğrulayan konumun doğruluğu \(accuracy) (sınır \(ReportFormat.metres(config.startPointMaxFixAccuracy)) m)")
        } else {
          trip.startPoint = .tooFar
          let limit = departure.confidence == .high ? config.startPointMaxDistance : config.startPointMaxDistanceLowPark
          add("start", "Başlangıç noktası yok: \(park) park doğrulayan konuma \(metres) (sınır \(ReportFormat.metres(limit)) m)")
        }
      } else {
        add("start", "Başlangıç noktası yok: replay'de önceki park bilinmiyor")
      }
    }
    trips.append(trip)
    open = trips.count - 1
    resetCycle()
  }

  /// "Çok kısa yolculuk": driving speed was never seen, the trip comes from the motion history.
  mutating func beginShortTrip(startedAt: Date) {
    let index = trips.count + 1
    trips.append(TraceReport.TripSummary(index: index, origin: "shortTrip", drivingAt: now, startAt: rel(startedAt), startPoint: .noDeparture))
    open = trips.count - 1
    add("trip", "Yolculuk #\(index): çok kısa yolculuk, hareket geçmişinden (başlangıcı \(ReportFormat.clock(rel(startedAt))))")
    resetCycle()
  }

  mutating func openRestored(_ trip: Trip) {
    let index = trips.count + 1
    trips.append(TraceReport.TripSummary(index: index, origin: "restore", startAt: rel(trip.startedAt), startPoint: .restored))
    open = trips.count - 1
    add("trip", "Yolculuk #\(index) geri yüklendi (başlangıcı \(ReportFormat.clock(rel(trip.startedAt))))")
    resetCycle()
  }

  mutating func endTrip(status: TripStatus, endedAt: Date, sourceTrip: Trip?, splitting: Bool) -> Int {
    if open == nil {
      // Closed by a restore (stale state) without having been seen open.
      let start = sourceTrip.map { rel($0.startedAt) } ?? now
      trips.append(TraceReport.TripSummary(index: trips.count + 1, origin: "restore", startAt: start, startPoint: .restored))
      open = trips.count - 1
    }
    let i = open!
    trips[i].status = status.rawValue
    trips[i].endedAt = rel(endedAt)
    trips[i].endDetectedAt = now
    if trips[i].startPoint == .pending { trips[i].startPoint = .notDecided }
    let label = status == .confirmed ? "onaylı" : "belirsiz"
    let lag = ReportFormat.round1(now - rel(endedAt))
    add("trip", "Yolculuk #\(trips[i].index) bitti: \(label), bitişi \(ReportFormat.clock(rel(endedAt))) (\(ReportFormat.seconds(lag)) sonra algılandı)")
    open = nil
    if !splitting { resetCycle() }
    return i
  }

  mutating func savePark(_ point: ParkPoint, into index: Int?, walkingStart: Date?, record: TraceRecord) {
    let walkFix = walkingStart.flatMap { ws in fixes.last(where: { $0.timestamp <= ws }) }
    var park = TraceReport.Park(confidence: point.confidence.rawValue, detectedAt: now, pointAt: rel(point.location.timestamp))
    park.walkingStartAt = walkingStart.map { rel($0) }
    park.confirmDelaySeconds = park.walkingStartAt.map { ReportFormat.round1(now - $0) }
    park.distanceFromWalkStartFixMeters = walkFix.map { ReportFormat.metres(point.location.distance(to: $0)) }
    park.distanceFromLastFixMeters = fixes.last.map { ReportFormat.metres(point.location.distance(to: $0)) }
    if let index { trips[index].park = park }

    var parts = ["Park yazıldı: \(point.confidence == .high ? "yüksek" : "düşük") güven", "park noktası \(ReportFormat.clock(park.pointAt))"]
    if let ws = park.walkingStartAt, let delay = park.confirmDelaySeconds {
      parts.append("yürüme başlangıcı \(ReportFormat.clock(ws)), onay \(ReportFormat.seconds(delay)) sonra")
    } else {
      parts.append("yürüme yok (zaman aşımı)")
    }
    if let d = park.distanceFromWalkStartFixMeters { parts.append("yürüme başındaki konuma \(d) m") }
    if let d = park.distanceFromLastFixMeters { parts.append("son konuma \(d) m") }
    add("park", parts.joined(separator: "; "))
  }

  /// A pending departure that disappeared without a decision effect, on the same trip.
  mutating func noteDroppedPending(
    previous: DetectionState, next: DetectionState, effects: [Effect], record: TraceRecord, fix: LocationSample?
  ) {
    guard record.event != nil, // restores strip the pending park on purpose (privacy)
          let pending = previous.reportTrip?.pendingDeparture, let i = open, let nextTrip = next.reportTrip,
          nextTrip.pendingDeparture == nil,
          !effects.contains(where: { $0.isBeginTrip || $0.isEndTrip }),
          !effects.contains(where: { if case .setTripStartPoint = $0 { return true } else { return false } })
    else { return }
    if record.time > pending.until {
      trips[i].startPoint = .expired
      add("start", "Başlangıç noktası düştü: \(ReportFormat.seconds(config.startPointPendingWindow)) içinde yeterince doğru konum gelmedi")
    } else {
      let distance = fix.map { ReportFormat.metres(pending.park.location.distance(to: $0)) }
      trips[i].startPoint = .tooFar
      trips[i].startPointDistanceMeters = distance
      let limit = pending.park.confidence == .high ? config.startPointMaxDistance : config.startPointMaxDistanceLowPark
      add("start", "Başlangıç noktası yok (ertelenmiş karar): park konuma \(distance.map { "\($0) m" } ?? "?") (sınır \(ReportFormat.metres(limit)) m)")
    }
  }

  /// Walking start the park belongs to (see `DetectionReducer`): MAYBE_PARKED's
  /// `walkingSince` (a split takes the pending stop's), a pending stop in DRIVING, or a late
  /// walking report in DRIVING. nil for timeout parks.
  static func walkingStart(_ state: DetectionState, record: TraceRecord, splitting: Bool) -> Date? {
    switch state {
    case let .maybeParked(trip, _, walkingSince):
      if splitting, let stop = trip.pendingStop { return stop.walkingSince }
      return walkingSince
    case let .driving(trip):
      if splitting, let stop = trip.pendingStop { return stop.walkingSince }
      if case let .motion(activity, startedAt)? = record.event, activity == .walking || activity == .running {
        return startedAt ?? record.time
      }
      return nil
    case .maybeDriving:
      if case let .shortTrip(evidence)? = record.event { return evidence.endedAt }
      return nil
    case .idle, .parked:
      return nil
    }
  }

  func finish(recordCount: Int, records: [TraceRecord]) -> TraceReport {
    var types: [String: Int] = [:]
    for record in records { types[record.typeName, default: 0] += 1 }
    let offsets = records.map { rel($0.time) }
    let span = ReportFormat.round1((offsets.max() ?? 0) - (offsets.min() ?? 0))
    let last = offsets.last ?? 0
    var trips = self.trips
    // Still pending at the end of the trace.
    for i in trips.indices where trips[i].startPoint == .pending && trips[i].status != nil {
      trips[i].startPoint = .notDecided
    }
    let header = TraceReport.Header(recordCount: recordCount, spanSeconds: span, lastOffset: last,
                                    recordTypes: types, finalState: state.name)
    return TraceReport(header: header, timeline: timeline, trips: trips)
  }
}

private extension DetectionState {
  var reportTrip: Trip? {
    switch self {
    case let .driving(trip): return trip
    case let .maybeParked(trip, _, _): return trip
    case .idle, .maybeDriving, .parked: return nil
    }
  }

  var isTripOrMaybeDriving: Bool {
    switch self {
    case .maybeDriving, .driving, .maybeParked: return true
    case .idle, .parked: return false
    }
  }
}

// MARK: - Output

extension TraceReport {
  /// Plain-text report (stdout of `carcrumb-replay`). Turkish labels; times mm:ss relative to
  /// the first record.
  public func text() -> String {
    var lines: [String] = []
    lines.append("CarCrumb kayıt tekrarı")
    lines.append("Kayıt: \(header.recordCount) satır, süre \(ReportFormat.clock(header.spanSeconds)) (ilk kayıt 00:00, son kayıt \(ReportFormat.clock(header.lastOffset)))")
    let types = header.recordTypes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    lines.append("Türler: \(types.isEmpty ? "-" : types)")
    lines.append("Son durum: \(header.finalState)")
    lines.append("Zamanlar ilk kayda göre (dd:ss). Koordinat yazılmaz; yalnızca metre.")
    lines.append("")
    lines.append("Zaman çizelgesi")
    for entry in timeline {
      lines.append("  \(ReportFormat.clock(entry.offset).leftPadded(to: 8))  \(entry.text)")
    }
    lines.append("")
    lines.append("Özet: \(trips.count) yolculuk")
    for trip in trips {
      lines.append(contentsOf: Self.summaryLines(trip))
    }
    return lines.joined(separator: "\n") + "\n"
  }

  static func summaryLines(_ trip: TripSummary) -> [String] {
    var lines: [String] = []
    let origin: String = {
      switch trip.origin {
      case "shortStopSplit": return "kısa durak sonrası"
      case "restore": return "geri yüklendi"
      case "shortTrip": return "çok kısa, hareket geçmişinden"
      default: return "uyanma ile"
      }
    }()
    lines.append("Yolculuk #\(trip.index) (\(origin))")

    if trip.origin == "wake" {
      var timing: [String] = []
      timing.append("uyanma \(trip.wakeAt.map(ReportFormat.clock) ?? "-")")
      timing.append("ilk automotive \(trip.firstAutomotiveAt.map(ReportFormat.clock) ?? "kayıtta yok")")
      timing.append("MAYBE_DRIVING \(trip.maybeDrivingAt.map(ReportFormat.clock) ?? "-")")
      timing.append("DRIVING \(trip.drivingAt.map(ReportFormat.clock) ?? "-")")
      lines.append("  Başlama: " + timing.joined(separator: ", "))
      if let confirm = trip.confirmDelaySeconds {
        let maybe = trip.maybeDrivingDelaySeconds.map { "; MAYBE_DRIVING gecikmesi \(ReportFormat.seconds($0))" } ?? ""
        lines.append("  Başlama gecikmesi (ilk automotive → DRIVING): \(ReportFormat.seconds(confirm))\(maybe)")
      } else {
        lines.append("  Başlama gecikmesi: hesaplanamadı (kayıtta automotive yok)")
      }
    }

    let end = trip.endedAt.map(ReportFormat.clock) ?? "açık"
    let status: String = {
      switch trip.status {
      case "confirmed"?: return "onaylı"
      case "uncertain"?: return "belirsiz"
      default: return "kayıt sonunda açık"
      }
    }()
    var span = "  Yolculuk: \(ReportFormat.clock(trip.startAt)) → \(end), \(status)"
    if let ended = trip.endedAt, let detected = trip.endDetectedAt {
      span += " (bitiş \(ReportFormat.seconds(ReportFormat.round1(detected - ended))) sonra algılandı)"
    }
    lines.append(span)

    if let park = trip.park {
      var parts = ["\(park.confidence == "high" ? "yüksek" : "düşük") güven"]
      if let delay = park.confirmDelaySeconds { parts.append("yürümeden \(ReportFormat.seconds(delay)) sonra onaylandı") }
      parts.append("yürüme başındaki konuma \(park.distanceFromWalkStartFixMeters.map { "\($0) m" } ?? "-")")
      parts.append("son konuma \(park.distanceFromLastFixMeters.map { "\($0) m" } ?? "-")")
      lines.append("  Park: " + parts.joined(separator: ", "))
    } else {
      lines.append("  Park: yazılmadı")
    }

    let distance = trip.startPointDistanceMeters.map { " (park → konum \($0) m)" } ?? ""
    let start: String = {
      switch trip.startPoint {
      case .seeded: return "eklendi" + distance
      case .seededDeferred: return "eklendi, ertelenmiş karar" + distance
      case .pending: return "bekliyor"
      case .tooFar: return "yok, park uzak" + distance
      case .expired: return "yok, süre doldu"
      case .notDecided: return "yok, karar verilmeden bitti"
      case .noDeparture: return "yok, önceki park bilinmiyor"
      case .shortStopSplit: return "yok, kısa durak parçası"
      case .restored: return "değerlendirilmedi (geri yüklenen yolculuk)"
      }
    }()
    lines.append("  Başlangıç noktası: \(start)")
    return lines
  }

  /// Machine-readable form (`carcrumb-replay --json`): header, timeline and trips.
  public func jsonData() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    var data = try encoder.encode(self)
    data.append(0x0A)
    return data
  }
}

// MARK: - Formatting (no String(format:), so it behaves the same on Linux)

private enum ReportFormat {
  static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 + 0.0 }

  static func metres(_ x: Double) -> Int {
    guard x.isFinite else { return -1 }
    return Int(x.rounded())
  }

  static func dec1(_ x: Double) -> String {
    guard x.isFinite else { return "?" }
    let tenths = Int((x * 10).rounded())
    let sign = tenths < 0 ? "-" : ""
    let a = abs(tenths)
    return "\(sign)\(a / 10).\(a % 10)"
  }

  /// "mm:ss", or "h:mm:ss" from one hour on; negative with a leading "-".
  static func clock(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "?" }
    let total = Int(abs(seconds).rounded())
    let sign = seconds < 0 && total > 0 ? "-" : ""
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    if h > 0 { return "\(sign)\(h):\(pad2(m)):\(pad2(s))" }
    return "\(sign)\(pad2(m)):\(pad2(s))"
  }

  static func seconds(_ x: Double) -> String {
    guard x.isFinite else { return "?" }
    let whole = Int(x.rounded())
    if abs(whole) < 120 { return "\(whole) sn" }
    return "\(whole) sn (\(clock(Double(whole))))"
  }

  static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
}

private extension String {
  func leftPadded(to width: Int) -> String {
    count >= width ? self : String(repeating: " ", count: width - count) + self
  }
}
