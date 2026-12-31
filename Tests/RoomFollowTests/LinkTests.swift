import CEngine
import Network
import XCTest

@testable import RoomFollow

/// A pretend iPhone on a real encrypted connection, in real time.
final class LinkTests: XCTestCase {
  private let port: UInt16 = 8794
  private let queue = DispatchQueue(label: "pretend iPhone")
  private func wait(_ seconds: Double) { RunLoop.main.run(until: Date() + seconds) }
  private func dial(_ key: String) -> NWConnection {
    NWConnection(host: "localhost", port: .init(rawValue: port)!, using: Wire.secure(key: key))
  }

  func testCommandsStateAndMicrophone() throws {
    let mac = Remote(key: UUID().uuidString), lock = NSLock()
    var text = "hello", commands: [[String: String]] = [], heard: [Float] = [], states: [String] = [], meters = 0,
      changes = 0
    mac.state = { ["text": text] }
    mac.act = { commands.append($0) }
    mac.onChange = { changes += 1 }
    mac.onMic = { sound in lock.withLock { heard += sound } }
    mac.start(port: port)
    defer { mac.stop() }
    wait(0.3)

    let stranger = dial("wrong key"), phone = dial(mac.key)
    var strangerIsIn = false
    stranger.stateUpdateHandler = { if case .ready = $0 { strangerIsIn = true } }
    stranger.start(queue: queue)
    phone.start(queue: queue)
    Wire.read(
      phone,
      { kind, data in
        lock.withLock {
          if kind == .state { states.append(String(decoding: data, as: UTF8.self)) }
          if kind == .meter && data.count == 60 { meters += 1 }
        }
      }, ended: {})
    wait(1)
    let command = try JSONSerialization.data(withJSONObject: ["speaker": "1", "out": "main"])
    phone.send(content: Wire.pack(.command, command), completion: .idempotent)
    let route = try JSONSerialization.data(withJSONObject: ["route": "Ceiling", "routeID": "12:34:56:78:9A:BC-tacl"])
    phone.send(content: Wire.pack(.command, route), completion: .idempotent)
    let tone = (0..<480).map { sin(Float($0) * 0.13) * 0.5 }
    for _ in 0..<20 { phone.send(content: Wire.pack(.micSound, Wire.pcm(tone, 480)), completion: .idempotent) }
    wait(0.3)
    text = "changed"
    mac.push()
    mac.push()
    mac.meter([Float](repeating: 0.5, count: VoiceAnalysis.bandCount), me: 0.1, claude: 0.2, pitch: 118)
    wait(0.3)
    lock.withLock {
      XCTAssertEqual(states, [#"{"text":"hello"}"#, #"{"text":"changed"}"#], "sent once, and only when it changes")
      XCTAssertEqual(meters, 1)
      XCTAssertEqual(heard.count, 9600)
      XCTAssertEqual(heard[100], tone[100], accuracy: 1e-4)
    }
    XCTAssertEqual(
      commands, [["speaker": "1", "out": "main"], ["route": "Ceiling", "routeID": "12:34:56:78:9A:BC-tacl"]])
    XCTAssertTrue(mac.connected)
    XCTAssertEqual(mac.speaker.name, "Ceiling")
    XCTAssertGreaterThanOrEqual(changes, 3, "connected, able to play, and connected to a speaker")
    XCTAssertFalse(strangerIsIn, "a wrong key doesn't get in")

    mac.forgetEveryone()
    wait(0.5)
    XCTAssertFalse(mac.connected)
    let lastSeen = mac.lastSeen, lost = dial("the old key")
    XCTAssertLessThan(uptime() - lastSeen, 1)
    lost.start(queue: queue)
    wait(0.5)
    XCTAssertEqual(mac.lastSeen, lastSeen, "whoever doesn't get in isn't there")
    [stranger, phone, lost].forEach { $0.cancel() }
  }

  /// A pretend iPhone that remembers what it was told.
  private final class Phone {
    private let connection: NWConnection, lock = NSLock()
    private var states: [[String: Any]] = [], pieces = 0, ended = false
    init(_ c: NWConnection, _ queue: DispatchQueue) {
      connection = c
      c.start(queue: queue)
      Wire.read(
        c,
        { [weak self] kind, data in
          guard let self else { return }
          lock.withLock {
            if kind == .claudeSound { self.pieces += 1 }
            if kind == .state, let news = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
              self.states.append(news)
            }
          }
        },
        ended: { [weak self] in
          guard let self else { return }
          lock.withLock { self.ended = true }
        })
    }
    func tell(_ command: [String: String]) {
      guard let data = try? JSONSerialization.data(withJSONObject: command) else { return }
      connection.send(content: Wire.pack(.command, data), completion: .idempotent)
    }
    func say(_ loudness: Float) {
      let sound = [Float](repeating: loudness, count: 480)
      connection.send(content: Wire.pack(.micSound, Wire.pcm(sound, 480)), completion: .idempotent)
    }
    func leave() { connection.cancel() }
    var isGone: Bool { lock.withLock { ended } }
    var isPlaying: Bool? { lock.withLock { states.last?["play"] as? Bool } }
    var target: String? { lock.withLock { states.last?["target"] as? String } }
    var title: String? { lock.withLock { states.last?["title"] as? String } }
    /// How many pieces of Claude's voice it got since the last time somebody asked.
    var soundSince: Int {
      lock.withLock {
        defer { pieces = 0 }
        return pieces
      }
    }
  }

  /// Two iPhones in one home. Both can press the buttons, but Claude talks and listens through one of them.
  func testTwoiPhones() throws {
    let mac = Remote(key: UUID().uuidString), lock = NSLock()
    var heard: [Float] = []
    mac.state = { ["title": "Claude", "play": true, "listen": true, "target": Tile.iPhone] }
    mac.onMic = { sound in lock.withLock { heard += sound } }
    mac.start(port: port + 4)
    defer { mac.stop() }
    func call() -> Phone {
      Phone(NWConnection(host: "localhost", port: .init(rawValue: port + 4)!, using: Wire.secure(key: mac.key)), queue)
    }
    func whoIsHeard(_ phones: Phone...) -> [Float] {
      lock.withLock { heard = [] }
      for (i, phone) in phones.enumerated() { phone.say(Float(i + 1) / 10) }
      wait(0.3)
      return lock.withLock { Set(heard.map { ($0 * 10).rounded() }).sorted() }
    }
    let source = rf_create(48000, 48000, Router.ringTarget)!
    defer { rf_destroy(source) }
    mac.volume = 1
    mac.startSpeaker(source)
    defer { mac.stopSpeaker() }

    let mine = call()
    wait(0.5)
    mine.tell(["speaker": "1", "id": "mine"])
    mine.tell(["route": "Kitchen", "routeID": "kitchen"])
    wait(0.3)
    let friends = call()
    wait(0.5)
    friends.tell(["speaker": "1", "id": "friend"])
    friends.tell(["route": "Hall", "routeID": "hall"])
    wait(0.3)
    XCTAssertEqual([mine.isPlaying, friends.isPlaying], [true, false], "the first one")
    XCTAssertEqual([mine.title, friends.title], ["Claude", "Claude"], "everything else is for both")
    XCTAssertEqual(whoIsHeard(mine, friends), [1])
    XCTAssertEqual(mac.speaker.name, "Kitchen")
    _ = (mine.soundSince, friends.soundSince)
    wait(0.5)
    XCTAssertGreaterThan(mine.soundSince, 30)
    XCTAssertEqual(friends.soundSince, 0)

    friends.tell(["mic": Tile.iPhone])
    wait(0.3)
    XCTAssertEqual([mine.isPlaying, friends.isPlaying], [false, true], "unless somebody chooses the other one")
    XCTAssertEqual([mine.target, friends.target], ["", Tile.iPhone], "\u{201C}This iPhone\u{201D} is only that one")
    XCTAssertEqual(whoIsHeard(mine, friends), [2])
    XCTAssertEqual(mac.speaker.name, "Hall")

    // It lost the Wi-Fi and is back, while the Mac still believes in the old connection.
    let again = call()
    wait(0.5)
    again.tell(["speaker": "1", "id": "friend"])
    wait(0.3)
    XCTAssertEqual([mine.isPlaying, again.isPlaying], [false, true])
    XCTAssertEqual(whoIsHeard(mine, friends, again), [3], "and nothing is heard twice")

    again.leave()
    wait(0.3)
    XCTAssertEqual(mine.isPlaying, true, "the other one steps in")
    XCTAssertEqual(whoIsHeard(mine), [1])
    mine.leave()
    wait(0.3)
    XCTAssertFalse(mac.connected)
  }

  /// With an app that doesn't say who it is, they must not take turns at throwing each other out.
  func testTwoiPhonesWithoutAName() {
    let mac = Remote(key: UUID().uuidString)
    mac.start(port: port + 6)
    defer { mac.stop() }
    wait(0.3)
    func call(from address: String) -> Phone {
      let connection = NWConnection(
        host: .init(address), port: .init(rawValue: port + 6)!, using: Wire.secure(key: mac.key))
      let phone = Phone(connection, queue)
      wait(0.5)
      phone.tell(["speaker": "1"])
      wait(0.3)
      return phone
    }
    let mine = call(from: "127.0.0.1"), friends = call(from: "::1")
    XCTAssertEqual([mine.isGone, friends.isGone], [false, false])
    let again = call(from: "127.0.0.1")
    XCTAssertEqual([mine.isGone, friends.isGone, again.isGone], [true, false, false], "but one that is back is known")
    [friends, again].forEach { $0.leave() }
  }

  /// The iPhone that plays in the other room is back after a gap in the Wi-Fi. Until it has said again which speaker it is
  /// connected to, that must not look like none, or Claude would go back to the main room.
  func testKeepsTheSpeakerOfAniPhoneThatIsBack() {
    let mac = Remote(key: UUID().uuidString)
    var speakers: [String] = []
    mac.onChange = { speakers.append(mac.speaker.name) }
    mac.start(port: port + 8)
    defer { mac.stop() }
    wait(0.3)
    func call() -> Phone {
      let connection = NWConnection(
        host: "localhost", port: .init(rawValue: port + 8)!, using: Wire.secure(key: mac.key))
      let phone = Phone(connection, queue)
      wait(0.5)
      phone.tell(["speaker": "1", "id": "mine"])
      wait(0.2)
      return phone
    }
    let first = call()
    first.tell(["route": "Kitchen", "routeID": "kitchen"])
    wait(0.2)
    XCTAssertEqual(mac.speaker.name, "Kitchen")
    speakers = []
    let second = call()
    XCTAssertTrue(first.isGone, "the Mac hadn't noticed yet")
    XCTAssertTrue(mac.connected)
    second.leave()
    wait(0.3)
    XCTAssertFalse(mac.connected, "now it has")
    let third = call()
    XCTAssertTrue(mac.connected)
    XCTAssertGreaterThan(speakers.count, 3)
    XCTAssertEqual(Set(speakers), ["Kitchen"])
    third.tell(["route": "", "routeID": ""])
    wait(0.2)
    XCTAssertEqual(mac.speaker.name, "", "unless it says so")
    third.leave()
  }

  /// From the Mac's clock, through the network, to the iPhone's clock. A pure tone shows every click.
  func testClaudeOnTheiPhoneHasNoClicks() throws {
    let mac = Remote(key: UUID().uuidString), lock = NSLock()
    mac.start(port: port + 2)
    let source = rf_create(44100, 48000, Router.ringTarget)!, ears = rf_create(48000, 48000, 5760)!
    rf_set_position(source, 1)
    rf_set_position(ears, 1)
    let phone = NWConnection(host: "localhost", port: .init(rawValue: port + 2)!, using: Wire.secure(key: mac.key))
    phone.start(queue: queue)
    var unused = [Float](repeating: 0, count: 8192)
    Wire.read(
      phone,
      { kind, data in
        guard kind == .claudeSound else { return }
        let stereo = Wire.floats(data).flatMap { [$0, $0] }
        rf_main(ears, stereo, &unused, UInt32(stereo.count / 2))
      }, ended: {})
    wait(1)
    let command = try JSONSerialization.data(withJSONObject: ["speaker": "1"])
    phone.send(content: Wire.pack(.command, command), completion: .idempotent)
    mac.volume = 1
    mac.startSpeaker(source)
    var heard: [Float] = [], stop = false, longestNap = 0.0
    let began = DispatchTime.now().uptimeNanoseconds, done = DispatchGroup()
    func clock() -> Double { Double(DispatchTime.now().uptimeNanoseconds - began) * 1e-9 }
    /// Calls `block` as often as a device whose clock runs at `rate` would.
    func device(_ rate: Double, _ block: @escaping (Int) -> Void) {
      done.enter()
      Thread.detachNewThread {
        var frames = 0, awake = clock()
        while !lock.withLock({ stop }) {
          lock.withLock { longestNap = max(longestNap, clock() - awake) }
          awake = clock()
          while Double(frames) < clock() * rate {
            block(frames)
            frames += 512
          }
          usleep(2000)
        }
        done.leave()
      }
    }
    var out = [Float](repeating: 0, count: 1024), piece = out
    device(44100 * 1.00005) { at in
      let tone = (0..<512).flatMap { i -> [Float] in
        let v = Float(sin(2 * .pi * 1000 * Double(at + i) / 44100)) * 0.5
        return [v, v]
      }
      rf_main(source, tone, &out, 512)
    }
    device(48000 * 0.99995) { _ in
      rf_other(ears, &piece, 512)
      for i in 0..<512 { heard.append(piece[i * 2]) }
    }
    wait(14)
    lock.withLock { stop = true }
    done.wait()
    mac.stopSpeaker()
    mac.stop()
    phone.cancel()
    if longestNap > 0.04 {
      throw XCTSkip("this Mac was too busy: a sound thread had to wait \(Int(longestNap * 1000)) ms")
    }

    let start = heard.firstIndex { abs($0) > 0.1 } ?? heard.count
    XCTAssertLessThan(start, 48000, "starts within a second")
    var worst = 0.0, pieces = 0
    for at in stride(from: start + 48000 * 3, to: heard.count - 960, by: 960) {
      worst = max(worst, Self.error(heard[at..<at + 960].map(Double.init)))
      pieces += 1
    }
    XCTAssertGreaterThan(pieces, 400)
    XCTAssertLessThan(worst, 0.002)
    let s = rf_get_stats(ears)
    XCTAssertEqual(s.underruns, 0)
    XCTAssertEqual(s.overruns, 0)
    wait(0.2)
    rf_destroy(source)
    rf_destroy(ears)
  }
  /// What is left of 20 ms of sound without the best 1 kHz tone in it, as a share of the whole.
  private static func error(_ x: [Double]) -> Double {
    let energy = x.reduce(0) { $0 + $1 * $1 }
    return stride(from: -3000.0, through: 3000, by: 250).map { ppm in
      let w = 2 * Double.pi * 1000 * (1 + ppm * 1e-6) / 48000
      var s = 0.0, c = 0.0
      for (i, v) in x.enumerated() {
        s += v * sin(w * Double(i))
        c += v * cos(w * Double(i))
      }
      return 1 - 2 * (s * s + c * c) / Double(x.count) / max(energy, 1e-9)
    }.min()!
  }
}
