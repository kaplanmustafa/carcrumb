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

/// One row of `trip_bt_ports`: the device was connected during that trip.
public struct TripDeviceSighting: Equatable, Sendable {
  public var tripID: Int64
  public var uid: String
  public var name: String

  public init(tripID: Int64, uid: String, name: String) {
    self.tripID = tripID
    self.uid = uid
    self.name = name
  }
}

/// Why a car device call was refused. Nothing was written.
public enum CarDeviceError: String, Error, Equatable, Sendable {
  /// Empty or longer than `CarDevices.maxUIDLength`.
  case invalidDevice
  /// `answerCarDevice` for a device that was never seen in a trip nor in the current route
  /// (no name to show in Settings).
  case unknownDevice
}

public enum CarDevices {
  /// Distinct trips a device must have been connected in before it is suggested.
  public static let minTripsForSuggestion = 2
  /// Bound for ids and names (schema CHECK constraints, bridge validation).
  public static let maxUIDLength = 256
  public static let maxNameLength = 256

  /// A valid device id: non-empty (after trimming) and at most `maxUIDLength` characters.
  public static func isValidUID(_ uid: String) -> Bool {
    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed == uid && uid.count <= maxUIDLength
  }

  /// Name as stored: cut to `maxNameLength` characters (schema CHECK).
  public static func storedName(_ name: String) -> String {
    name.count <= maxNameLength ? name : String(name.prefix(maxNameLength))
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
  /// CLOSED trips and not decided yet (neither accepted nor rejected), the one seen in the most
  /// trips; ties: the one seen in the most recent trip (highest trip id = latest write, the
  /// same order as the trip list; never the device clock). Name: from its most recent trip.
  /// - Parameters:
  ///   - sightings: `trip_bt_ports` rows of closed trips only.
  ///   - decided: ids with an answer (accepted or rejected).
  public static func suggestion(sightings: [TripDeviceSighting], decided: Set<String>) -> CarDeviceSuggestion? {
    struct Stats { var trips = Set<Int64>(); var lastTrip: Int64 = .min; var name = "" }
    var stats: [String: Stats] = [:]
    for s in sightings where !decided.contains(s.uid) {
      var entry = stats[s.uid] ?? Stats()
      entry.trips.insert(s.tripID)
      if s.tripID >= entry.lastTrip {
        entry.lastTrip = s.tripID
        entry.name = s.name
      }
      stats[s.uid] = entry
    }
    let best = stats
      .filter { $0.value.trips.count >= minTripsForSuggestion }
      .max { a, b in
        (a.value.trips.count, a.value.lastTrip, a.key) < (b.value.trips.count, b.value.lastTrip, b.key)
      }
    guard let best else { return nil }
    return CarDeviceSuggestion(uid: best.key, name: best.value.name, trips: best.value.trips.count)
  }

  /// Name to store with an answer: the one from the device's most recent trip, else the one
  /// in the current route (`fallbackName`), else `unknownDevice`.
  public static func answerName(lastTripName: String?, fallbackName: String?) throws -> String {
    if let lastTripName { return lastTripName }
    if let fallbackName { return storedName(fallbackName) }
    throw CarDeviceError.unknownDevice
  }
}
