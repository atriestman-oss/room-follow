import Foundation

extension Model {
  /// What the iPhone shows. It never guesses. Keep the names: an older iPhone app reads them too.
  func phoneState() -> [String: Any] {
    func line(_ l: Line) -> [String: Any] { ["id": l.id, "who": l.who, "text": l.text, "final": l.final] }
    let shown = transcript.shown
    return [
      "v": Wire.version, "on": on, "status": status, "paused": paused,
      // Rooms
      "outputs": tiles.map { ["id": $0.id, "name": $0.name, "icon": $0.icon, "away": $0.away] as [String: Any] },
      "target": target, "connecting": connecting, "volume": Int(((volume ?? 0) * 100).rounded()),
      "hasVolume": volume != nil, "allSound": everything, "problem": problem,
      // `carry`: it plays into the room, through the speaker it is connected to.
      "play": playsOnPhone, "carry": playsOnPhone && target != Tile.iPhone,
      // Around a call it stays awake, so that Claude and the microphone can move to it at any moment. In the background
      // iOS wouldn't let its microphone start again for the next call.
      "ready": on && lately.values.contains { uptime() - $0 < 120 }
        && (phoneCarries || picker.wantsPhone || [Self.followsRoom, Tile.iPhone].contains(chosenMicrophone)),
      "address": remote.address,
      // Microphone
      "mics": [["id": Self.followsRoom, "name": "Follows the room"]]
        + (remote.connected ? [["id": Tile.iPhone, "name": "This iPhone"]] : [])
        + microphones.map { ["id": $0.id, "name": $0.id == iPhoneMicrophone ? "\($0.name), through macOS" : $0.name] }
        + (missingMicrophone.map { [["id": $0.id, "name": $0.name]] } ?? []),
      "mic": chosenMicrophone, "micName": micName,
      "micProblem": needsBlackHole ? "Install BlackHole on your Mac first" : micProblem,
      "listen": on && picker.wantsPhone, "hearing": hearing, "gain": Int(gain), "gate": Int(gate),
      "onlyMe": onlyMe, "byName": byName, "removesEcho": removesEcho, "introduces": introduces,
      "notices": notices.map { ["id": $0.id, "text": $0.text, "button": $0.button] },
      // Voices
      "who": who, "knowsMe": knowsMe, "friends": friends.count, "friendNames": friends,
      "learnVoice": voiceLearning ?? -1, "learningFriend": learningFriend != nil,
      // Calls
      "claudes": claudes.map(names.title), "canPress": canPress, "oneCall": oneCall, "sendNow": sendNow,
      "staysUnlocked": staysUnlocked,
      "callNote": callNote,
      "calls": transcript.calls.map {
        ["id": $0.id, "name": names.title($0.name), "start": $0.start.timeIntervalSince1970, "live": $0.live]
          as [String: Any]
      },
      // Transcript
      "shown": shown, "lines": transcript.lines.filter { $0.call == shown }.suffix(300).map(line),
      "last": line(transcript.lines.last ?? Line(id: 0, who: "", text: "", final: true)),
      // Moving by itself
      "auto": follow, "taught": taught, "learnRoom": teaching, "countdown": countdown,
    ]
  }

  /// Something was tapped on the iPhone.
  func phoneAsks(_ command: [String: String]) {
    func yes(_ key: String) -> Bool? { command[key].map { $0 == "1" } }
    func number(_ key: String, _ range: ClosedRange<Double>) -> Double? {
      command[key].flatMap(Double.init).flatMap { $0.isFinite ? min(range.upperBound, max(range.lowerBound, $0)) : nil }
    }
    // Rooms
    if let v = yes("on") { on = v }
    if let id = command["out"] { choose(id) }
    if let v = number("volume", 0...100) { setVolume(v / 100) }
    if let v = yes("allSound"), v != everything { everything = v }
    if let v = yes("auto"), taught || !v { follow = v }
    if let notice = command["notice"] { act(on: notice) }
    if command["teach"] != nil { teach() }
    // Microphone and voices
    if let v = yes("pause"), on { paused = v }
    if let v = number("gain", -12...24) { gain = v }
    if let v = number("gate", Self.gateOff ... -10) { gate = v }
    if let id = command["mic"],
      [Self.followsRoom, Tile.iPhone].contains(id) || microphones.contains(where: { $0.id == id })
    {
      choose(microphone: id)
    }
    if let v = yes("onlyMe") { onlyMe = v }
    if let v = yes("byName") { byName = v }
    if let v = yes("removesEcho") { removesEcho = v }
    if let v = yes("introduces") { introduces = v }
    if let friend = yes("learnVoice"), voiceLearning == nil {
      learnVoice(friend: friend ? freshName(command["name"]) : nil)
    }
    if command["forgetFriends"] != nil { forgetFriends() }
    // Calls and transcript
    if let title = command["startCall"] { press(.start, names.name(titled: title)) }
    if let title = command["endCall"] { press(.end, names.name(titled: title)) }
    if let v = yes("oneCall") { oneCall = v }
    if let v = yes("sendNow") { sendNow = v }
    if let v = yes("staysUnlocked") { staysUnlocked = v }
    if let id = command["view"].flatMap(Int.init) { transcript.viewing = id == transcript.calls.last?.id ? 0 : id }
    if command["clear"] != nil { transcript.clear() }
  }
}
