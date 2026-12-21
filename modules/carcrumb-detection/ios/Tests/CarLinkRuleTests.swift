import XCTest
@testable import CarCrumbDetection

// Car link definition (docs/DECISIONS.md "Araç Bluetooth'u", 20 Dec 2026) and the sensor trace
// `route` record. Pure; runs on macOS CI (`swift test`). Device ids are made-up addresses.
final class CarLinkRuleTests: XCTestCase {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  let adapterA2DP = AudioPort(type: CarLinkRule.bluetoothA2DPType, uid: "02:00:00:00:00:01-tacl", name: "Synthetic Adapter", isOutput: true)
  let adapterHFPIn = AudioPort(type: CarLinkRule.bluetoothHFPType, uid: "02:00:00:00:00:01-tsco", name: "Synthetic Adapter", isOutput: false)
  let headphones = AudioPort(type: CarLinkRule.bluetoothA2DPType, uid: "02:00:00:00:00:02-tacl", name: "Synthetic Headphones", isOutput: true)
  let carAudio = AudioPort(type: CarLinkRule.carAudioType, uid: "CarAudio-1", name: "CarPlay", isOutput: true)
  let speaker = AudioPort(type: CarLinkRule.speakerType, uid: "Speaker", name: "Speaker", isOutput: true)
  let micIn = AudioPort(type: "MicrophoneBuiltIn", uid: "Built-In Microphone", name: "iPhone Microphone", isOutput: false)
  let accepted: Set<String> = ["02:00:00:00:00:01"]

  // MARK: Connected

  func testCarAudioOutputIsCarLinkWithoutAnyAcceptedDevice() {
    XCTAssertTrue(CarLinkRule.isConnected([carAudio, micIn], acceptedDeviceIDs: []))
    XCTAssertFalse(CarLinkRule.knownCarConnected([carAudio], acceptedDeviceIDs: []))
  }

  func testCarAudioAsInputDoesNotCount() {
    var input = carAudio
    input.isOutput = false
    XCTAssertFalse(CarLinkRule.isConnected([speaker, input], acceptedDeviceIDs: []))
  }

  func testAcceptedBluetoothDeviceIsCarLinkOnOutputOrInput() {
    XCTAssertTrue(CarLinkRule.isConnected([adapterA2DP, micIn], acceptedDeviceIDs: accepted))
    XCTAssertTrue(CarLinkRule.isConnected([speaker, adapterHFPIn], acceptedDeviceIDs: accepted), "HFP input only")
    XCTAssertTrue(CarLinkRule.knownCarConnected([adapterA2DP], acceptedDeviceIDs: accepted))
  }

  func testUnacceptedBluetoothDeviceIsNotCarLink() {
    XCTAssertFalse(CarLinkRule.isConnected([adapterA2DP, micIn], acceptedDeviceIDs: []))
    XCTAssertFalse(CarLinkRule.isConnected([headphones], acceptedDeviceIDs: accepted))
    XCTAssertFalse(CarLinkRule.isConnected([speaker, micIn], acceptedDeviceIDs: accepted))
  }

  func testAcceptedIdMatchesAnyPortUidAfterNormalization() {
    // Accepted from a lower-case, dash-separated uid of another profile.
    let other = AudioPort(type: CarLinkRule.bluetoothLEType, uid: "02-00-00-00-00-01", name: "LE", isOutput: true)
    XCTAssertTrue(CarLinkRule.isConnected([other], acceptedDeviceIDs: accepted))
    // A non-Bluetooth port whose uid is accepted counts too (any route port).
    let wired = AudioPort(type: "Headphones", uid: "Synthetic-Unit-7", name: "Unit", isOutput: true)
    XCTAssertTrue(CarLinkRule.isConnected([wired], acceptedDeviceIDs: ["Synthetic-Unit-7"]))
  }

  // MARK: Device id

  func testDeviceIDNormalization() {
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "02:00:00:00:00:01-tacl"), "02:00:00:00:00:01")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "02:00:00:00:00:01-tsco"), "02:00:00:00:00:01")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "0a:bc:00:00:00:01"), "0A:BC:00:00:00:01")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "0a-bc-00-00-00-01"), "0A:BC:00:00:00:01")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "Speaker"), "Speaker")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "  Built-In Microphone "), "Built-In Microphone")
    // Not an address: 7th byte glued on, or a non-hex digit.
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "02:00:00:00:00:017"), "02:00:00:00:00:017")
    XCTAssertEqual(CarLinkRule.deviceID(fromPortUID: "0G:00:00:00:00:01"), "0G:00:00:00:00:01")
  }

  func testBluetoothDevicesAreDedupedAcrossProfiles() {
    let devices = CarLinkRule.bluetoothDevices([adapterA2DP, speaker, adapterHFPIn, headphones, micIn])
    XCTAssertEqual(devices, [
      BluetoothAudioDevice(uid: "02:00:00:00:00:01", name: "Synthetic Adapter"),
      BluetoothAudioDevice(uid: "02:00:00:00:00:02", name: "Synthetic Headphones"),
    ])
    XCTAssertEqual(CarLinkRule.bluetoothDevices([carAudio, speaker]), [])
  }

  // MARK: Route kind (diagnostics)

  func testRouteKind() {
    XCTAssertEqual(CarLinkRule.routeKind([speaker, carAudio]), .carPlay, "any CarAudio output")
    XCTAssertEqual(CarLinkRule.routeKind([adapterA2DP, micIn]), .bluetooth)
    XCTAssertEqual(CarLinkRule.routeKind([speaker]), .speaker)
    XCTAssertEqual(CarLinkRule.routeKind([AudioPort(type: CarLinkRule.receiverType, uid: "r", name: "r", isOutput: true)]), .speaker)
    XCTAssertEqual(CarLinkRule.routeKind([AudioPort(type: "Headphones", uid: "h", name: "h", isOutput: true)]), .other)
    XCTAssertEqual(CarLinkRule.routeKind([adapterHFPIn]), .other, "inputs only: no output")
    XCTAssertEqual(CarLinkRule.routeKind([]), .other)
  }

  // MARK: Sensor trace `route` record

  func testRouteTraceKeepsIdentifiersOnlyForBluetoothPorts() {
    let trace = AudioRouteTrace(reason: .change, ports: [adapterA2DP, carAudio, micIn], acceptedDeviceIDs: accepted)
    XCTAssertEqual(trace.ports, [
      AudioRouteTrace.Port(type: CarLinkRule.bluetoothA2DPType, output: true, uid: "02:00:00:00:00:01-tacl",
                           name: "Synthetic Adapter", knownCar: true),
      AudioRouteTrace.Port(type: CarLinkRule.carAudioType, output: true),
      AudioRouteTrace.Port(type: "MicrophoneBuiltIn", output: false),
    ])
    XCTAssertTrue(trace.carLink)
    XCTAssertTrue(trace.knownCarConnected)
  }

  func testRouteRecordRoundTripsAndReplayIgnoresIt() throws {
    let route = AudioRouteTrace(reason: .gpsStart, ports: [headphones, speaker], acceptedDeviceIDs: [])
    let records = [
      TraceRecord(time: t0, event: .wake(.visit)),
      TraceRecord(time: t0.addingTimeInterval(1), route: route),
      TraceRecord(time: t0.addingTimeInterval(2), event: .tick),
    ]
    var data = Data()
    for r in records { data.append(try TraceFormat.encodeLine(r)) }
    let line = String(decoding: try TraceFormat.encodeLine(records[1]), as: UTF8.self)
    XCTAssertTrue(line.contains("\"route\""))
    XCTAssertTrue(line.contains("\"reason\":\"gpsStart\""))
    XCTAssertEqual(try TraceFormat.decodeLines(data), records)
    XCTAssertEqual(records[1].typeName, "route")
    XCTAssertNil(records[1].event)

    let withRoute = TraceReplayer().replay(records)
    let without = TraceReplayer().replay([records[0], records[2]])
    XCTAssertEqual(withRoute, without)
  }

  /// What scripts/anonymize-trace.js leaves: no name, hashed uid. Still decodes.
  func testAnonymizedRouteRecordDecodes() throws {
    let line = #"{"route":{"carLink":false,"knownCarConnected":false,"ports":[{"knownCar":false,"output":true,"type":"BluetoothA2DPOutput","uid":"dev-0123456789ab-tacl"},{"output":true,"type":"Speaker"}],"reason":"change"},"t":1800000002}"#
    let records = try TraceFormat.decodeLines(Data(line.utf8))
    guard case let .route(route) = records.first?.payload else { return XCTFail("not a route record") }
    XCTAssertNil(route.ports[0].name)
    XCTAssertEqual(route.ports.map(\.type), ["BluetoothA2DPOutput", "Speaker"])
  }
}
