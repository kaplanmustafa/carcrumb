import AVFoundation
import Foundation
import os

/// "Araç sesini dene" (docs/DECISIONS.md "CarPlay denemesi", 21 Dec 2026). In the field a
/// wireless CarPlay adapter with navigation and audio running showed only the speaker in
/// `currentRoute` while our app had no active audio session. This probe answers whether the
/// car shows up once we hold a session ourselves:
/// - `current`: `currentRoute` outputs as they are (no session change),
/// - `ambient`: outputs while a short `.ambient` + `.mixWithOthers` session is active (mixes
///   with other audio, never interrupts it); nil when activation failed,
/// - `inputs`: `availableInputs` under the current category (no switch to a record category,
///   so no microphone permission prompt); nil when iOS returns nil.
/// Afterwards the session is deactivated (`.notifyOthersOnDeactivation`) and the previous
/// category / mode / options are restored.
///
/// Only port KINDS are returned (`kind(of:)`): never port names or uids, nothing is logged
/// besides whether the ambient step worked.
///
/// Threading: blocking AVAudioSession calls; run it on a background queue (the engine uses
/// its own serial probe queue, never main and never the detection queue). The car link sensor
/// is paused around it by the caller so the temporary route never reaches the reducer.
enum CarAudioProbe {
  struct Result: Equatable, Sendable {
    var current: [String]
    var ambient: [String]?
    var inputs: [String]?
  }

  private static let log = os.Logger(subsystem: "app.carcrumb", category: "carAudioProbe")

  static func run() -> Result {
    let session = AVAudioSession.sharedInstance()
    let current = session.currentRoute.outputs.map { kind(of: $0.portType) }
    let inputs = session.availableInputs?.map { kind(of: $0.portType) }

    let previousCategory = session.category
    let previousMode = session.mode
    let previousOptions = session.categoryOptions
    var ambient: [String]?
    do {
      try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      ambient = session.currentRoute.outputs.map { kind(of: $0.portType) }
      do {
        try session.setActive(false, options: .notifyOthersOnDeactivation)
      } catch {
        log.error("probe: deactivation failed")
      }
    } catch {
      ambient = nil
      log.info("probe: ambient session not activated")
    }
    do {
      try session.setCategory(previousCategory, mode: previousMode, options: previousOptions)
    } catch {
      log.error("probe: category restore failed")
    }
    return Result(current: current, ambient: ambient, inputs: inputs)
  }

  /// Port kind for the bridge. Keep in sync with `AudioPortKind` (src/CarCrumbDetection.types.ts).
  static func kind(of port: AVAudioSession.Port) -> String {
    switch port {
    case .carAudio: return "carPlay"
    case .bluetoothA2DP: return "bluetoothA2DP"
    case .bluetoothHFP: return "bluetoothHFP"
    case .bluetoothLE: return "bluetoothLE"
    case .builtInSpeaker: return "speaker"
    case .builtInReceiver: return "receiver"
    case .headphones, .headsetMic: return "headphones"
    case .usbAudio: return "usb"
    case .airPlay: return "airPlay"
    case .HDMI: return "hdmi"
    default: return "other"
    }
  }
}
