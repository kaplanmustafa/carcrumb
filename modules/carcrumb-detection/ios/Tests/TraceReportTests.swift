import XCTest
@testable import CarCrumbDetection

// `TraceReport` (the `carcrumb-replay` tool's logic, docs/FIELD_TEST.md "Kayıt tekrar (replay)")
// over the synthetic fixtures. Runs only on macOS CI (`swift test`). Synthetic coordinates only
// (41.0±0.1 / -40.0±0.1).
final class TraceReportTests: XCTestCase {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

  static let metresPerDegreeLat = 6_371_000.0 * .pi / 180

  /// <repo>/fixtures/traces, resolved from this file:
  /// <repo>/modules/carcrumb-detection/ios/Tests/TraceReportTests.swift
  static let tracesDir: URL = {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url.appendingPathComponent("fixtures/traces", isDirectory: true)
  }()

  func records(_ name: String) throws -> [TraceRecord] {
    try TraceFormat.decodeLines(Data(contentsOf: Self.tracesDir.appendingPathComponent(name)))
  }

  func report(_ name: String) throws -> TraceReport {
    TraceReport.analyze(try records(name))
  }

  // MARK: Fixtures

  /// Wake 00:00, automotive 00:05, driving confirmed 00:10, walking from 10:04 (reported
  /// 10:19), park confirmed 11:00 at the 10:00 standstill fix, 56 m from the latest fix.
  func testNormalDrive() throws {
    let r = try report("synthetic_normal_drive.jsonl")
    XCTAssertEqual(r.header.recordCount, 15)
    XCTAssertEqual(r.header.spanSeconds, 660)
    XCTAssertEqual(r.header.finalState, "PARKED")
    XCTAssertEqual(r.header.recordTypes["location"], 8)

    XCTAssertEqual(r.trips.count, 1)
    let trip = try XCTUnwrap(r.trips.first)
    XCTAssertEqual(trip.origin, "wake")
    XCTAssertEqual(trip.wakeAt, 0)
    XCTAssertEqual(trip.firstAutomotiveAt, 5)
    XCTAssertEqual(trip.maybeDrivingAt, 0)
    XCTAssertEqual(trip.drivingAt, 10)
    XCTAssertEqual(trip.confirmDelaySeconds, 5)
    XCTAssertEqual(trip.startAt, 0)
    XCTAssertEqual(trip.endedAt, 660)
    XCTAssertEqual(trip.status, "confirmed")
    XCTAssertEqual(trip.startPoint, .noDeparture, "replay starts at IDLE: no previous park")

    let park = try XCTUnwrap(trip.park)
    XCTAssertEqual(park.confidence, "high")
    XCTAssertEqual(park.pointAt, 600)
    XCTAssertEqual(park.walkingStartAt, 604)
    XCTAssertEqual(park.confirmDelaySeconds, 56)
    XCTAssertEqual(park.distanceFromWalkStartFixMeters, 0, "park = the fix at the walking start")
    XCTAssertEqual(park.distanceFromLastFixMeters, 56)

    let text = r.text()
    for line in [
      "Kayıt: 15 satır, süre 11:00 (ilk kayıt 00:00, son kayıt 11:00)",
      "     00:00  IDLE → MAYBE_DRIVING (wake: significantLocationChange)",
      "     00:05  İlk automotive (Core Motion), başlangıcı 00:05",
      "     00:10  MAYBE_DRIVING → DRIVING (location: hız 12.0 m/s, ±8 m)",
      "     00:10  Yolculuk #1 başladı: sürüş doğrulandı, yolculuk başlangıcı 00:00; ilk automotive'den 5 sn sonra",
      "     10:19  walking raporu, başlangıcı 10:04 (15 sn geç)",
      "     11:00  Park yazıldı: yüksek güven; park noktası 10:00; yürüme başlangıcı 10:04, onay 56 sn sonra; yürüme başındaki konuma 0 m; son konuma 56 m",
      "     11:00  Uyandırma geofence'i kuruldu (150 m)",
      "Özet: 1 yolculuk",
      "  Park: yüksek güven, yürümeden 56 sn sonra onaylandı, yürüme başındaki konuma 0 m, son konuma 56 m",
      "  Başlangıç noktası: yok, önceki park bilinmiyor",
    ] {
      XCTAssertTrue(text.contains(line), "missing: \(line)\n\(text)")
    }
    try assertNoCoordinates(r, from: records("synthetic_normal_drive.jsonl"))
  }

  /// Fuel stop with car link: the trip splits at the walking start (05:10) with a high park at
  /// the pump; the second piece begins at 09:05, its route at the pump.
  func testFuelStopSplit() throws {
    let r = try report("synthetic_fuel_stop_4min_split.jsonl")
    XCTAssertEqual(r.trips.count, 2)
    XCTAssertEqual(r.trips[0].endedAt, 310)
    XCTAssertEqual(r.trips[0].park?.confidence, "high")
    XCTAssertEqual(r.trips[0].park?.walkingStartAt, 310)
    XCTAssertEqual(r.trips[0].park?.distanceFromWalkStartFixMeters, 0)
    XCTAssertEqual(r.trips[1].origin, "shortStopSplit")
    XCTAssertEqual(r.trips[1].startAt, 545)
    XCTAssertEqual(r.trips[1].drivingAt, 560)
    XCTAssertEqual(r.trips[1].startPoint, .seeded)
    XCTAssertEqual(r.trips[1].startPointDistanceMeters, 28)
    XCTAssertEqual(r.trips[1].park?.confidence, "high")
    XCTAssertEqual(r.trips[1].status, "confirmed")
    XCTAssertTrue(r.text().contains("Kısa durak: yolculuk bölündü, #2 başladı (başlangıcı 09:05)"), r.text())
    try assertNoCoordinates(r, from: records("synthetic_fuel_stop_4min_split.jsonl"))
  }

  /// Bus without car link: uncertain trip, LOW "Olası park".
  func testBusIsUncertainWithLowPark() throws {
    let r = try report("synthetic_bus_no_carlink.jsonl")
    XCTAssertEqual(r.trips.count, 1)
    XCTAssertEqual(r.trips[0].status, "uncertain")
    XCTAssertEqual(r.trips[0].park?.confidence, "low")
    XCTAssertTrue(r.text().contains("bitti: belirsiz"), r.text())
    try assertNoCoordinates(r, from: records("synthetic_bus_no_carlink.jsonl"))
  }

  /// Phone left in the car: Karar B timeout, LOW park at the stop point, no walking; the trip
  /// ends at the last movement (09:58) although the timeout noticed it 15 min later.
  func testPhoneLeftInCarTimeoutPark() throws {
    let r = try report("synthetic_phone_left_in_car.jsonl")
    XCTAssertEqual(r.trips.count, 1)
    let trip = r.trips[0]
    XCTAssertEqual(trip.status, "confirmed")
    XCTAssertEqual(trip.endedAt, 598)
    XCTAssertEqual(trip.park?.confidence, "low")
    XCTAssertNil(trip.park?.walkingStartAt)
    XCTAssertTrue(r.text().contains("yürüme yok (zaman aşımı)"), r.text())
    try assertNoCoordinates(r, from: records("synthetic_phone_left_in_car.jsonl"))
  }

  // MARK: Start point

  /// A fix `north` metres north of the normal drive's park (41.0, -40.0).
  func fix(north: Double, at s: TimeInterval, speed: Double = 10, accuracy: Double = 8) -> LocationSample {
    LocationSample(latitude: 41.0 + north / Self.metresPerDegreeLat, longitude: -40.0,
                   accuracy: accuracy, speed: speed, timestamp: at(s))
  }

  /// Normal drive (high park), then the next drive from it: confirming fix 600 m away.
  func testSecondTripFromTheParkIsSeeded() throws {
    let next = [
      TraceRecord(time: at(2_000), event: .wake(.geofenceExit)),
      TraceRecord(time: at(2_030), event: .location(fix(north: 600, at: 2_030))),
    ]
    let all = try records("synthetic_normal_drive.jsonl") + next
    let r = TraceReport.analyze(all)
    XCTAssertEqual(r.trips.count, 2)
    XCTAssertEqual(r.trips[1].startPoint, .seeded)
    XCTAssertEqual(r.trips[1].startPointDistanceMeters, 600)
    XCTAssertEqual(r.trips[1].status, nil, "still open at the end of the trace")
    XCTAssertTrue(r.text().contains("Başlangıç noktası eklendi: yüksek güvenli park → doğrulayan konum 600 m"), r.text())
    try assertNoCoordinates(r, from: all)
  }

  /// Deferred start point through a false stop (review follow-up of "Başlangıç noktası"):
  /// poor confirming fix, false walking report, the good fast fix bringing the trip back decides.
  func testDeferredStartPointThroughAFalseStop() throws {
    let next = [
      TraceRecord(time: at(2_000), event: .wake(.geofenceExit)),
      TraceRecord(time: at(2_001), event: .carLink(connected: true)),
      TraceRecord(time: at(2_030), event: .location(fix(north: 500, at: 2_030, accuracy: 150))),
      TraceRecord(time: at(2_040), event: .motion(.walking, startedAt: nil)),
      TraceRecord(time: at(2_060), event: .location(fix(north: 800, at: 2_060, accuracy: 10))),
    ]
    let all = try records("synthetic_normal_drive.jsonl") + next
    let r = TraceReport.analyze(all)
    XCTAssertEqual(r.trips.count, 2)
    XCTAssertEqual(r.trips[1].startPoint, .seededDeferred)
    XCTAssertEqual(r.trips[1].startPointDistanceMeters, 800)
    let text = r.text()
    XCTAssertTrue(text.contains("Başlangıç noktası bekliyor: doğrulayan konumun doğruluğu ±150 m (sınır 100 m)"), text)
    XCTAssertTrue(text.contains("MAYBE_PARKED → DRIVING (location: hız 10.0 m/s, ±10 m)"), text)
    XCTAssertTrue(text.contains("Başlangıç noktası eklendi (ertelenmiş karar); park → karar veren konum 800 m"), text)
    try assertNoCoordinates(r, from: all)
  }

  /// No usable fix within 2 min: dropped.
  func testExpiredStartPoint() throws {
    let next = [
      TraceRecord(time: at(2_000), event: .wake(.geofenceExit)),
      TraceRecord(time: at(2_030), event: .location(fix(north: 500, at: 2_030, accuracy: 150))),
      TraceRecord(time: at(2_200), event: .location(fix(north: 2_000, at: 2_200, accuracy: 10))),
    ]
    let r = TraceReport.analyze(try records("synthetic_normal_drive.jsonl") + next)
    XCTAssertEqual(r.trips[1].startPoint, .expired)
    XCTAssertTrue(r.text().contains("Başlangıç noktası: yok, süre doldu"), r.text())
  }

  /// A park at (41.0, -40.0) to start the replay from (`analyze(from:)`).
  func parked(_ confidence: Confidence) -> DetectionState {
    let location = LocationSample(latitude: 41.0, longitude: -40.0, accuracy: 5, speed: 0, timestamp: at(-3_600))
    return .parked(ParkPoint(location: location, confidence: confidence, parkedAt: at(-3_600)))
  }

  /// Deferred negative decision: low park, warm-up fix (±150 m) confirms 400 m away, the first
  /// good fix is 1.4 km from the park (> 1 km for a low park): no start point.
  func testDeferredStartPointTooFar() {
    let records = [
      TraceRecord(time: at(100), event: .wake(.geofenceExit)),
      TraceRecord(time: at(130), event: .location(fix(north: 400, at: 130, accuracy: 150))),
      TraceRecord(time: at(150), event: .location(fix(north: 1_400, at: 150, accuracy: 10))),
    ]
    let r = TraceReport.analyze(records, from: parked(.low))
    XCTAssertEqual(r.trips.count, 1)
    XCTAssertEqual(r.trips[0].startPoint, .tooFar)
    XCTAssertEqual(r.trips[0].startPointDistanceMeters, 1_400)
    let text = r.text()
    XCTAssertTrue(text.contains("Başlangıç noktası bekliyor: doğrulayan konumun doğruluğu ±150 m (sınır 100 m)"), text)
    XCTAssertTrue(text.contains("Başlangıç noktası yok (ertelenmiş karar): park konuma 1400 m (sınır 1000 m)"), text)
    XCTAssertTrue(text.contains("  Başlangıç noktası: yok, park uzak (park → konum 1400 m)"), text)
    XCTAssertFalse(text.contains("eklendi"), text)
  }

  /// The 2 min window ends while the trip is in MAYBE_PARKED (false walking report at a light,
  /// car link connected); the fix that brings it back to DRIVING after the window drops it.
  func testPendingStartPointExpiresDuringMaybeParked() {
    let records = [
      TraceRecord(time: at(100), event: .wake(.geofenceExit)),
      TraceRecord(time: at(101), event: .carLink(connected: true)),
      TraceRecord(time: at(130), event: .location(fix(north: 500, at: 130, accuracy: 150))), // pending until 250
      TraceRecord(time: at(140), event: .motion(.walking, startedAt: nil)),                  // → MAYBE_PARKED
      TraceRecord(time: at(270), event: .location(fix(north: 800, at: 270, accuracy: 10))),  // → DRIVING, too late
    ]
    let r = TraceReport.analyze(records, from: parked(.high))
    XCTAssertEqual(r.header.finalState, "DRIVING")
    XCTAssertEqual(r.trips.count, 1)
    XCTAssertEqual(r.trips[0].startPoint, .expired)
    let text = r.text()
    XCTAssertTrue(text.contains("MAYBE_PARKED → DRIVING (location: hız 10.0 m/s, ±10 m)"), text)
    XCTAssertTrue(text.contains("Başlangıç noktası düştü: 120 sn (02:00) içinde yeterince doğru konum gelmedi"), text)
    XCTAssertTrue(text.contains("  Başlangıç noktası: yok, süre doldu"), text)
  }

  /// The trip ends with a park while the start point is still pending (within the window):
  /// reported as "not decided". Car link dropped, walked 60 m from the (poor) candidate → LOW
  /// park (the candidate is not a good standstill fix).
  func testTripEndingWhilePendingIsNotDecided() {
    let records = [
      TraceRecord(time: at(100), event: .wake(.geofenceExit)),
      TraceRecord(time: at(101), event: .carLink(connected: true)),
      TraceRecord(time: at(130), event: .location(fix(north: 500, at: 130, accuracy: 150))), // pending until 250
      TraceRecord(time: at(135), event: .carLink(connected: false)),
      TraceRecord(time: at(140), event: .motion(.walking, startedAt: nil)),
      TraceRecord(time: at(160), event: .location(fix(north: 560, at: 160, speed: 1.2, accuracy: 10))),
    ]
    let r = TraceReport.analyze(records, from: parked(.high))
    XCTAssertEqual(r.header.finalState, "PARKED")
    XCTAssertEqual(r.trips.count, 1)
    let trip = r.trips[0]
    XCTAssertEqual(trip.status, "confirmed")
    XCTAssertEqual(trip.park?.confidence, "low")
    XCTAssertEqual(trip.startPoint, .notDecided)
    XCTAssertTrue(r.text().contains("  Başlangıç noktası: yok, karar verilmeden bitti"), r.text())
  }

  // MARK: Restore

  /// Open trip restored at launch (fresh DRIVING, no car link), then Karar B ends it: the trip
  /// is reported as restored, with its start before the trace and the end at the stop time.
  func testRestoredTripThenEndTrip() {
    let stop = fix(north: 0, at: -60, speed: 0, accuracy: 5)
    let trip = Trip(startedAt: at(-300), hadCarLink: false, buffer: [stop], lastMovingAt: at(-60),
                    lastStopFix: stop, lastApproachFix: stop)
    let records = [
      TraceRecord(time: t0, restore: PersistedDetectionState(state: .driving(trip), savedAt: at(-10), tripID: 7)),
      TraceRecord(time: at(900), event: .tick), // 960 s without movement, no car link
    ]
    let r = TraceReport.analyze(records)
    XCTAssertEqual(r.header.finalState, "IDLE")
    XCTAssertEqual(r.trips.count, 1)
    let restored = r.trips[0]
    XCTAssertEqual(restored.origin, "restore")
    XCTAssertEqual(restored.startAt, -300)
    XCTAssertEqual(restored.startPoint, .restored)
    XCTAssertEqual(restored.status, "uncertain")
    XCTAssertEqual(restored.endedAt, -60, "trip end = when the car stopped")
    XCTAssertEqual(restored.endDetectedAt, 900)
    XCTAssertNil(restored.park, "no car link: timeout writes no park")
    let text = r.text()
    XCTAssertTrue(text.contains("Uygulama yeniden başladı, geri yüklenen durum: DRIVING"), text)
    XCTAssertTrue(text.contains("Yolculuk #1 geri yüklendi (başlangıcı -05:00)"), text)
    XCTAssertTrue(text.contains("Yolculuk #1 bitti: belirsiz, bitişi -01:00"), text)
    XCTAssertTrue(text.contains("Yolculuk #1 (geri yüklendi)"), text)
  }

  /// A stale DRIVING restore closes the trip in the restore itself (no open trip seen).
  func testStaleRestoreClosesATripNeverSeenOpen() {
    let trip = Trip(startedAt: at(-7_200), hadCarLink: false, buffer: [fix(north: 0, at: -3_700)])
    let records = [TraceRecord(time: t0, restore: PersistedDetectionState(state: .driving(trip), savedAt: at(-3_600)))]
    let r = TraceReport.analyze(records)
    XCTAssertEqual(r.trips.count, 1)
    XCTAssertEqual(r.trips[0].origin, "restore")
    XCTAssertEqual(r.trips[0].startAt, -7_200)
    XCTAssertEqual(r.trips[0].status, "uncertain")
    XCTAssertEqual(r.trips[0].endedAt, -3_600, "stale restore: uncertain at the save time")
  }

  /// `restoreResting.state` is free text in the file: only IDLE / PARKED are echoed.
  func testRestoreRestingNameIsNotEchoed() throws {
    let lines = """
      {"restoreResting":{"savedAt":1800000000,"state":"PARKED"},"t":1800000000}
      {"restoreResting":{"savedAt":1800000000,"state":"Home 41.0123"},"t":1800000010}
      """
    let text = try TraceReport.analyze(jsonLines: Data(lines.utf8)).text()
    XCTAssertTrue(text.contains("00:00  Uygulama yeniden başladı, geri yüklenen durum: PARKED"), text)
    XCTAssertTrue(text.contains("00:10  Uygulama yeniden başladı, geri yüklenen durum: ?"), text)
    XCTAssertFalse(text.contains("Home"), text)
  }

  // MARK: Car link (route records) and privacy

  func testRouteRecordsShowPortTypesOnly() throws {
    let port = AudioRouteTrace.Port(type: "BluetoothA2DPOutput", output: true, uid: "AA:BB:CC:DD:EE:FF-tacl",
                                    name: "Test Car Kit", knownCar: true)
    let records = [
      TraceRecord(time: t0, route: AudioRouteTrace(reason: .gpsStart, ports: [AudioRouteTrace.Port(type: "Speaker", output: true)],
                                                   carLink: false, knownCarConnected: false)),
      TraceRecord(time: at(5), route: AudioRouteTrace(reason: .change, ports: [port], carLink: true, knownCarConnected: true)),
      TraceRecord(time: at(6), route: AudioRouteTrace(reason: .change, ports: [port], carLink: true, knownCarConnected: true)),
    ]
    let r = TraceReport.analyze(records)
    let text = r.text()
    XCTAssertTrue(text.contains("00:00  Ses yolu (gpsStart): araç bağlantısı yok; çıkış: Speaker"), text)
    XCTAssertTrue(text.contains("00:05  Ses yolu (change): araç bağlantısı var, kayıtlı araç cihazı bağlı; çıkış: BluetoothA2DPOutput"), text)
    XCTAssertEqual(r.timeline.filter { $0.kind == "route" }.count, 2, "unchanged route not repeated")
    let json = String(decoding: try r.jsonData(), as: UTF8.self)
    for output in [text, json] {
      XCTAssertFalse(output.contains("Test Car Kit"))
      XCTAssertFalse(output.contains("AA:BB"))
      XCTAssertFalse(output.contains("tacl"))
    }
  }

  func testJSONRoundTrips() throws {
    let r = try report("synthetic_fuel_stop_4min_split.jsonl")
    let decoded = try JSONDecoder().decode(TraceReport.self, from: r.jsonData())
    XCTAssertEqual(decoded, r)
  }

  func testEmptyTrace() {
    let r = TraceReport.analyze([])
    XCTAssertEqual(r.header.recordCount, 0)
    XCTAssertEqual(r.trips, [])
    XCTAssertTrue(r.text().contains("Özet: 0 yolculuk"))
  }

  func testDecodeErrorCarriesTheLineNumberOnly() {
    let data = Data("{\"event\":{\"type\":\"tick\"},\"t\":1800000000}\nnot json 41.0123\n".utf8)
    XCTAssertThrowsError(try TraceReport.analyze(jsonLines: data)) { error in
      XCTAssertEqual(error as? TraceFormatError, .invalidLine(2, "not a valid trace record"))
    }
  }

  // MARK: Helpers

  /// Neither the text nor the JSON contains a coordinate key or any recorded coordinate, nor
  /// any number with three or more decimals (coordinates always have them, report numbers never).
  func assertNoCoordinates(_ r: TraceReport, from records: [TraceRecord], file: StaticString = #filePath, line: UInt = #line) throws {
    let outputs = [r.text(), String(decoding: try r.jsonData(), as: UTF8.self)]
    var coordinates: [String] = []
    for record in records {
      if case let .location(s)? = record.event { coordinates += ["\(s.latitude)", "\(s.longitude)"] }
    }
    for output in outputs {
      XCTAssertFalse(output.lowercased().contains("latitude"), file: file, line: line)
      XCTAssertFalse(output.lowercased().contains("longitude"), file: file, line: line)
      for c in Set(coordinates) where output.contains(c) {
        XCTFail("coordinate \(c) in the report", file: file, line: line)
      }
      XCTAssertFalse(Self.hasLongDecimal(output), "number with 3+ decimals", file: file, line: line)
    }
  }

  static func hasLongDecimal(_ s: String) -> Bool {
    let chars = Array(s)
    var i = 0
    while i < chars.count {
      if chars[i].isASCII, chars[i].isNumber, i + 1 < chars.count, chars[i + 1] == "." {
        var j = i + 2
        while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
        if j - (i + 2) >= 3 { return true }
        i = j
      } else {
        i += 1
      }
    }
    return false
  }
}
