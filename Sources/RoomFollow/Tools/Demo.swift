import CEngine
import Foundation

/// A made-up Mac with a made-up conversation, for working on the iPhone app. Touches no sound device and no Claude.
///
/// Prints the link the iPhone app connects with, and every command it gets. In the simulator:
/// `xcrun simctl openurl booted "<link>"`
@MainActor final class Demo {
  private let remote = Remote(key: "sample")
  private var state: [String: Any] = [:]
  private var said = 3, ticks = 0, heard = 0
  private let engine = rf_create(48000, 48000, Router.ringTarget)!
  private var playing = false, carries = false

  private let talk = [
    ("You", "Hey Claude, what\u{2019}s left to do on the app tonight?"),
    (
      "Claude",
      "Two things. The iPhone app needs a quick try from the living room, and the volume wants checking on the ceiling speakers."
    ),
    ("You", "Okay, do the first one now."), ("Sam", "Wait, does it hear me too?"),
    ("Claude", "I can tell that wasn\u{2019}t you, so I\u{2019}ll leave that one alone."),
  ]

  private static let setUp = [
    "id": "setup",
    "text":
      "Room Follow has to be chosen as the microphone in Claude, just once. Then Claude hears you in every room.",
    "button": "Do it for me",
  ]
  private static let pick = [
    "id": "mic", "text": "You picked the MacBook Pro Microphone on your Mac, so Claude hears you through it.",
    "button": "Follow the room again",
  ]

  /// `options`: "idle" is without a call, "bare" without permission to press buttons, "two" with two Claude apps,
  /// "away" with the living room not connected, "carry" with the iPhone playing into the living room, "picked" after
  /// somebody has picked a microphone in macOS, "new" before Claude uses Room Follow's microphone, "off" switched off.
  func run(_ options: some Sequence<String>) {
    let options = Set(options), claude = options.contains("two") ? "Claude 1" : "Claude"
    let away = options.contains("away"), picked = options.contains("picked")
    let mic = away || picked ? "MacBook Pro Microphone" : "iPhone"
    carries = options.contains("carry")
    let now = Date().timeIntervalSince1970
    func call(_ id: Int, _ minutesAgo: Double, live: Bool) -> [String: Any] {
      ["id": id, "name": claude, "start": now - minutesAgo * 60, "live": live]
    }
    state = [
      "v": Wire.version, "on": !options.contains("off"), "paused": false,
      "status": "Claude is listening through the \(mic)",
      "outputs": [
        ("main", "Bedroom", "bed.double"), ("ceiling", "Living room", "sofa"), ("mac", "MacBook", "laptopcomputer"),
        ("phone", "iPhone", "iphone"),
      ].map { ["id": $0.0, "name": $0.1, "icon": $0.2, "away": $0.0 == "ceiling" && away] },
      "target": away ? "main" : "ceiling", "connecting": "", "volume": 62, "hasVolume": true,
      "allSound": false, "problem": "",
      "mics": [("auto", "Follows the room"), ("phone", "This iPhone"), ("mac", "MacBook Pro Microphone")].map {
        ["id": $0.0, "name": $0.1]
      }, "mic": picked ? "mac" : "auto",
      "notices": (options.contains("new") ? [Self.setUp] : []) + (picked ? [Self.pick] : []),
      "micName": mic, "micProblem": "", "hearing": true, "gain": 4, "gate": -46,
      "onlyMe": false, "byName": false, "removesEcho": true, "introduces": true, "who": "You", "knowsMe": true,
      "friends": 1,
      "friendNames": ["Sam"], "learnVoice": -1.0, "learningFriend": false,
      "claudes": options.contains("two") ? ["Claude 1", "Claude 2"] : ["Claude"],
      "canPress": !options.contains("bare"), "oneCall": true, "sendNow": true, "staysUnlocked": false, "callNote": "",
      "calls": [call(1, 90, live: false), call(2, 5, live: !options.contains("idle"))], "shown": 2,
      "auto": false, "taught": true, "learnRoom": "", "countdown": 0,
    ]
    remote.state = { [unowned self] in MainActor.assumeIsolated { fullState() } }
    remote.act = { [unowned self] command in MainActor.assumeIsolated { act(command) } }
    remote.onMic = { [unowned self] sound in
      let count = sound.count
      DispatchQueue.main.async { MainActor.assumeIsolated { self.hear(count) } }
    }
    rf_set_position(engine, 1)
    remote.start(port: 8795)
    say(remote.link(host: "localhost"))
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [unowned self] _ in
      MainActor.assumeIsolated { tick() }
    }
    RunLoop.main.run()
  }
  private func say(_ text: String) {
    print(text)
    fflush(stdout)
  }
  private func hear(_ count: Int) {
    heard += count
    guard heard >= 240_000 else { return }
    say("5 s of the iPhone's microphone arrived")
    heard = 0
  }
  private func has(_ key: String) -> Bool { state[key] as? Bool ?? false }

  private func fullState() -> [String: Any] {
    var s = state
    func line(_ i: Int) -> [String: Any] {
      ["id": i + 1, "who": talk[i].0, "text": talk[i].1, "final": i < said - 1 || said == talk.count]
    }
    s["lines"] =
      s["shown"] as? Int == 1
      ? [["id": 90, "who": "You", "text": "This is the earlier call.", "final": true] as [String: Any]]
      : (0..<said).map(line)
    s["last"] = said > 0 ? line(said - 1) : ["id": 0, "who": "", "text": "", "final": true]
    let here = s["target"] as? String
    s["play"] = has("on") && (here == Tile.iPhone || here == "ceiling" && carries)
    s["carry"] = has("on") && here == "ceiling" && carries
    s["listen"] = has("on") && ["ceiling", Tile.iPhone].contains(here)
    let isCalling = (s["calls"] as! [[String: Any]]).contains { $0["live"] as? Bool == true }
    s["ready"] = has("on") && isCalling
    s["hearing"] = isCalling
    if !isCalling { s["status"] = "Claude isn\u{2019}t listening. This is your voice through the \(s["micName"]!)." }
    remote.volume = s["play"] as? Bool == true ? 0.5 : nil
    if has("paused") { s["status"] = "Paused. Claude can\u{2019}t hear you." }
    return s
  }

  private func act(_ command: [String: String]) {
    say("\(command)")
    for (key, value) in command {
      switch key {
      case "out": go(value)
      case "pause": state["paused"] = value == "1"
      case "volume", "gain", "gate": state[key] = Int(value) ?? 0
      case "on", "onlyMe", "byName", "removesEcho", "introduces", "allSound", "auto", "oneCall", "sendNow",
        "staysUnlocked":
        state[key] = value == "1"
      case "mic", "notice":
        state["mic"] = key == "mic" ? value : "auto"
        state["notices"] = [[String: String]]()
      case "clear": said = 0
      case "view": state["shown"] = Int(value) ?? 2
      case "learnVoice":
        state["learnVoice"] = 0.0
        state["learningFriend"] = value == "1"
      case "forgetFriends": state["friends"] = 0
      case "startCall": after(1.5) { $0.startCall(value) }
      case "endCall": endCalls { $0["name"] as? String == value }
      default: break
      }
    }
  }
  private func after(_ seconds: Double, _ what: @escaping @MainActor (Demo) -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { what(self) } }
  }
  private func go(_ id: String) {
    var tiles = state["outputs"] as! [[String: Any]]
    guard let i = tiles.firstIndex(where: { $0["id"] as? String == id }) else { return }
    guard tiles[i]["away"] as? Bool == true else { return state["target"] = id }
    state["connecting"] = id
    after(3) {
      tiles[i]["away"] = false
      $0.state["outputs"] = tiles
      $0.state["connecting"] = ""
      $0.state["target"] = id
    }
  }
  /// The real app hangs up the older of two calls.
  private func startCall(_ name: String) {
    var calls = state["calls"] as! [[String: Any]]
    let id = calls.count + 1
    calls.append(["id": id, "name": name, "start": Date().timeIntervalSince1970, "live": true])
    state["calls"] = calls
    state["shown"] = id
    after(4) { $0.endCalls { $0["id"] as? Int != id } }
  }
  private func endCalls(_ which: ([String: Any]) -> Bool) {
    state["calls"] = (state["calls"] as! [[String: Any]]).map { which($0) ? $0.merging(["live": false]) { $1 } : $0 }
  }

  /// You and Claude take turns of 4 seconds. Claude's voice is a soft tone.
  private func tick() {
    ticks += 1
    let t = Double(ticks) * 0.05, isHot = has("on") && !has("paused"), mine = isHot && Int(t / 4) % 2 == 0
    if ticks % 80 == 0 && said > 0 && said < talk.count { said += 1 }
    if let p = state["learnVoice"] as? Double, p >= 0 {
      state["learnVoice"] = p >= 1 ? -1.0 : p + 0.005
      if p >= 1, has("learningFriend") { state["friends"] = (state["friends"] as! Int) + 1 }
    }
    let bands = (0..<VoiceAnalysis.bandCount).map { i -> Float in
      let x = Double(i)
      return mine ? Float(max(0, 0.75 - x * 0.011 + 0.22 * sin(x * 1.3 + t * 9) * sin(t * 5 + x))) : 0.02
    }
    let claude = isHot && !mine ? Float(0.22 + 0.16 * sin(t * 11)) : 0
    remote.meter(bands, me: mine ? 0.03 : 0.001, claude: claude, pitch: mine ? 118 : 0)
    remote.push()
    if remote.connected != playing {
      playing = remote.connected
      playing ? remote.startSpeaker(engine) : remote.stopSpeaker()
    }
    let tone = (0..<2400).flatMap { i -> [Float] in
      let v = Float(sin(2 * .pi * 440 * Double((ticks * 2400 + i) % 48000) / 48000)) * 0.1
      return [v, v]
    }
    var unused = tone
    rf_main(engine, tone, &unused, 2400)
  }
}
