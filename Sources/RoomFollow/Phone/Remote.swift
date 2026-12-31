import CEngine
import Foundation
import Network

/// The iPhone app's side of the Mac: an encrypted connection on the home network.
final class Remote {
  // MARK: For the app, on the main thread

  /// Everything the iPhone shows.
  var state: () -> [String: Any] = { [:] }
  /// Something was tapped on the iPhone.
  var act: ([String: String]) -> Void = { _ in }
  /// Sound from the iPhone's microphone. Not on the main thread.
  var onMic: ([Float]) -> Void = { _ in }
  /// The iPhone came, went, or was connected to another speaker.
  var onChange: () -> Void = {}
  /// An iPhone is there that can play and listen.
  private(set) var connected = false
  /// Somebody has the app in front of them.
  private(set) var isOpen = false
  /// When `connected` was true last.
  private(set) var lastSeen = -100.0
  /// The Bluetooth speaker the iPhone is connected to, if any.
  private(set) var speaker = Choice()
  /// This Mac's address at home, for when its name doesn't work. A VPN can cause that.
  private(set) var address = ""
  /// How loud the iPhone plays Claude, 0 to 1. nil while Claude is somewhere else, and then it gets no sound at all.
  var volume: Float? {
    get { lock.withLock { _volume } }
    set { lock.withLock { _volume = newValue } }
  }
  private var _volume: Float?
  private let lock = NSLock()

  /// Whoever has it can connect.
  private(set) var key = setting("key", "")
  private var listener: NWListener?, port = Wire.port
  private var anyone = false, several = false

  /// What the QR code says.
  var link: String {
    link(host: ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "") + ".local")
  }
  func link(host: String) -> String { "roomfollow://pair?h=\(host)&p=\(port)&k=\(key)" }

  init(key: String? = nil) {
    if let key { self.key = key } else if self.key.isEmpty { makeKey() }
  }
  private func makeKey() {
    key = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    keep("key", key)
  }

  func start(port: UInt16 = Wire.port) {
    self.port = port
    listener = try? NWListener(using: Wire.secure(key: key), on: NWEndpoint.Port(rawValue: port)!)
    listener?.newConnectionHandler = { [weak self] in self?.join($0) }
    listener?.stateUpdateHandler = { [weak self] state in
      guard case .failed = state else { return }
      self?.listener?.cancel()
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start(port: port) }
    }
    listener?.start(queue: queue)
  }
  func stop() {
    listener?.cancel()
    listener = nil
    queue.async {
      self.phones.forEach { $0.connection.cancel() }
      self.phones = []
      self.count()
    }
  }
  /// Disconnects every iPhone for good. Each has to scan a new code.
  func forgetEveryone() {
    stop()
    makeKey()
    start(port: port)
  }

  /// Sends the state to every iPhone that doesn't know it yet.
  func push() {
    guard anyone else { return }
    func json(_ state: [String: Any]) -> Data? {
      try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys)
    }
    let state = state()
    guard let data = json(state), let others = several ? json(Self.idle(state)) : data else { return }
    queue.async {
      for phone in self.phones where phone.ready {
        let news = phone === self.active ? data : others
        guard news != phone.knows else { continue }
        phone.knows = news
        self.send(.state, news, to: phone)
      }
    }
  }
  /// For every iPhone but the one that plays and listens. There, "This iPhone" would be the wrong one.
  private static func idle(_ state: [String: Any]) -> [String: Any] {
    let jobs: [String: Any] = ["play": false, "carry": false, "listen": false, "ready": false]
    return state.merging(jobs) { $1 }.mapValues { $0 as? String == Tile.iPhone ? "" : $0 }
  }
  func meter(_ bands: [Float], me: Float, claude: Float, pitch: Double) {
    guard anyone else { return }
    let hz = UInt16(max(0, min(2000, pitch)))
    let bytes =
      bands.map { UInt8(max(0, min(1, $0)) * 255) } + [
        UInt8(Levels.scale(me) * 255), UInt8(min(1, claude) * 255), UInt8(hz >> 8), UInt8(hz & 255),
      ]
    queue.async { for phone in self.phones where phone.ready { self.send(.meter, Data(bytes), to: phone) } }
  }

  // MARK: The connections, on their own queue

  private let queue = DispatchQueue(label: "phone", qos: .userInteractive)
  private final class Phone {
    let connection: NWConnection
    /// `sound`: it can play and listen. `isOpen`: the app is in front. `queued`: bytes on their way to it.
    var ready = false, sound = false, isOpen = false, queued = 0
    /// Which iPhone this is, and the speaker it is connected to, once it has said so. And the last state it got.
    var id: String?, speaker: Choice?, knows = Data()
    init(_ c: NWConnection) { connection = c }
    /// For one that doesn't say who it is.
    var address: String {
      if case .hostPort(let host, _) = connection.endpoint { "\(host)" } else { UUID().uuidString }
    }
  }
  /// In the order they came.
  private var phones: [Phone] = []
  /// The one iPhone that plays and listens. Two at once would be heard on top of each other. It is the first that came,
  /// until somebody chooses "This iPhone" on another one.
  private var active: Phone?

  private func join(_ c: NWConnection) {
    guard phones.count < 8 else { return c.cancel() }
    let phone = Phone(c)
    phones.append(phone)
    let gone = { [weak self] in
      c.cancel()
      if self?.leave(phone) == true { self?.count() }
    }
    c.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready:
        phone.ready = true
        self?.count()
      case .failed, .cancelled: gone()
      default: break
      }
    }
    c.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 6) { if !phone.ready { gone() } }
    Wire.read(c, { [weak self] in self?.received($0, $1, from: phone) }, ended: gone)
  }
  private func leave(_ phone: Phone) -> Bool {
    defer { phones.removeAll { $0 === phone } }
    return phones.contains { $0 === phone }
  }
  /// It is back, before anybody noticed that its last connection was gone.
  private func replaceLast(of phone: Phone) {
    for old in phones where old !== phone && old.id == phone.id {
      if old === active { active = phone }
      _ = leave(old)
      old.connection.cancel()
    }
  }
  private func received(_ kind: Wire.Kind, _ data: Data, from phone: Phone) {
    if kind == .micSound, phone === active { onMic(Wire.floats(data)) }
    guard kind == .command, let command = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
    else { return }
    if let sound = command["speaker"] {
      phone.sound = sound == "1"
      phone.id = command["id"] ?? phone.address
      replaceLast(of: phone)
      count()
    }
    if phone.sound, [command["out"], command["mic"]].contains(Tile.iPhone) {
      active = phone
      count()
    }
    if let open = command["open"] {
      phone.isOpen = open == "1"
      count()
    }
    if let name = command["route"] {
      phone.speaker = Choice(uid: command["routeID"] ?? "", name: name)
      count()
    }
    DispatchQueue.main.async {
      self.act(command)
      self.push()
    }
  }
  private func count() {
    let able = phones.filter { $0.ready && $0.sound }
    if !able.contains(where: { $0 === active }) { active = able.first }
    let anyone = phones.contains { $0.ready }, connected = active != nil, speaker = active?.speaker
    let isOpen = phones.contains { $0.ready && $0.isOpen }, several = phones.count > 1
    DispatchQueue.main.async {
      self.anyone = anyone
      self.several = several
      self.isOpen = isOpen
      if connected || self.connected { self.lastSeen = uptime() }
      self.connected = connected
      // Through a short dropout it stays the same one, and also until an iPhone that is back has said it again.
      if let speaker { self.speaker = speaker }
      if anyone { self.address = Self.addressAtHome() }
      self.onChange()
      self.push()
    }
  }
  private static func addressAtHome() -> String {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return "" }
    defer { freeifaddrs(first) }
    for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
      guard let entry = entry?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
        entry.ifa_flags & UInt32(IFF_RUNNING) != 0, String(cString: entry.ifa_name).hasPrefix("en")
      else { continue }
      var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let size = socklen_t(address.pointee.sa_len)
      if getnameinfo(address, size, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
        return String(cString: text)
      }
    }
    return ""
  }
  /// Sound that can't be sent right away is dropped: it must never pile up behind a weak signal.
  private func send(_ kind: Wire.Kind, _ data: Data, to phone: Phone) {
    guard kind == .state || phone.queued < 24000 else { return }
    let packet = Wire.pack(kind, data)
    phone.queued += packet.count
    phone.connection.send(content: packet, completion: .contentProcessed { _ in phone.queued -= packet.count })
  }

  // MARK: Claude's voice for the iPhone's own speaker

  private var pump: DispatchSourceTimer?

  /// Pulls sound from the engine every 10 ms, like any other speaker does.
  func startSpeaker(_ engine: OpaquePointer) {
    stopSpeaker()
    let began = DispatchTime.now().uptimeNanoseconds, piece = 480
    var sent = 0.0, now: Float = 0
    var sound = [Float](repeating: 0, count: piece * 2)
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
    timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
    timer.setEventHandler { [weak self] in
      let due = Double(DispatchTime.now().uptimeNanoseconds - began) * 48e-6
      if due - sent > 9600 { sent = due - Double(piece) }  // the Mac slept
      while due - sent >= Double(piece) {
        rf_other(engine, &sound, UInt32(piece))
        sent += Double(piece)
        guard let goal = self?.volume else {
          now = 0
          continue
        }
        for i in 0..<piece {
          now += (goal - now) * 0.002
          sound[i * 2] = (sound[i * 2] + sound[i * 2 + 1]) * 0.5 * now
        }
        if let self, let phone = active { send(.claudeSound, Wire.pcm(sound, piece, stride: 2), to: phone) }
      }
    }
    pump = timer
    timer.resume()
  }
  /// After this, nothing here touches the engine.
  func stopSpeaker() {
    pump?.cancel()
    pump = nil
    queue.sync {}
  }
}
