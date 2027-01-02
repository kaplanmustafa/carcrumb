import Foundation

// Sensor trace format (JSON Lines), shared by the on-device recorder
// (Engine/TraceRecorder.swift; off by default, switched on for 7 days from the diagnostics
// screen in any build, docs/DECISIONS.md "Saha sensör kaydı") and the pure `TraceReplayer`.
//
// One record per line, UTF-8, dates as seconds since 1970 (Double):
//
//   {"event":{"type":"wake","source":"visit"},"t":1800000000}
//   {"event":{"activity":"walking","startedAt":1800000590,"type":"motion"},"t":1800000605}
//   {"event":{"sample":{"accuracy":5,"latitude":41,"longitude":29,"speed":0,"timestamp":1800000600},"type":"location"},"t":1800000600}
//   {"event":{"connected":true,"type":"carLink"},"t":1800000001}
//   {"event":{"type":"tick"},"t":1800000140}
//   {"event":{"relativeMeters":-3.1,"type":"altitude"},"t":1800000650}
//   {"event":{"degraded":true,"type":"locationSignal"},"t":1800000640}
//   {"event":{"count":14,"type":"steps"},"t":1800000660}
//   {"event":{"count":42,"since":1800000590,"type":"stopSteps"},"t":1800001491}
//   {"event":{"available":true,"type":"pedometerAvailability"},"t":1800000604}
//   {"restore":{"savedAt":1800000300,"state":{…},"version":1},"t":1800000590}
//   {"restoreResting":{"savedAt":1800000300,"state":"PARKED"},"t":1800000590}
//   {"route":{"carLink":false,"knownCarConnected":false,"ports":[{"knownCar":false,"name":"…","output":true,"type":"BluetoothA2DPOutput","uid":"…"}],"reason":"change"},"t":1800000002}
//   {"event":{"evidence":{"endedAt":1800000095,"hadCarLink":false,"park":{…sample…},"session":1800000030,"startedAt":1800000005},"type":"shortTrip"},"t":1800000130}
//   {"liveStationary":true,"t":1800000640}
//
// `t` is the `now` the engine passed to the reducer (or to `StateRestorePolicy`), so replay
// is exact.
//
// Optional keys (older traces without them still decode):
// - motion `startedAt`: `CMMotionActivity.startDate`, the real start of the activity.
// - `restore` records: the persisted state the engine restored at launch (process relaunch),
//   written in full ONLY for an open trip (MAYBE_DRIVING / DRIVING / MAYBE_PARKED). Replay
//   runs it through `StateRestorePolicy` exactly like the engine does.
// - `restoreResting`: IDLE / PARKED restores carry the state name and save time only, never
//   the park point's coordinates (security review: a resting restore happens on every launch
//   and would copy the last park point into every day's trace). Replay keeps its current
//   resting state (IDLE and PARKED reduce identically); see `TraceReplayer.replay`.
// - `route` (20 Dec 2026, docs/DECISIONS.md "Araç Bluetooth'u"): the audio route at every route
//   change and at every GPS start: each port's type and direction; for Bluetooth ports
//   (A2DP / HFP / LE) also the raw port `uid`, the device `name` and whether it is an accepted
//   car device; plus the car link level computed from it. Not a reducer input (the level
//   reaches the reducer as a `carLink` event); replay ignores it. It shows on a field trace
//   what the phone saw in the car (e.g. CarAudio vs. a Bluetooth adapter).
//   `scripts/anonymize-trace.js` deletes `name` and replaces `uid` with a per-file hash.
// - `liveStationary` (28 Dec 2026, docs/DECISIONS.md "Bekleme çemberi"): liveUpdates started
//   (true) or stopped reporting `stationary`. Not a reducer input, replay ignores it; it shows why
//   a rest geofence was or was not placed when the GPS session ended. Copied unchanged.
// - `altitude` events (21 Dec 2026, docs/DECISIONS.md "GPS'siz park"): CMAltimeter relative
//   altitude in metres (sent only in MAYBE_PARKED). A reducer input. Its zero is the start of the
//   GPS session (before 31 Dec 2026: of MAYBE_PARKED), so only differences within a stop count.
//   The anonymiser makes every stop start from 0 (else: the height between two places). Older
//   readers do not know this type; this reader still reads every older trace.
// - `locationSignal` events (21 Dec 2026, "GPS'siz park"): liveUpdates reported "location
//   unavailable" / "accuracy limited" (`degraded: true`) or that it cleared (false). A reducer
//   input; no location data, the anonymiser copies it unchanged.
// - `steps` events (21 Dec 2026, "GPS'siz park"): CMPedometer step count since the pedometer
//   started (on only in MAYBE_PARKED). A reducer input; no location data, copied unchanged.
// - `stopSteps` events (2 Jan 2027, "Yürüme bildirimi gelmezse"): steps since the car last moved,
//   read once from the history; no `count` when it could not be read. A reducer input; no
//   location data, the anonymiser shifts `since` like every date.
// - `pedometerAvailability` events (21 Dec 2026, "Adım şartı"): CMPedometer available and
//   authorized. A reducer input; copied unchanged.
// - `shortTrip` events (28 Dec 2026, "Çok kısa yolculuk"): the accepted drive from the motion
//   history. A reducer input. `park` is a location sample; the anonymiser moves it and the
//   dates like all others. While the MAYBE_DRIVING timeout waits for the history (≤ ~10 s),
//   the events withheld from the reducer are not recorded.
// - `restore` records may carry the trip's `stopEvidence` / `pendingStop` / `gpsDegraded` /
//   `candidateExcludedSince` (optional keys). They never carry the previous park: a
//   MAYBE_DRIVING restore is written with `departure` removed and a trip without
//   `pendingDeparture` ("Başlangıç noktası", 22 Dec 2026), so replay of such a restore has no
//   start point and an unconfirmed wake replays back to IDLE (IDLE and PARKED reduce alike).
//
// Blank lines are ignored. Traces contain raw coordinates: they stay on the device
// (Application Support/traces, excluded from backup) and are never logged or uploaded.

/// One recorded input: a reducer event or a state restore at launch.
public struct TraceRecord: Equatable, Codable, Sendable {
  public enum Payload: Equatable, Sendable {
    case event(DetectionEvent)
    /// Open trip restored: full persisted state (needed to replay the trip).
    case restore(PersistedDetectionState)
    /// IDLE / PARKED restored: name + save time only, no coordinates.
    case restoreResting(stateName: String, savedAt: Date)
    /// Audio route snapshot (trace analysis only; not a reducer input).
    case route(AudioRouteTrace)
    /// liveUpdates `stationary` changed (trace analysis only; not a reducer input).
    case liveStationary(Bool)
  }

  public var time: Date
  public var payload: Payload

  public init(time: Date, event: DetectionEvent) {
    self.time = time
    self.payload = .event(event)
  }

  /// Picks the privacy-preserving form: full state only for an open trip, and even then
  /// without the previous park's coordinates (MAYBE_DRIVING `departure`, the trip's
  /// `pendingDeparture`), like a PARKED / IDLE restore.
  public init(time: Date, restore persisted: PersistedDetectionState) {
    self.time = time
    var stripped = persisted
    switch persisted.state {
    case .idle, .parked:
      self.payload = .restoreResting(stateName: persisted.state.name, savedAt: persisted.savedAt)
      return
    case let .maybeDriving(since, carLink, _):
      stripped.state = .maybeDriving(since: since, carLink: carLink, departure: nil)
    case var .driving(trip):
      trip.pendingDeparture = nil
      stripped.state = .driving(trip)
    case .maybeParked(var trip, let candidate, let walkingSince):
      trip.pendingDeparture = nil
      stripped.state = .maybeParked(trip: trip, candidate: candidate, walkingSince: walkingSince)
    }
    self.payload = .restore(stripped)
  }

  public init(time: Date, route: AudioRouteTrace) {
    self.time = time
    self.payload = .route(route)
  }

  public init(time: Date, liveStationary: Bool) {
    self.time = time
    self.payload = .liveStationary(liveStationary)
  }

  /// The reducer event; nil for the other records.
  public var event: DetectionEvent? {
    if case let .event(e) = payload { return e }
    return nil
  }

  /// Safe to log (no payload).
  public var typeName: String {
    switch payload {
    case let .event(e): return e.typeName
    case .restore, .restoreResting: return "restore"
    case .route: return "route"
    case .liveStationary: return "liveStationary"
    }
  }

  private enum CodingKeys: String, CodingKey {
    case time = "t"
    case event
    case restore
    case restoreResting
    case route
    case liveStationary
  }

  private struct RestingRestore: Codable {
    var state: String
    var savedAt: Date
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    time = try c.decode(Date.self, forKey: .time)
    if let event = try c.decodeIfPresent(DetectionEvent.self, forKey: .event) {
      payload = .event(event)
    } else if let persisted = try c.decodeIfPresent(PersistedDetectionState.self, forKey: .restore) {
      payload = .restore(persisted)
    } else if let resting = try c.decodeIfPresent(RestingRestore.self, forKey: .restoreResting) {
      payload = .restoreResting(stateName: resting.state, savedAt: resting.savedAt)
    } else if let route = try c.decodeIfPresent(AudioRouteTrace.self, forKey: .route) {
      payload = .route(route)
    } else if let stationary = try c.decodeIfPresent(Bool.self, forKey: .liveStationary) {
      payload = .liveStationary(stationary)
    } else {
      throw DecodingError.dataCorruptedError(forKey: .event, in: c, debugDescription: "record has neither event nor restore")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(time, forKey: .time)
    switch payload {
    case let .event(e): try c.encode(e, forKey: .event)
    case let .restore(p): try c.encode(p, forKey: .restore)
    case let .restoreResting(name, savedAt):
      try c.encode(RestingRestore(state: name, savedAt: savedAt), forKey: .restoreResting)
    case let .route(route): try c.encode(route, forKey: .route)
    case let .liveStationary(stationary): try c.encode(stationary, forKey: .liveStationary)
    }
  }
}

/// Audio route as written to the sensor trace (`route` records). Built from the sensor's
/// `AudioPort`s; only Bluetooth ports carry `uid` / `name` (personal identifiers: sensor trace
/// only, never logged; the anonymization script removes them).
public struct AudioRouteTrace: Equatable, Codable, Sendable {
  public enum Reason: String, Codable, Sendable {
    /// `AVAudioSession.routeChangeNotification`.
    case change
    /// Route re-read right after a GPS start (IDLE / PARKED → MAYBE_DRIVING, restore).
    case gpsStart
  }

  public struct Port: Equatable, Codable, Sendable {
    public var type: String
    public var output: Bool
    /// Bluetooth ports only: raw port uid.
    public var uid: String?
    /// Bluetooth ports only: device name.
    public var name: String?
    /// Bluetooth ports only: the device is an accepted car device.
    public var knownCar: Bool?

    public init(type: String, output: Bool, uid: String? = nil, name: String? = nil, knownCar: Bool? = nil) {
      self.type = type
      self.output = output
      self.uid = uid
      self.name = name
      self.knownCar = knownCar
    }
  }

  public var reason: Reason
  public var ports: [Port]
  /// Car link level by `CarLinkRule.isConnected` at that moment.
  public var carLink: Bool
  public var knownCarConnected: Bool

  public init(reason: Reason, ports: [Port], carLink: Bool, knownCarConnected: Bool) {
    self.reason = reason
    self.ports = ports
    self.carLink = carLink
    self.knownCarConnected = knownCarConnected
  }

  public init(reason: Reason, ports: [AudioPort], acceptedDeviceIDs: Set<String>) {
    self.reason = reason
    self.ports = ports.map { port in
      guard port.isBluetooth else { return Port(type: port.type, output: port.isOutput) }
      return Port(
        type: port.type, output: port.isOutput, uid: port.uid, name: port.name,
        knownCar: acceptedDeviceIDs.contains(CarLinkRule.deviceID(fromPortUID: port.uid)))
    }
    carLink = CarLinkRule.isConnected(ports, acceptedDeviceIDs: acceptedDeviceIDs)
    knownCarConnected = CarLinkRule.knownCarConnected(ports, acceptedDeviceIDs: acceptedDeviceIDs)
  }
}

public enum TraceFormatError: Error, Equatable {
  /// 1-based line number and a short reason (no payload, it may contain coordinates).
  case invalidLine(Int, String)
}

public enum TraceFormat {
  public static func makeEncoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .secondsSince1970
    e.outputFormatting = [.sortedKeys] // single line, stable key order
    return e
  }

  public static func makeDecoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .secondsSince1970
    return d
  }

  /// One JSON line including the trailing newline.
  public static func encodeLine(_ record: TraceRecord, encoder: JSONEncoder = makeEncoder()) throws -> Data {
    var data = try encoder.encode(record)
    data.append(0x0A)
    return data
  }

  public static func decodeLines(_ data: Data) throws -> [TraceRecord] {
    let decoder = makeDecoder()
    var records: [TraceRecord] = []
    var lineNumber = 0
    for line in data.split(separator: 0x0A, omittingEmptySubsequences: false) {
      lineNumber += 1
      var bytes = Data(line)
      if bytes.last == 0x0D { bytes.removeLast() } // tolerate CRLF (fixtures edited on Windows)
      if bytes.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { continue }
      do {
        records.append(try decoder.decode(TraceRecord.self, from: bytes))
      } catch {
        throw TraceFormatError.invalidLine(lineNumber, "not a valid trace record")
      }
    }
    return records
  }
}

// MARK: - DetectionEvent wire format

extension DetectionEvent: Codable {
  private enum CodingKeys: String, CodingKey {
    case type, source, activity, startedAt, sample, connected, relativeMeters, degraded, count, since, available, evidence
  }

  /// Stable event type name; also safe to log (no payload).
  public var typeName: String {
    switch self {
    case .wake: return "wake"
    case .motion: return "motion"
    case .location: return "location"
    case .carLink: return "carLink"
    case .altitude: return "altitude"
    case .locationSignal: return "locationSignal"
    case .steps: return "steps"
    case .stopSteps: return "stopSteps"
    case .pedometerAvailability: return "pedometerAvailability"
    case .shortTrip: return "shortTrip"
    case .tick: return "tick"
    }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let type = try c.decode(String.self, forKey: .type)
    switch type {
    case "wake": self = .wake(try c.decode(WakeSource.self, forKey: .source))
    case "motion":
      self = .motion(try c.decode(MotionActivity.self, forKey: .activity),
                     startedAt: try c.decodeIfPresent(Date.self, forKey: .startedAt))
    case "location": self = .location(try c.decode(LocationSample.self, forKey: .sample))
    case "carLink": self = .carLink(connected: try c.decode(Bool.self, forKey: .connected))
    case "altitude": self = .altitude(relativeMeters: try c.decode(Double.self, forKey: .relativeMeters))
    case "locationSignal": self = .locationSignal(degraded: try c.decode(Bool.self, forKey: .degraded))
    case "steps": self = .steps(count: try c.decode(Int.self, forKey: .count))
    case "stopSteps":
      self = .stopSteps(since: try c.decode(Date.self, forKey: .since), count: try c.decodeIfPresent(Int.self, forKey: .count))
    case "pedometerAvailability": self = .pedometerAvailability(available: try c.decode(Bool.self, forKey: .available))
    case "shortTrip": self = .shortTrip(try c.decode(ShortTripEvidence.self, forKey: .evidence))
    case "tick": self = .tick
    default:
      throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown event type \(type)")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(typeName, forKey: .type)
    switch self {
    case let .wake(source): try c.encode(source, forKey: .source)
    case let .motion(activity, startedAt):
      try c.encode(activity, forKey: .activity)
      try c.encodeIfPresent(startedAt, forKey: .startedAt)
    case let .location(sample): try c.encode(sample, forKey: .sample)
    case let .carLink(connected): try c.encode(connected, forKey: .connected)
    case let .altitude(relativeMeters): try c.encode(relativeMeters, forKey: .relativeMeters)
    case let .locationSignal(degraded): try c.encode(degraded, forKey: .degraded)
    case let .steps(count): try c.encode(count, forKey: .count)
    case let .stopSteps(since, count):
      try c.encode(since, forKey: .since)
      try c.encodeIfPresent(count, forKey: .count)
    case let .pedometerAvailability(available): try c.encode(available, forKey: .available)
    case let .shortTrip(evidence): try c.encode(evidence, forKey: .evidence)
    case .tick: break
    }
  }
}

// MARK: - Replay

/// Pure replay of a recorded trace through the reducer (and `StateRestorePolicy` for restore
/// records). No I/O besides the `Data` you pass in.
public struct TraceReplayer: Sendable {
  public struct Transition: Equatable, Sendable {
    public var at: Date
    public var from: String
    public var to: String
    public var eventType: String
  }

  public struct Result: Equatable, Sendable {
    public var finalState: DetectionState
    public var effects: [Effect]
    /// State-name changes in order; handy for asserting a scenario's path.
    public var transitions: [Transition]
  }

  public var reducer: DetectionReducer

  public init(reducer: DetectionReducer = DetectionReducer()) {
    self.reducer = reducer
  }

  /// One record applied to `state`, exactly as `replay` does (also used by `TraceReport`).
  public func step(_ state: DetectionState, _ record: TraceRecord) -> (DetectionState, [Effect]) {
    switch record.payload {
    case let .event(event):
      return reducer.reduce(state, event, now: record.time)
    case let .restore(persisted):
      return StateRestorePolicy.restore(persisted, now: record.time, reducer: reducer)
    case .restoreResting:
      // The engine restored IDLE / PARKED without effects. The park point is not in the
      // trace on purpose; keep the replay's own resting state if it has one (IDLE and
      // PARKED reduce identically), else continue from IDLE.
      switch state {
      case .idle, .parked:
        return (state, [])
      case .maybeDriving, .driving, .maybeParked:
        return (.idle, [])
      }
    case .route, .liveStationary:
      // Analysis only: the car link level reached the reducer as a recorded `carLink` event.
      return (state, [])
    }
  }

  public func replay(_ records: [TraceRecord], from start: DetectionState = .idle) -> Result {
    var state = start
    var effects: [Effect] = []
    var transitions: [Transition] = []
    for record in records {
      let result = step(state, record)
      if result.0.name != state.name {
        transitions.append(Transition(at: record.time, from: state.name, to: result.0.name, eventType: record.typeName))
      }
      state = result.0
      effects += result.1
    }
    return Result(finalState: state, effects: effects, transitions: transitions)
  }

  public func replay(jsonLines data: Data, from start: DetectionState = .idle) throws -> Result {
    replay(try TraceFormat.decodeLines(data), from: start)
  }
}
