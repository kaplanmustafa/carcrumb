import Foundation
import GRDB
import XCTest
import CarCrumbDetection
@testable import CarCrumbStore

// docs/DECISIONS.md "Araç Bluetooth'u" and "Bağlantısız park" (20 Dec 2026): learned car
// devices (trip_bt_ports, car_devices, suggestion rule) and unlinked parks (geofence park,
// manual edits). Same scenarios against both stores; SQLite-only checks (migration v4 → v5,
// triggers) below. Synthetic values only: coordinates in the 41.0±0.1 / -40.0±0.1 box,
// device ids are made-up addresses. Runs on macOS CI (`swift test`).

enum CarDeviceFixtures {
  static let adapter = BluetoothAudioDevice(uid: "02:00:00:00:00:01", name: "Synthetic CarPlay Adapter")
  static let headphones = BluetoothAudioDevice(uid: "02:00:00:00:00:02", name: "Synthetic Headphones")
  static let speaker = BluetoothAudioDevice(uid: "02:00:00:00:00:03", name: "Synthetic Speaker")

  /// A closed trip (60 s by default) with these devices recorded. Trips here start ≥ 1000 s
  /// apart, so they are separate drives (`CarDevices.sameDriveGap`, 10 min).
  @discardableResult
  static func trip(
    _ store: DetectionStore, at start: TimeInterval, devices: [BluetoothAudioDevice], status: TripStatus = .uncertain,
    duration: TimeInterval = 60
  ) throws -> Int64 {
    let id = try store.beginTrip(startedAt: StoreFixtures.date(start))
    try store.recordTripBluetoothDevices(devices, tripID: id)
    try store.endTrip(tripID: id, status: status, endedAt: StoreFixtures.date(start + duration))
    return id
  }
}

enum CarDeviceScenarios {
  typealias F = CarDeviceFixtures

  static func recordsDevicesPerTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.recordTripBluetoothDevices([F.adapter], tripID: trip)
    // Again (route change / endTrip): insert or ignore, the first name is kept.
    try store.recordTripBluetoothDevices(
      [BluetoothAudioDevice(uid: F.adapter.uid, name: "Renamed"), F.headphones], tripID: trip)
    // Invalid ids are skipped; an unknown trip writes nothing.
    try store.recordTripBluetoothDevices(
      [BluetoothAudioDevice(uid: "", name: "x"), BluetoothAudioDevice(uid: String(repeating: "a", count: 300), name: "x")],
      tripID: trip)
    try store.recordTripBluetoothDevices([F.speaker], tripID: 999_999)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: trip), [F.adapter, F.headphones], file: file, line: line)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: 999_999), [], file: file, line: line)
    // A long name is cut to the schema bound.
    let other = try store.beginTrip(startedAt: StoreFixtures.date(1000))
    try store.recordTripBluetoothDevices([BluetoothAudioDevice(uid: F.speaker.uid, name: String(repeating: "n", count: 400))], tripID: other)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: other).first?.name.count, CarDevices.maxNameLength, file: file, line: line)
  }

  /// ≥ 2 distinct closed trips; an open trip does not count; most trips first.
  static func suggestionNeedsTwoClosedTrips(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertNil(try store.carDeviceSuggestion(), file: file, line: line)
    try F.trip(store, at: 0, devices: [F.adapter, F.headphones])
    XCTAssertNil(try store.carDeviceSuggestion(), "one trip is not enough", file: file, line: line)
    let open = try store.beginTrip(startedAt: StoreFixtures.date(1000))
    try store.recordTripBluetoothDevices([F.adapter], tripID: open)
    XCTAssertNil(try store.carDeviceSuggestion(), "an open trip does not count", file: file, line: line)
    try store.endTrip(tripID: open, status: .uncertain, endedAt: StoreFixtures.date(1600))
    XCTAssertEqual(try store.carDeviceSuggestion(), CarDeviceSuggestion(uid: F.adapter.uid, name: F.adapter.name, trips: 2), file: file, line: line)
    // Headphones reach 3 trips: they win (most trips).
    try F.trip(store, at: 2000, devices: [F.headphones])
    try F.trip(store, at: 3000, devices: [F.headphones])
    XCTAssertEqual(try store.carDeviceSuggestion()?.uid, F.headphones.uid, file: file, line: line)
    XCTAssertEqual(try store.carDeviceSuggestion()?.trips, 3, file: file, line: line)
  }

  /// A short-stop split (two trips < 10 min apart) is one drive: it alone never triggers the
  /// suggestion; another drive later does, and `trips` counts drives.
  static func splitTripsCountAsOneDrive(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, devices: [F.adapter], duration: 600) // ends at 600
    try F.trip(store, at: 600 + 599, devices: [F.adapter], duration: 600) // 9 min 59 s later
    XCTAssertNil(try store.carDeviceSuggestion(), "split by a short stop: one drive", file: file, line: line)
    try F.trip(store, at: 1799 + 600, devices: [F.adapter]) // exactly 10 min later: a new drive
    XCTAssertEqual(try store.carDeviceSuggestion(), CarDeviceSuggestion(uid: F.adapter.uid, name: F.adapter.name, trips: 2),
                   file: file, line: line)
  }

  /// Equal trip counts: the device of the most recent trip; its name from its latest trip.
  static func suggestionTieMostRecent(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, devices: [F.adapter, F.headphones])
    try F.trip(store, at: 1000, devices: [F.headphones])
    try F.trip(store, at: 2000, devices: [BluetoothAudioDevice(uid: F.adapter.uid, name: "Adapter (renamed)")])
    XCTAssertEqual(
      try store.carDeviceSuggestion(), CarDeviceSuggestion(uid: F.adapter.uid, name: "Adapter (renamed)", trips: 2),
      file: file, line: line)
  }

  /// Decided devices are never suggested; removal forgets the answer.
  static func decidedNotSuggestedAndRemoval(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    try F.trip(store, at: 0, devices: [F.adapter, F.headphones])
    try F.trip(store, at: 1000, devices: [F.adapter, F.headphones])
    try F.trip(store, at: 2000, devices: [F.adapter])
    XCTAssertEqual(try store.carDeviceSuggestion()?.uid, F.adapter.uid, file: file, line: line)

    let accepted = try store.answerCarDevice(uid: F.adapter.uid, isCar: true, fallbackName: nil, now: StoreFixtures.date(5000))
    XCTAssertEqual(accepted, CarDevice(uid: F.adapter.uid, name: F.adapter.name, state: .accepted, decidedAt: StoreFixtures.date(5000)),
                   file: file, line: line)
    XCTAssertEqual(try store.carDeviceSuggestion()?.uid, F.headphones.uid, "next candidate", file: file, line: line)
    try store.answerCarDevice(uid: F.headphones.uid, isCar: false, fallbackName: nil, now: StoreFixtures.date(5100))
    XCTAssertNil(try store.carDeviceSuggestion(), "rejected is never asked again", file: file, line: line)
    XCTAssertEqual(try store.carDevices(state: .accepted).map(\.uid), [F.adapter.uid], file: file, line: line)
    XCTAssertEqual(try store.carDevices(state: .rejected).map(\.uid), [F.headphones.uid], file: file, line: line)

    // Changing the answer replaces it.
    try store.answerCarDevice(uid: F.headphones.uid, isCar: true, fallbackName: nil, now: StoreFixtures.date(5200))
    XCTAssertEqual(try store.carDevices(state: .accepted).map(\.uid), [F.headphones.uid, F.adapter.uid],
                   "most recently decided first", file: file, line: line)
    XCTAssertEqual(try store.carDevices(state: .rejected), [], file: file, line: line)

    // Remove: neither accepted nor rejected; with ≥ 2 trips it is a candidate again.
    try store.removeCarDevice(uid: F.adapter.uid)
    try store.removeCarDevice(uid: "02:00:00:00:00:99") // unknown: no-op
    XCTAssertEqual(try store.carDevices(state: .accepted).map(\.uid), [F.headphones.uid], file: file, line: line)
    XCTAssertEqual(try store.carDeviceSuggestion()?.uid, F.adapter.uid, file: file, line: line)
  }

  /// Name: latest trip, else the current route's name, else unknownDevice; invalid ids refused.
  static func answerNameAndValidation(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertThrowsError(try store.answerCarDevice(uid: F.speaker.uid, isCar: true, fallbackName: nil, now: StoreFixtures.date(0)),
                         file: file, line: line) { XCTAssertEqual($0 as? CarDeviceError, .unknownDevice, file: file, line: line) }
    let device = try store.answerCarDevice(uid: F.speaker.uid, isCar: true, fallbackName: "From route", now: StoreFixtures.date(0))
    XCTAssertEqual(device.name, "From route", file: file, line: line)
    for bad in ["", " 02:00:00:00:00:01", String(repeating: "a", count: CarDevices.maxUIDLength + 1)] {
      XCTAssertThrowsError(try store.answerCarDevice(uid: bad, isCar: true, fallbackName: "x", now: StoreFixtures.date(0)),
                           file: file, line: line) { XCTAssertEqual($0 as? CarDeviceError, .invalidDevice, file: file, line: line) }
    }
    XCTAssertEqual(try store.carDevices(state: .accepted).map(\.uid), [F.speaker.uid], file: file, line: line)
  }

  /// Sightings go with their trip: deleted with it, moved by a merge, kept by the first part
  /// of a split; "Geçmişi sil" removes them but keeps the answers.
  static func sightingsFollowTripEdits(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    typealias M = ManualEditFixtures
    let a = try M.trip(store, at: 0, route: M.route(5, from: 0))
    try store.recordTripBluetoothDevices([F.adapter], tripID: a)
    let b = try M.trip(store, at: 1000)
    try store.recordTripBluetoothDevices([F.headphones], tripID: b)
    let merged = try XCTUnwrap(try store.mergeTrips(a, b).tripID, file: file, line: line)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: merged), [F.adapter, F.headphones], file: file, line: line)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: a), [], file: file, line: line)

    let second = try XCTUnwrap(try store.splitTrip(tripID: merged, pointIndex: 2).tripID, file: file, line: line)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: merged).count, 2, file: file, line: line)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: second), [], "one drive never counts twice", file: file, line: line)

    try store.deleteTrip(tripID: merged)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: merged), [], file: file, line: line)

    try F.trip(store, at: 3000, devices: [F.adapter])
    try F.trip(store, at: 4000, devices: [F.adapter])
    try store.answerCarDevice(uid: F.adapter.uid, isCar: true, fallbackName: nil, now: StoreFixtures.date(5000))
    try store.deleteAllHistory()
    XCTAssertNil(try store.carDeviceSuggestion(), file: file, line: line)
    XCTAssertEqual(try store.carDevices(state: .accepted).map(\.uid), [F.adapter.uid], "answers are settings", file: file, line: line)
  }

  /// Settings list (`listCarDevices`): accepted first, then rejected, each newest decision
  /// first; a rejected device is listed (its name is visible) and can be forgotten.
  static func listsAcceptedThenRejected(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(try store.allCarDevices(), [], file: file, line: line)
    try store.answerCarDevice(uid: F.headphones.uid, isCar: false, fallbackName: F.headphones.name, now: StoreFixtures.date(100))
    try store.answerCarDevice(uid: F.adapter.uid, isCar: true, fallbackName: F.adapter.name, now: StoreFixtures.date(200))
    try store.answerCarDevice(uid: F.speaker.uid, isCar: false, fallbackName: F.speaker.name, now: StoreFixtures.date(300))
    let other = BluetoothAudioDevice(uid: "02:00:00:00:00:04", name: "Synthetic Second Car")
    try store.answerCarDevice(uid: other.uid, isCar: true, fallbackName: other.name, now: StoreFixtures.date(50))
    let all = try store.allCarDevices()
    XCTAssertEqual(all.map(\.uid), [F.adapter.uid, other.uid, F.speaker.uid, F.headphones.uid], file: file, line: line)
    XCTAssertEqual(all.map(\.state), [.accepted, .accepted, .rejected, .rejected], file: file, line: line)
    XCTAssertEqual(all.last?.name, F.headphones.name, "a rejected device's name is visible", file: file, line: line)

    try store.removeCarDevice(uid: F.headphones.uid)
    XCTAssertFalse(try store.allCarDevices().contains { $0.uid == F.headphones.uid }, "rejected one forgotten", file: file, line: line)
    XCTAssertEqual(try store.carDevices(state: .rejected).map(\.uid), [F.speaker.uid], file: file, line: line)
  }

  /// Bounds count Unicode scalars like SQLite `length()`: a name of 256 characters with a
  /// combining mark each (512 scalars) is cut to 256 scalars and is accepted by the CHECK.
  static func lengthsCountUnicodeScalars(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let combining = String(repeating: "e\u{0301}", count: CarDevices.maxNameLength) // 256 Characters, 512 scalars
    XCTAssertEqual(combining.count, CarDevices.maxNameLength, file: file, line: line)
    let stored = CarDevices.storedName(combining)
    XCTAssertEqual(stored.unicodeScalars.count, CarDevices.maxNameLength, file: file, line: line)

    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.recordTripBluetoothDevices([BluetoothAudioDevice(uid: F.adapter.uid, name: combining)], tripID: trip)
    XCTAssertEqual(try store.tripBluetoothDevices(tripID: trip).first?.name.unicodeScalars.count, CarDevices.maxNameLength,
                   file: file, line: line)

    // An id of 200 characters but 400 scalars is over the bound (SQLite would refuse it).
    let longID = String(repeating: "a\u{0301}", count: 200)
    XCTAssertFalse(CarDevices.isValidUID(longID), file: file, line: line)
    XCTAssertTrue(CarDevices.isValidUID(String(repeating: "a\u{0301}", count: CarDevices.maxUIDLength / 2)), file: file, line: line)
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try listsAcceptedThenRejected(make())
    try lengthsCountUnicodeScalars(make())
    try recordsDevicesPerTrip(make())
    try suggestionNeedsTwoClosedTrips(make())
    try suggestionTieMostRecent(make())
    try splitTripsCountAsOneDrive(make())
    try decidedNotSuggestedAndRemoval(make())
    try answerNameAndValidation(make())
    try sightingsFollowTripEdits(make())
  }
}

/// Unlinked parks and the geofence park through manual edits.
enum UnlinkedParkScenarios {
  /// A closed trip with a park written the way the engine does it (uncertain → low).
  @discardableResult
  static func trip(
    _ store: DetectionStore, at start: TimeInterval, status: TripStatus, lat: Double, confidence: Confidence = .low
  ) throws -> Int64 {
    let id = try store.beginTrip(startedAt: StoreFixtures.date(start))
    try store.endTrip(tripID: id, status: status, endedAt: StoreFixtures.date(start + 600))
    try store.saveParking(StoreFixtures.park(start + 600, confidence, lat: lat), tripID: id)
    return id
  }

  /// "Bu benim aracımdı" on the trip of the current unlinked park: the park becomes linked.
  /// The geofence already belongs to it (newest park, wake-only geofence since 22 Dec 2026),
  /// so it does not move; the high car park stays an alternative.
  static func confirmMovesGeofenceToCurrentPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try trip(store, at: 0, status: .confirmed, lat: 41.02, confidence: .high)
    let bus = try trip(store, at: 1000, status: .uncertain, lat: 41.03)
    XCTAssertEqual(try store.lastParking()?.tripID, bus, file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.tripID, bus, "newest park owns the geofence", file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [bus, car], "display rules unchanged", file: file, line: line)

    let result = try store.setTripConfirmed(tripID: bus, confirmed: true)
    XCTAssertFalse(result.geofenceParkingChanged, "same row and point", file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.tripID, bus, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.latitude, 41.03, file: file, line: line)
    XCTAssertEqual(result.currentParking?.unlinked, false, file: file, line: line)
    XCTAssertTrue(result.currentParkingChanged, "same row, no longer unlinked", file: file, line: line)
    XCTAssertEqual(result.currentParking?.confidence, .low, "no retroactive upgrade", file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.tripID, bus, file: file, line: line)
  }

  /// Confirming an older uncertain trip whose unlinked park is not the newest: no geofence move.
  static func confirmOlderUnlinkedKeepsGeofence(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let bus = try trip(store, at: 0, status: .uncertain, lat: 41.03)
    let car = try trip(store, at: 1000, status: .confirmed, lat: 41.02, confidence: .high)
    let result = try store.setTripConfirmed(tripID: bus, confirmed: true)
    XCTAssertFalse(result.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.tripID, car, file: file, line: line)
    XCTAssertFalse(result.currentParkingChanged, file: file, line: line)
  }

  /// "Benim aracım değildi" on an (already) uncertain trip deletes its unlinked park; the geofence
  /// falls back to the car park (the newest left). Deleting the trip does the same.
  static func denyOrDeleteRemovesUnlinkedPark(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try trip(store, at: 0, status: .confirmed, lat: 41.02, confidence: .high)
    let bus = try trip(store, at: 1000, status: .uncertain, lat: 41.03)
    let denied = try store.setTripConfirmed(tripID: bus, confirmed: false)
    XCTAssertTrue(denied.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(denied.currentParking?.tripID, car, file: file, line: line)
    XCTAssertTrue(denied.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(denied.geofenceParking?.tripID, car, file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == bus }?.status, .uncertain, file: file, line: line)

    let taxi = try trip(store, at: 2000, status: .uncertain, lat: 41.04)
    let deleted = try store.deleteTrip(tripID: taxi)
    XCTAssertEqual(deleted.currentParking?.tripID, car, file: file, line: line)
    XCTAssertTrue(deleted.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(deleted.geofenceParking?.tripID, car, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [car], file: file, line: line)
  }

  /// Deleting the car's trip while an unlinked park is current: the geofence stays at the
  /// unlinked park (it is the newest park, wake-only geofence since 22 Dec 2026).
  static func deletingLinkedParkNeverMovesGeofenceToUnlinked(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try trip(store, at: 0, status: .confirmed, lat: 41.02, confidence: .high)
    let bus = try trip(store, at: 1000, status: .uncertain, lat: 41.03)
    let result = try store.deleteTrip(tripID: car)
    XCTAssertFalse(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, bus, file: file, line: line)
    XCTAssertFalse(result.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.tripID, bus, file: file, line: line)
  }

  /// Split keeps the unlinked park on the second part (same status); a manual park cannot
  /// attach to an uncertain trip but becomes current and takes the geofence.
  static func splitAndManualParkWithUnlinked(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    typealias M = ManualEditFixtures
    let bus = try M.trip(store, at: 0, route: M.route(5, from: 0), status: .uncertain, park: (.low, 41.03))
    XCTAssertEqual(try store.lastParking()?.unlinked, true, file: file, line: line)
    let second = try XCTUnwrap(try store.splitTrip(tripID: bus, pointIndex: 2).tripID, file: file, line: line)
    let park = try XCTUnwrap(try store.lastParking(), file: file, line: line)
    XCTAssertEqual(park.tripID, second, file: file, line: line)
    XCTAssertTrue(park.unlinked, file: file, line: line)

    let manual = try store.setManualParking(latitude: 41.05, longitude: -39.95, now: StoreFixtures.date(5000))
    XCTAssertNil(manual.tripID, "never attached to an uncertain trip", file: file, line: line)
    XCTAssertTrue(manual.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(manual.geofenceParking?.source, .manual, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.unlinked), [false, true], file: file, line: line)
  }

  /// Merging the geofence trip (confirmed) with a later uncertain trip holding an unlinked
  /// park: the result is uncertain, both parks go (earlier's always, later's because the
  /// result is uncertain), and the geofence falls back to the previous linked park.
  static func mergeUncertainWithGeofenceTrip(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let previous = try trip(store, at: 0, status: .confirmed, lat: 41.01, confidence: .high)
    let car = try trip(store, at: 1000, status: .confirmed, lat: 41.02, confidence: .high)
    let bus = try trip(store, at: 2000, status: .uncertain, lat: 41.03)
    XCTAssertEqual(try store.lastParking()?.tripID, bus, file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.tripID, bus, file: file, line: line)

    let result = try store.mergeTrips(car, bus)
    XCTAssertEqual(result.tripID, bus, "the later row is kept", file: file, line: line)
    XCTAssertEqual(try store.trips(limit: 10).first { $0.id == bus }?.status, .uncertain, file: file, line: line)
    XCTAssertEqual(try store.recentParkings().map(\.tripID), [previous], "both merged parks removed", file: file, line: line)
    XCTAssertTrue(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, previous, file: file, line: line)
    XCTAssertTrue(result.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.tripID, previous, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.latitude, 41.01, file: file, line: line)
    XCTAssertEqual(try store.geofenceParking()?.tripID, previous, file: file, line: line)
  }

  /// A split moves the park row to the second part but never moves the geofence: neither for
  /// the trip holding the geofence park nor for an uncertain trip with an unlinked park.
  static func splitKeepsGeofence(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    typealias M = ManualEditFixtures
    let car = try M.trip(store, at: 0, route: M.route(5, from: 0), park: (.high, 41.02))
    let carPark = try XCTUnwrap(try store.geofenceParking(), file: file, line: line)
    let carSplit = try store.splitTrip(tripID: car, pointIndex: 2)
    let carSecond = try XCTUnwrap(carSplit.tripID, file: file, line: line)
    XCTAssertEqual(carSplit.currentParking?.tripID, carSecond, file: file, line: line)
    XCTAssertTrue(carSplit.currentParkingChanged, "same row, new trip reference", file: file, line: line)
    XCTAssertFalse(carSplit.geofenceParkingChanged, "same row and point", file: file, line: line)
    XCTAssertEqual(carSplit.geofenceParking?.id, carPark.id, file: file, line: line)

    let bus = try M.trip(store, at: 1000, route: M.route(5, from: 1000), status: .uncertain, park: (.low, 41.03))
    let busSplit = try store.splitTrip(tripID: bus, pointIndex: 2)
    XCTAssertEqual(busSplit.currentParking?.unlinked, true, file: file, line: line)
    XCTAssertFalse(busSplit.geofenceParkingChanged, "same row and point", file: file, line: line)
    XCTAssertEqual(busSplit.geofenceParking?.id, busSplit.currentParking?.id, "the newest park keeps it", file: file, line: line)
  }

  /// "Yolculuk ekle" writes no park: current and geofence park unchanged, also while the
  /// current park is unlinked (geofence = that newest park, wake-only).
  static func addManualTripKeepsParks(_ store: DetectionStore, file: StaticString = #filePath, line: UInt = #line) throws {
    let car = try trip(store, at: 0, status: .confirmed, lat: 41.02, confidence: .high)
    let bus = try trip(store, at: 1000, status: .uncertain, lat: 41.03)
    let result = try store.addManualTrip(
      startedAt: StoreFixtures.date(5000), endedAt: StoreFixtures.date(5600), distanceMeters: nil,
      now: StoreFixtures.date(6000))
    XCTAssertNotNil(result.tripID, file: file, line: line)
    XCTAssertFalse(result.currentParkingChanged, file: file, line: line)
    XCTAssertEqual(result.currentParking?.tripID, bus, file: file, line: line)
    XCTAssertEqual(result.currentParking?.unlinked, true, file: file, line: line)
    XCTAssertFalse(result.geofenceParkingChanged, file: file, line: line)
    XCTAssertEqual(result.geofenceParking?.tripID, bus, file: file, line: line)
    _ = car
  }

  static func runAll(_ make: () throws -> DetectionStore) throws {
    try confirmMovesGeofenceToCurrentPark(make())
    try confirmOlderUnlinkedKeepsGeofence(make())
    try denyOrDeleteRemovesUnlinkedPark(make())
    try deletingLinkedParkNeverMovesGeofenceToUnlinked(make())
    try splitAndManualParkWithUnlinked(make())
    try mergeUncertainWithGeofenceTrip(make())
    try splitKeepsGeofence(make())
    try addManualTripKeepsParks(make())
  }
}

final class InMemoryCarDeviceTests: XCTestCase {
  func testSameCarDeviceRulesAsSQLiteStore() throws {
    try CarDeviceScenarios.runAll { InMemoryDetectionStore() }
  }

  func testSameUnlinkedParkRulesAsSQLiteStore() throws {
    try UnlinkedParkScenarios.runAll { InMemoryDetectionStore() }
  }
}

final class GRDBCarDeviceTests: TemporaryDirectoryTestCase {
  private func fresh() -> DetectionStore {
    let dir = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return GRDBDetectionStore(directoryProvider: { dir })
  }

  func testRecordsDevicesPerTrip() throws { try CarDeviceScenarios.recordsDevicesPerTrip(fresh()) }
  func testSuggestionNeedsTwoClosedTrips() throws { try CarDeviceScenarios.suggestionNeedsTwoClosedTrips(fresh()) }
  func testSuggestionTieMostRecent() throws { try CarDeviceScenarios.suggestionTieMostRecent(fresh()) }
  func testSplitTripsCountAsOneDrive() throws { try CarDeviceScenarios.splitTripsCountAsOneDrive(fresh()) }
  func testDecidedNotSuggestedAndRemoval() throws { try CarDeviceScenarios.decidedNotSuggestedAndRemoval(fresh()) }
  func testAnswerNameAndValidation() throws { try CarDeviceScenarios.answerNameAndValidation(fresh()) }
  func testSightingsFollowTripEdits() throws { try CarDeviceScenarios.sightingsFollowTripEdits(fresh()) }

  func testConfirmMovesGeofenceToCurrentPark() throws { try UnlinkedParkScenarios.confirmMovesGeofenceToCurrentPark(fresh()) }
  func testConfirmOlderUnlinkedKeepsGeofence() throws { try UnlinkedParkScenarios.confirmOlderUnlinkedKeepsGeofence(fresh()) }
  func testDenyOrDeleteRemovesUnlinkedPark() throws { try UnlinkedParkScenarios.denyOrDeleteRemovesUnlinkedPark(fresh()) }
  func testDeletingLinkedParkNeverMovesGeofenceToUnlinked() throws {
    try UnlinkedParkScenarios.deletingLinkedParkNeverMovesGeofenceToUnlinked(fresh())
  }
  func testSplitAndManualParkWithUnlinked() throws { try UnlinkedParkScenarios.splitAndManualParkWithUnlinked(fresh()) }
  func testMergeUncertainWithGeofenceTrip() throws { try UnlinkedParkScenarios.mergeUncertainWithGeofenceTrip(fresh()) }
  func testSplitKeepsGeofence() throws { try UnlinkedParkScenarios.splitKeepsGeofence(fresh()) }
  func testAddManualTripKeepsParks() throws { try UnlinkedParkScenarios.addManualTripKeepsParks(fresh()) }
  func testListsAcceptedThenRejected() throws { try CarDeviceScenarios.listsAcceptedThenRejected(fresh()) }
  func testLengthsCountUnicodeScalars() throws { try CarDeviceScenarios.lengthsCountUnicodeScalars(fresh()) }

  // MARK: SQLite only

  func testMigrationV4ToV5KeepsDataAndAllowsUnlinkedPark() throws {
    let path = directory.appendingPathComponent(GRDBDetectionStore.fileName).path
    let old = try DatabaseQueue(path: path, configuration: GRDBDetectionStore.configuration())
    try StoreSchema.migrator.migrate(old, upTo: "v4_manual_trips")
    try old.write { db in
      XCTAssertFalse(try db.tableExists("car_devices"))
      // 1: confirmed with a high park, 2: uncertain (no park possible before v5).
      for (start, status) in [(0.0, "confirmed"), (2000.0, "uncertain")] { // separate drives (> 10 min apart)
        try db.execute(
          sql: "INSERT INTO trips (startedAt, detectedAt, endedAt, status, distanceMeters) VALUES (?, ?, ?, ?, 100)",
          arguments: [StoreFixtures.date(start), StoreFixtures.date(start), StoreFixtures.date(start + 600), status])
      }
      try db.execute(
        sql: """
          INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt, source)
          VALUES (1, 41.02, -39.98, 6, 'high', ?, ?, 'auto')
          """,
        arguments: [StoreFixtures.date(600), StoreFixtures.date(595)])
      // v1 trigger still active before v5.
      XCTAssertThrowsError(try db.execute(
        sql: """
          INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt)
          VALUES (2, 41.03, -39.97, 6, 'low', ?, ?)
          """,
        arguments: [StoreFixtures.date(2600), StoreFixtures.date(2595)]))
    }
    try old.close()

    let store = makeStore()
    XCTAssertEqual(try store.trips(limit: 10).map(\.status), [.uncertain, .confirmed])
    let kept = try XCTUnwrap(try store.lastParking())
    XCTAssertEqual(kept.tripID, 1)
    XCTAssertFalse(kept.unlinked)
    try store.read { db in
      XCTAssertEqual(
        try StoreSchema.migrator.appliedIdentifiers(db),
        ["v1_trips_parkings", "v2_trip_points", "v3_manual_edits", "v4_manual_trips", "v5_car_devices", "v6_parking_note", "v7_pending_park_note"])
      XCTAssertTrue(try db.tableExists("trip_bt_ports"))
      XCTAssertTrue(try db.tableExists("car_devices"))
    }
    XCTAssertEqual(try store.saveParking(StoreFixtures.park(2600, .low, lat: 41.03), tripID: 2), .inserted)
    XCTAssertEqual(try store.lastParking()?.unlinked, true)
    XCTAssertEqual(try store.geofenceParking()?.tripID, 2, "newest park, wake-only geofence")
    try store.recordTripBluetoothDevices([CarDeviceFixtures.adapter], tripID: 1)
    try store.recordTripBluetoothDevices([CarDeviceFixtures.adapter], tripID: 2)
    XCTAssertEqual(try store.carDeviceSuggestion()?.trips, 2)
  }

  /// Schema v5 triggers: an uncertain trip takes a low automatic park even without the
  /// policy, never a high or manual one (insert or update).
  func testTriggersAllowOnlyLowAutomaticParkForUncertainTrip() throws {
    let store = makeStore()
    let trip = try store.beginTrip(startedAt: StoreFixtures.date(0))
    try store.endTrip(tripID: trip, status: .uncertain, endedAt: StoreFixtures.date(600))
    let dbQueue = try DatabaseQueue(path: directory.appendingPathComponent(GRDBDetectionStore.fileName).path)
    let insert = """
      INSERT INTO parkings (tripId, latitude, longitude, accuracy, confidence, parkedAt, fixAt, source)
      VALUES (?, 41.0, -40.0, 5, ?, ?, ?, ?)
      """
    XCTAssertThrowsError(try dbQueue.write { db in
      try db.execute(sql: insert, arguments: [trip, "low", StoreFixtures.date(600), StoreFixtures.date(600), "manual"])
    })
    try dbQueue.write { db in
      try db.execute(sql: insert, arguments: [trip, "low", StoreFixtures.date(600), StoreFixtures.date(600), "auto"])
    }
    XCTAssertThrowsError(try dbQueue.write { db in
      try db.execute(sql: "UPDATE parkings SET confidence = 'high' WHERE tripId = ?", arguments: [trip])
    })
    XCTAssertEqual(try store.lastParking()?.confidence, .low)
  }

  /// Deleting a trip removes its sightings (no orphan device rows with a trip reference).
  func testSightingsCascadeWithTrip() throws {
    let store = makeStore()
    let trip = try CarDeviceFixtures.trip(store, at: 0, devices: [CarDeviceFixtures.adapter], status: .confirmed)
    try store.deleteTrip(tripID: trip)
    try store.read { db in
      XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trip_bt_ports"), 0)
    }
  }
}
