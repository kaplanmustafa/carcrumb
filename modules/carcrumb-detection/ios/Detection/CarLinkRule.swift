import Foundation

// Car link definition from the audio route (docs/DECISIONS.md "Araç sinyali" and "Araç
// Bluetooth'u", 20 Dec 2026). Pure: no AVFoundation here, so the rule is tested with
// `swift test`. `Sensors/CarLinkSensor.swift` converts `AVAudioSession.currentRoute` into
// `AudioPort`s using the canonical type names below.
//
// Privacy: `uid` and `name` identify a personal device. They stay on the device (SQLite, sensor
// trace) and are never logged (os_log) or sent over the network.

/// One port of the current audio route.
public struct AudioPort: Equatable, Sendable {
  /// Canonical port type (`CarLinkRule.carAudioType`, `bluetoothA2DPType`, …) or, for other
  /// ports, `AVAudioSession.Port.rawValue`.
  public var type: String
  /// `AVAudioPortDescription.uid` as reported (not normalized).
  public var uid: String
  /// `AVAudioPortDescription.portName` (user-visible device name).
  public var name: String
  /// true: route output, false: route input.
  public var isOutput: Bool

  public init(type: String, uid: String, name: String, isOutput: Bool) {
    self.type = type
    self.uid = uid
    self.name = name
    self.isOutput = isOutput
  }

  public var isBluetooth: Bool { CarLinkRule.bluetoothTypes.contains(type) }
}

/// Current main output, for the diagnostics screen (CarPlay / Bluetooth / hoparlör).
public enum AudioRouteKind: String, Sendable {
  case carPlay, bluetooth, speaker, other
}

/// A Bluetooth audio device seen in the route: normalized id + name.
public struct BluetoothAudioDevice: Equatable, Hashable, Sendable {
  /// `CarLinkRule.deviceID(fromPortUID:)` of the port uid.
  public var uid: String
  public var name: String

  public init(uid: String, name: String) {
    self.uid = uid
    self.name = name
  }
}

public enum CarLinkRule {
  // Same strings as `AVAudioSession.Port` raw values; the sensor maps the enum cases to these
  // constants explicitly, so the rule never depends on a raw value changing.
  public static let carAudioType = "CarAudio"
  public static let bluetoothA2DPType = "BluetoothA2DPOutput"
  public static let bluetoothHFPType = "BluetoothHFP"
  public static let bluetoothLEType = "BluetoothLE"
  public static let speakerType = "Speaker"
  public static let receiverType = "Receiver"

  public static let bluetoothTypes: Set<String> = [bluetoothA2DPType, bluetoothHFPType, bluetoothLEType]

  /// Car link connected: an output of type CarAudio (CarPlay / car head unit), or any port
  /// (output or input) whose device id is an accepted car device ("Bu senin araban mı?" →
  /// Evet). An accepted device counts exactly like `.carAudio`.
  public static func isConnected(_ ports: [AudioPort], acceptedDeviceIDs: Set<String>) -> Bool {
    ports.contains { $0.isOutput && $0.type == carAudioType } || knownCarConnected(ports, acceptedDeviceIDs: acceptedDeviceIDs)
  }

  /// An accepted car device is in the route (any port, output or input).
  public static func knownCarConnected(_ ports: [AudioPort], acceptedDeviceIDs: Set<String>) -> Bool {
    guard !acceptedDeviceIDs.isEmpty else { return false }
    return ports.contains { acceptedDeviceIDs.contains(deviceID(fromPortUID: $0.uid)) }
  }

  /// CarPlay if any output is CarAudio; otherwise the type of the first output.
  public static func routeKind(_ ports: [AudioPort]) -> AudioRouteKind {
    let outputs = ports.filter(\.isOutput)
    if outputs.contains(where: { $0.type == carAudioType }) { return .carPlay }
    guard let main = outputs.first else { return .other }
    if main.isBluetooth { return .bluetooth }
    if main.type == speakerType || main.type == receiverType { return .speaker }
    return .other
  }

  /// Bluetooth audio devices (A2DP / HFP / LE) in the route, outputs and inputs, one entry per
  /// device id (first name wins), in route order. Ports with an empty id are skipped.
  public static func bluetoothDevices(_ ports: [AudioPort]) -> [BluetoothAudioDevice] {
    var seen = Set<String>()
    var devices: [BluetoothAudioDevice] = []
    for port in ports where port.isBluetooth {
      let id = deviceID(fromPortUID: port.uid)
      guard !id.isEmpty, seen.insert(id).inserted else { continue }
      devices.append(BluetoothAudioDevice(uid: id, name: port.name))
    }
    return devices
  }

  /// Stable device id of a port uid. iOS reports a Bluetooth port uid as the device address
  /// followed by a profile suffix (e.g. "AA:BB:CC:DD:EE:FF-tacl" for A2DP and "…-tsco" for
  /// HFP), so the same car would otherwise appear as two devices depending on the profile in
  /// use. A uid starting with a 6-byte address is reduced to that address (upper case);
  /// anything else is kept as is (trimmed).
  public static func deviceID(fromPortUID uid: String) -> String {
    let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
    let chars = Array(trimmed.utf8)
    guard chars.count >= 17 else { return trimmed }
    for i in 0..<17 {
      let c = chars[i]
      if i % 3 == 2 {
        guard c == UInt8(ascii: ":") || c == UInt8(ascii: "-") else { return trimmed }
      } else {
        let hex = (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
        guard hex else { return trimmed }
      }
    }
    // The address must end there (end of string or a separator before the suffix).
    if chars.count > 17 {
      let next = chars[17]
      guard next == UInt8(ascii: "-") || next == UInt8(ascii: "_") || next == UInt8(ascii: " ") else { return trimmed }
    }
    return String(decoding: chars[0..<17], as: UTF8.self).uppercased().replacingOccurrences(of: "-", with: ":")
  }
}
