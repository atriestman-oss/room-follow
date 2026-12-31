import Foundation

struct Place: Codable, Equatable, Identifiable {
  var id, name, icon: String
  /// Known, but not connected. Choosing it connects it.
  var away: Bool?
}
struct Microphone: Codable, Equatable, Identifiable { var id, name: String }
/// Something to tell. `button` does something about it, and is empty if nothing can.
struct Notice: Codable, Equatable, Identifiable { var id, text, button: String }
struct Line: Codable, Equatable, Identifiable {
  var id = 0, who = "", text = "", final = true
}
struct Call: Codable, Equatable, Identifiable {
  var id: Int, name: String, start: Double, live: Bool
  var began: Date { Date(timeIntervalSince1970: start) }
  var time: String { began.formatted(date: .omitted, time: .shortened) }
}

/// Exactly what the Mac says. The iPhone never guesses.
struct MacState: Codable, Equatable {
  var v = 1, on = false, status = "", paused = false, problem = ""
  // Rooms
  var outputs: [Place] = [], target = "", connecting = "", volume = 0, hasVolume = false, allSound = false
  // What this iPhone should do: play Claude, play it into the room, listen, stay awake.
  var play = false, carry = false, listen = false, ready = false
  // Microphone
  var mics: [Microphone] = [], mic = "auto", micName = "", micProblem = "", hearing = false, gain = 0, gate = -70
  var onlyMe = false, byName = false, removesEcho: Bool?, introduces: Bool?, notices: [Notice] = []
  // Voices
  var who = "", knowsMe = false, friends = 0, friendNames: [String] = [], learnVoice = -1.0, learningFriend = false
  // Calls
  var claudes: [String] = [], canPress = false, oneCall = false, sendNow = false, callNote = "", calls: [Call] = []
  var staysUnlocked: Bool?
  // Transcript
  var shown = 0, lines: [Line] = [], last = Line()
  // Moving by itself
  var auto = false, taught = false, learnRoom = "", countdown = 0
  /// Where else the Mac can be found, for when its name doesn't work.
  var address = ""

  var here: Place? { outputs.first { $0.id == target } }
  var call: Call? { calls.last(where: \.live) }
  var reading: Call? { calls.first { $0.id == shown } }

  /// An older Room Follow on the Mac leaves some of this out, and a newer one adds to it.
  init?(_ data: Data) {
    if let state = try? JSONDecoder().decode(Self.self, from: data) {
      self = state
      return
    }
    guard let given = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let usual = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Self())) as? [String: Any],
      let all = try? JSONSerialization.data(withJSONObject: usual.merging(given) { $1 }),
      let state = try? JSONDecoder().decode(Self.self, from: all)
    else { return nil }
    self = state
  }
  init() {}
}
