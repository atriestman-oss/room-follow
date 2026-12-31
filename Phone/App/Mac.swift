import Network
import SwiftUI

/// The fast-moving part, so that only the meters redraw.
@Observable final class Meter {
  var bands = [Float](repeating: 0, count: 56)
  var me: Float = 0
  var claude: Float = 0

  /// 56 bars, then my loudness and Claude's, then the pitch, which nothing here shows.
  func read(_ data: Data) {
    guard data.count == 60 else { return }
    let bytes = [UInt8](data)
    bands = bytes[0..<56].map { Float($0) / 255 }
    me = Float(bytes[56]) / 255
    claude = Float(bytes[57]) / 255
  }
}

/// Sends the microphone's sound. What can't go out right away is dropped: it must never pile up behind a weak signal.
private final class Outbox: @unchecked Sendable {
  private let connection: NWConnection, lock = NSLock()
  /// Bytes on their way.
  private var queued = 0
  init(_ connection: NWConnection) { self.connection = connection }

  func send(_ sound: Data) {
    let packet = Wire.pack(.micSound, sound)
    let fits = lock.withLock {
      guard queued < 24000 else { return false }
      queued += packet.count
      return true
    }
    guard fits else { return }
    connection.send(
      content: packet,
      completion: .contentProcessed { _ in self.lock.withLock { self.queued -= packet.count } })
  }
}

/// The connection to Room Follow on the Mac.
@MainActor @Observable final class Mac {
  enum Phase { case unpaired, looking, connected }
  private(set) var phase = Phase.unpaired
  private(set) var state = MacState()
  let meter = Meter()
  /// Where this iPhone plays right now.
  private(set) var speaker = ""
  /// Something is wrong with this iPhone's own sound.
  private(set) var soundProblem = ""
  /// It has been looking for the Mac for a while now.
  private(set) var needsHelp = false
  /// A code for a different Mac than the one it is connected to.
  var newPairing: Pairing?

  @ObservationIgnored private var pairing = Pairing.load()
  @ObservationIgnored private var connection: NWConnection?
  @ObservationIgnored private var retry: Task<Void, Never>?
  @ObservationIgnored private var help: Task<Void, Never>?
  @ObservationIgnored private var tries = 0
  @ObservationIgnored private var isOpen = true
  @ObservationIgnored private let queue = DispatchQueue(label: "mac", qos: .userInteractive)
  @ObservationIgnored private let sound = Sound()

  init() {
    sound.onProblem = { [weak self] in self?.soundProblem = $0 }
    sound.onRoute = { [weak self] in self?.tellRoute() }
    if pairing != nil { connect() }
  }

  // MARK: Pairing

  func open(_ link: URL) {
    guard let new = Pairing(link) else { return }
    if pairing == nil || pairing == new { pair(new) } else { newPairing = new }
  }
  func pair(_ new: Pairing) {
    new.save()
    pairing = new
    newPairing = nil
    UserDefaults.standard.removeObject(forKey: "address")
    connect()
  }
  func forget() {
    Pairing.forget()
    pairing = nil
    drop()
    sound.set(Sound.Job())
    state = MacState()
    phase = .unpaired
  }

  // MARK: Connecting

  func sceneChanged(to scene: ScenePhase) {
    isOpen = scene != .background
    sound.isInFront = scene == .active
    tell("open", isOpen)
    if phase == .connected { setSound() }
    if scene == .active {
      phase == .looking ? connect() : sound.wake()
    } else if !isOpen {
      sleepIfIdle()
    }
  }
  /// Without a call it only listens while somebody has the app in front of them, and sees that it does.
  private func setSound() {
    let isListening = state.listen && !state.paused && (isOpen || state.ready)
    sound.set(Sound.Job(plays: state.play, intoRoom: state.carry, listens: isListening, staysReady: state.ready))
  }
  /// In the background iOS only lets it live while it plays or listens. With nothing to do it may as well let go.
  private func sleepIfIdle() { if !isOpen, !sound.isBusy, phase == .connected { drop() } }

  private func drop() {
    retry?.cancel()
    let old = connection
    connection = nil
    old?.cancel()
    sound.send = nil
    if pairing != nil, phase != .looking { look() }
  }
  /// Speaker and microphone stay on for a minute without the Mac, though nothing is sent. In the background iOS
  /// wouldn't let them start again, and a short gap in the Wi-Fi would be the end of it.
  private func look() {
    phase = .looking
    help?.cancel()
    help = Task {
      try? await Task.sleep(for: .seconds(7))
      guard !Task.isCancelled else { return }
      needsHelp = true
      try? await Task.sleep(for: .seconds(53))
      if !Task.isCancelled { sound.set(Sound.Job()) }
    }
  }

  private func connect() {
    guard let pairing, let port = NWEndpoint.Port(rawValue: pairing.port) else { return }
    drop()
    // A Mac's name doesn't always work, with a VPN for example. Its last address may.
    let address = UserDefaults.standard.string(forKey: "address") ?? ""
    let host = tries % 2 == 1 && !address.isEmpty ? address : pairing.host
    tries += 1
    let new = NWConnection(host: .init(host), port: port, using: Wire.secure(key: pairing.key))
    connection = new
    new.stateUpdateHandler = { [weak self] change in
      Task { @MainActor in
        guard let self, self.connection === new else { return }
        switch change {
        case .ready: self.connected(new)
        case .failed: self.tryAgain(in: 1)
        default: break
        }
      }
    }
    let sound = sound, meter = meter
    Wire.read(
      new,
      { [weak self] kind, data in
        switch kind {
        case .claudeSound: sound.arrived(data)
        case .meter: DispatchQueue.main.async { meter.read(data) }
        case .state:
          guard let state = MacState(data) else { return }
          Task { @MainActor in if let self, self.connection === new { self.took(state) } }
        default: break
        }
      },
      ended: { [weak self] in
        Task { @MainActor in if let self, self.connection === new { self.tryAgain(in: 1) } }
      })
    new.start(queue: queue)
    retry = Task {
      try? await Task.sleep(for: .seconds(6))
      if !Task.isCancelled, phase != .connected { connect() }
    }
  }
  private func connected(_ connection: NWConnection) {
    sound.send = Outbox(connection).send
    retry?.cancel()
    help?.cancel()
    tries -= 1  // this way works, so start with it next time
    phase = .connected
    needsHelp = false
    var hello = ["speaker": "1", "open": isOpen ? "1" : "0"]
    // Tells this iPhone from another one that uses the same Mac. A new iPhone doesn't take it over from the old one.
    hello["id"] = UIDevice.current.identifierForVendor?.uuidString
    tell(hello)
    tellRoute()
  }
  private func tryAgain(in seconds: Double) {
    drop()
    guard isOpen || sound.isBusy else { return }
    retry = Task {
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { connect() }
    }
  }

  // MARK: Talking to it

  private func took(_ new: MacState) {
    var new = new
    // A finger on a slider wins.
    let now = Date()
    if now < held["volume"] ?? .distantPast { new.volume = state.volume }
    if now < held["gain"] ?? .distantPast { new.gain = state.gain }
    if now < held["gate"] ?? .distantPast { new.gate = state.gate }
    if new != state { state = new }
    if !new.address.isEmpty { UserDefaults.standard.set(new.address, forKey: "address") }
    setSound()
    sleepIfIdle()
  }
  private func tellRoute() {
    let bluetooth = Sound.bluetoothSpeaker
    speaker = Sound.speakerName
    tell(["route": bluetooth?.name ?? "", "routeID": bluetooth?.id ?? ""])
  }
  func tell(_ command: [String: String]) {
    guard phase == .connected, let data = try? JSONSerialization.data(withJSONObject: command) else { return }
    connection?.send(content: Wire.pack(.command, data), completion: .idempotent)
  }
  func tell(_ key: String, _ yes: Bool) { tell([key: yes ? "1" : "0"]) }

  @ObservationIgnored private var held: [String: Date] = [:]
  @ObservationIgnored private var sent: [String: Date] = [:]
  @ObservationIgnored private var later: [String: Task<Void, Never>] = [:]

  /// For sliders: at most 15 messages a second, and always the final value.
  func slide(_ key: String, to value: Int) {
    held[key] = Date().addingTimeInterval(0.8)
    switch key {
    case "volume": state.volume = value
    case "gate": state.gate = value
    default: state.gain = value
    }
    later[key]?.cancel()
    let wait = 0.066 - Date().timeIntervalSince(sent[key] ?? .distantPast)
    later[key] = Task {
      if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
      guard !Task.isCancelled else { return }
      sent[key] = Date()
      tell([key: "\(value)"])
    }
  }
}
