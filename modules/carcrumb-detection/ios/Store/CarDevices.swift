import Foundation
#if CARCRUMB_SPM
import CarCrumbDetection
#endif

// Learned car devices (docs/DECISIONS.md "Araç Bluetooth'u", 20 Dec 2026): a Bluetooth audio
// device connected during at least 2 different trips is suggested once ("Bu senin araban mı?
// (<cihaz adı>)"). "Evet" makes it count as a car link exactly like CarPlay (`CarLinkRule`),
// "Hayır" means it is never asked again. Pure rules shared by `GRDBDetectionStore` and
// `InMemoryDetectionStore` so both behave identically. Foundation only.
//
// Privacy: device ids and names are personal identifiers. They are kept in SQLite and shown in
// the app; never logged (os_log), never sent over the network.

public enum CarDeviceState: String, Codable, Sendable, CaseIterable {
  case accepted
  case rejected
}

/// The user's answer for one device.
public struct CarDevice: Equatable, Codable, Sendable {
  /// Normalized device id (`CarLinkRule.deviceID(fromPortUID:)`).
  public var uid: String
  public var name: String
  public var state: CarDeviceState
  public var decidedAt: Date

  public init(uid: String, name: String, state: CarDeviceState, decidedAt: Date) {
    self.uid = uid
    self.name = name
    self.state = state
    self.decidedAt = decidedAt
  }
}

/// "Bu senin araban mı?" candidate.
public struct CarDeviceSuggestion: Equatable, Sendable {
  public var uid: String
  /// Name seen in the most recent trip with this device.
  public var name: String
  /// Distinct closed trips the device was connected in.
  public var trips: Int

  public init(uid: String, name: String, trips: Int) {
    self.uid = uid
    self.name = name
    self.trips = trips
  }
}

/// One row of `trip_bt_ports`: the device was connected during that trip (with the trip's
/// times, so trips split by a short stop count as one drive).
public struct TripDeviceSighting: Equatable, Sendable {
  public var tripID: Int64
  public var uid: String
  public var name: String
  public var tripStartedAt: Date?
  public var tripEndedAt: Date?

  public init(tripID: Int64, uid: String, name: String, tripStartedAt: Date? = nil, tripEndedAt: Date? = nil) {
    self.tripID = tripID
    self.uid = uid
    self.name = name
    self.tripStartedAt = tripStartedAt
    self.tripEndedAt = tripEndedAt
  }
}

/// Why a car device call was refused. Nothing was written.
public enum CarDeviceError: String, Error, Equatable, Sendable {
  /// Empty or longer than `CarDevices.maxUIDLength` (Unicode scalars).
  case invalidDevice
  /// `answerCarDevice` for a device that was never seen in a trip nor in the current route
  /// (no name to show in Settings).
  case unknownDevice
}

public enum CarDevices {
  /// Distinct drives a device must have been connected in before it is suggested.
  public static let minTripsForSuggestion = 2
  /// Trips less than this apart (end → next start) count as one drive for the suggestion: a
  /// short stop ("Kısa durak") splits one outing into two trips, which must not satisfy the
  /// 2-drive rule on its own.
  public static let sameDriveGap: TimeInterval = 10 * 60
  /// Bound for ids and names (schema CHECK constraints, bridge validation).
  public static let maxUIDLength = 256
  public static let maxNameLength = 256

  // Lengths are counted in Unicode scalars, the unit of SQLite's `length()` on TEXT (the schema
  // CHECKs), not in Swift `Character`s (grapheme clusters): a name with combining marks or
  // emoji sequences has more scalars than characters and would otherwise fail the CHECK.

  /// A valid device id: non-empty (after trimming) and at most `maxUIDLength` Unicode scalars.
  public static func isValidUID(_ uid: String) -> Bool {
    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed == uid && uid.unicodeScalars.count <= maxUIDLength
  }

  /// Name as stored: cut to `maxNameLength` Unicode scalars (schema CHECK `length(name)`).
  public static func storedName(_ name: String) -> String {
    guard name.unicodeScalars.count > maxNameLength else { return name }
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: name.unicodeScalars.prefix(maxNameLength))
    return String(scalars)
  }

  /// Settings list order (`listCarDevices`): accepted first, then rejected; within each, the
  /// most recent decision first; ties by id. Both stores sort with this.
  public static func listOrder(_ devices: [CarDevice]) -> [CarDevice] {
    devices.sorted { a, b in
      if a.state != b.state { return a.state == .accepted }
      if a.decidedAt != b.decidedAt { return a.decidedAt > b.decidedAt }
      return a.uid < b.uid
    }
  }

  /// The devices worth recording for a trip: valid ids only, one per id (first name wins).
  public static func recordable(_ devices: [BluetoothAudioDevice]) -> [BluetoothAudioDevice] {
    var seen = Set<String>()
    return devices.compactMap { device in
      guard isValidUID(device.uid), seen.insert(device.uid).inserted else { return nil }
      return BluetoothAudioDevice(uid: device.uid, name: storedName(device.name))
    }
  }

  /// The suggestion rule: among devices seen in at least `minTripsForSuggestion` distinct
  /// drives (CLOSED trips, those less than `sameDriveGap` apart merged; `trips` reports drives) and not decided yet (neither accepted nor rejected), the one seen in the most
  /// trips; ties: the one seen in the most recent trip (highest trip id = latest write, the
  /// same order as the trip list; never the device clock). Name: from its most recent trip.
  /// - Parameters:
  ///   - sightings: `trip_bt_ports` rows of closed trips only.
  ///   - decided: ids with an answer (accepted or rejected).
  public static func suggestion(sightings: [TripDeviceSighting], decided: Set<String>) -> CarDeviceSuggestion? {
    struct Stats { var trips: [Int64: (start: Date?, end: Date?)] = [:]; var lastTrip: Int64 = .min; var name = "" }
    var stats: [String: Stats] = [:]
    for s in sightings where !decided.contains(s.uid) {
      var entry = stats[s.uid] ?? Stats()
      entry.trips[s.tripID] = (s.tripStartedAt, s.tripEndedAt)
      if s.tripID >= entry.lastTrip {
        entry.lastTrip = s.tripID
        entry.name = s.name
      }
      stats[s.uid] = entry
    }
    let drives = stats.mapValues { driveCount(Array($0.trips.values)) }
    let best = stats
      .filter { drives[$0.key, default: 0] >= minTripsForSuggestion }
      .max { a, b in
        (drives[a.key, default: 0], a.value.lastTrip, a.key) < (drives[b.key, default: 0], b.value.lastTrip, b.key)
      }
    guard let best else { return nil }
    return CarDeviceSuggestion(uid: best.key, name: best.value.name, trips: drives[best.key, default: 0])
  }

  /// Number of drives among trips: sorted by start, a trip starting less than `sameDriveGap`
  /// after the previous one ended continues that drive. Trips without times count alone.
  static func driveCount(_ trips: [(start: Date?, end: Date?)]) -> Int {
    let timed = trips.compactMap { t -> (start: Date, end: Date)? in
      guard let start = t.start else { return nil }
      return (start, t.end ?? start)
    }.sorted { $0.start < $1.start }
    var count = trips.count - timed.count
    var driveEnd: Date?
    for t in timed {
      if let end = driveEnd, t.start.timeIntervalSince(end) < sameDriveGap {
        driveEnd = max(end, t.end)
      } else {
        count += 1
        driveEnd = t.end
      }
    }
    return count
  }

  /// Name to store with an answer: the one from the device's most recent trip, else the one
  /// in the current route (`fallbackName`), else `unknownDevice`.
  public static func answerName(lastTripName: String?, fallbackName: String?) throws -> String {
    if let lastTripName { return lastTripName }
    if let fallbackName { return storedName(fallbackName) }
    throw CarDeviceError.unknownDevice
  }
}
