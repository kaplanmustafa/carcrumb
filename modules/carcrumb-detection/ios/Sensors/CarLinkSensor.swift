import AVFoundation
import Foundation

/// Car link from the audio route (`CarLinkRule`, docs/DECISIONS.md "Araç sinyali" and "Araç
/// Bluetooth'u"): connected = an output of type `.carAudio` (CarPlay / car head unit) OR any
/// route port (outputs and inputs) whose device id is an accepted car device (the user
/// answered "Evet" to "Bu senin araban mı?").
///
/// Threading: `routeChangeNotification` is posted on an AVAudioSession-internal thread; we
/// observe it with `queue: nil` (delivered on that posting thread) and only read
/// `currentRoute` and enqueue to the engine. `start()` is called on main at launch.
/// `setAcceptedDevices` is called on the engine queue. All state is behind `lock`.
///
/// We never activate or configure the audio session (no `setActive`, no category change):
/// reading `currentRoute` and receiving route-change notifications does not need it, and
/// touching the session would interrupt the user's music. The one exception is the user-run
/// `CarAudioProbe` (a mixing ambient session for a moment); the engine pauses this sensor
/// around it (`pause` / `resume`) so the temporary route never becomes a car link event.
///
/// Privacy: port uids and names are personal identifiers; nothing here logs them.
final class CarLinkSensor: @unchecked Sendable {
  /// Sent only when the connected value changes (and once at start). The engine additionally
  /// re-reads the level with `refresh()` after a wake / GPS start (edge-only is not enough).
  var onEvent: (@Sendable (DetectionEvent) -> Void)?
  /// Every route-change notification with the new snapshot (also when the level did not
  /// change), for the per-trip Bluetooth record and the sensor trace. Only enqueues.
  var onRouteChange: (@Sendable (AudioRouteSnapshot) -> Void)?

  private var observer: NSObjectProtocol?
  private let lock = NSLock()
  private var lastConnected: Bool?
  private var acceptedDeviceIDs: Set<String> = []
  private(set) var lastSnapshot: AudioRouteSnapshot?
  /// While true (CarAudioProbe running), route changes are ignored and `refresh` returns the
  /// last snapshot taken before the pause.
  private var paused = false

  /// Ignore route changes until `resume` (the probe changes the session on purpose).
  func pause() {
    lock.lock(); defer { lock.unlock() }
    paused = true
  }

  /// Re-reads the route once: a real change during the pause is reported now.
  func resume() {
    lock.lock()
    paused = false
    lock.unlock()
    evaluate(notify: true)
  }

  func start() {
    lock.lock()
    let alreadyStarted = observer != nil
    if !alreadyStarted {
      observer = NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
      ) { [weak self] _ in
        self?.evaluate(notify: true)
      }
    }
    lock.unlock()
    if !alreadyStarted { evaluate(notify: true) }
  }

  func stop() {
    lock.lock(); defer { lock.unlock() }
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
  }

  var isConnected: Bool {
    lock.lock(); defer { lock.unlock() }
    return lastConnected ?? false
  }

  /// Latest snapshot (nil before the first read).
  var snapshot: AudioRouteSnapshot? {
    lock.lock(); defer { lock.unlock() }
    return lastSnapshot
  }

  /// Accepted car device ids (normalized, `CarLinkRule.deviceID`). Re-evaluates the current
  /// route: accepting a device that is connected right now emits `.carLink(true)` (a running
  /// trip counts it from then on); removing it emits `.carLink(false)`.
  func setAcceptedDevices(_ ids: Set<String>) {
    lock.lock()
    let changed = acceptedDeviceIDs != ids
    acceptedDeviceIDs = ids
    lock.unlock()
    if changed { evaluate(notify: false) }
  }

  /// Route-change path. The route is read and the events emitted inside the lock, so two
  /// notifications racing on different threads cannot store / emit an older route last.
  /// The callbacks only enqueue onto the engine queue and never call back into this sensor.
  private func evaluate(notify: Bool) {
    lock.lock(); defer { lock.unlock() }
    guard !paused else { return }
    let snapshot = AudioRouteSnapshot(route: AVAudioSession.sharedInstance().currentRoute, accepted: acceptedDeviceIDs)
    lastSnapshot = snapshot
    let changed = lastConnected != snapshot.connected
    lastConnected = snapshot.connected
    if notify { onRouteChange?(snapshot) }
    if changed { onEvent?(.carLink(connected: snapshot.connected)) }
  }

  /// Re-reads the route and returns it without emitting an event; the caller (engine, on its
  /// queue) feeds the level itself. Updating `lastConnected` here keeps the next route-change
  /// notification from re-sending the same value.
  func refresh() -> AudioRouteSnapshot {
    lock.lock(); defer { lock.unlock() }
    if paused, let lastSnapshot { return lastSnapshot }
    let snapshot = AudioRouteSnapshot(route: AVAudioSession.sharedInstance().currentRoute, accepted: acceptedDeviceIDs)
    lastSnapshot = snapshot
    lastConnected = snapshot.connected
    return snapshot
  }
}

/// What the route tells us, evaluated with `CarLinkRule` against the accepted devices at the
/// time of the read. Contains device ids / names: never log it.
struct AudioRouteSnapshot: Equatable, Sendable {
  /// Outputs first, then inputs, in route order.
  var ports: [AudioPort]
  var acceptedDeviceIDs: Set<String>

  /// The car link level the reducer gets.
  var connected: Bool { CarLinkRule.isConnected(ports, acceptedDeviceIDs: acceptedDeviceIDs) }
  var knownCarConnected: Bool { CarLinkRule.knownCarConnected(ports, acceptedDeviceIDs: acceptedDeviceIDs) }
  var routeKind: AudioRouteKind { CarLinkRule.routeKind(ports) }
  /// Bluetooth audio devices (A2DP / HFP / LE) in the route, normalized ids.
  var bluetoothDevices: [BluetoothAudioDevice] { CarLinkRule.bluetoothDevices(ports) }

  func trace(_ reason: AudioRouteTrace.Reason) -> AudioRouteTrace {
    AudioRouteTrace(reason: reason, ports: ports, acceptedDeviceIDs: acceptedDeviceIDs)
  }

  init(ports: [AudioPort], acceptedDeviceIDs: Set<String>) {
    self.ports = ports
    self.acceptedDeviceIDs = acceptedDeviceIDs
  }

  init(route: AVAudioSessionRouteDescription, accepted: Set<String>) {
    let outputs = route.outputs.map { Self.port($0, isOutput: true) }
    let inputs = (route.inputs).map { Self.port($0, isOutput: false) }
    self.init(ports: outputs + inputs, acceptedDeviceIDs: accepted)
  }

  /// Known types are mapped to `CarLinkRule`'s constants explicitly (enum cases, not raw
  /// strings), so the pure rule matches whatever the SDK's raw values are.
  private static func port(_ p: AVAudioSessionPortDescription, isOutput: Bool) -> AudioPort {
    let type: String
    switch p.portType {
    case .carAudio: type = CarLinkRule.carAudioType
    case .bluetoothA2DP: type = CarLinkRule.bluetoothA2DPType
    case .bluetoothHFP: type = CarLinkRule.bluetoothHFPType
    case .bluetoothLE: type = CarLinkRule.bluetoothLEType
    case .builtInSpeaker: type = CarLinkRule.speakerType
    case .builtInReceiver: type = CarLinkRule.receiverType
    default: type = p.portType.rawValue
    }
    return AudioPort(type: type, uid: p.uid, name: p.portName, isOutput: isOutput)
  }
}
