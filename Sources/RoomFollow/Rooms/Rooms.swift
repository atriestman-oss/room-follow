import Foundation

/// A speaker or microphone somebody picked. Some get a new ID when they are plugged in elsewhere, so the name counts
/// too.
struct Choice: Codable, Hashable {
  var uid = "", name = ""
  var isEmpty: Bool { uid.isEmpty }

  /// macOS calls a Bluetooth device "12-34-56-78-9A-BC:output", iOS calls it "12:34:56:78:9A:BC-tacl".
  static func bluetoothAddress(_ uid: String) -> String? {
    let address = uid.prefix(17).replacingOccurrences(of: ":", with: "-").uppercased()
    let isAddress = address.range(of: "^[0-9A-F]{2}(-[0-9A-F]{2}){5}$", options: .regularExpression) != nil
    return isAddress ? address : nil
  }
  func isSameSpeaker(as other: Choice) -> Bool {
    if let a = Self.bluetoothAddress(uid), let b = Self.bluetoothAddress(other.uid) { return a == b }
    return !name.isEmpty && name == other.name
  }
}

/// A room is a name, a speaker and a microphone. Whatever is left empty is picked automatically.
struct Room: Codable, Equatable {
  var name = "", speaker = Choice(), microphone = Choice()
}

/// A place Claude can talk.
struct Tile: Identifiable, Equatable {
  static let mainRoom = "main", iPhone = "phone"
  /// Not a place of this app: Claude plays on whatever is chosen in macOS.
  static let elsewhere = "elsewhere"
  let id, name, icon: String
  /// Known, but not connected right now. Choosing it connects it.
  var away = false
}

/// What can play sound right now, and which of it belongs to which room.
struct Speakers: Equatable {
  struct Speaker: Equatable {
    enum Kind { case builtIn, bluetooth, screen, other }
    let uid, name: String
    var kind = Kind.other
  }
  var all: [Speaker] = []
  /// The one that is chosen in macOS.
  var normal = ""

  static var now: Speakers {
    let all = Device.speakers.map { d in
      Speaker(
        uid: d.uid, name: d.name,
        kind: d.isBuiltIn ? .builtIn : d.isBluetooth ? .bluetooth : d.isScreen ? .screen : .other)
    }
    return Speakers(all: all, normal: Device.normalOutput?.uid ?? "")
  }

  func find(_ choice: Choice) -> Speaker? {
    guard !choice.isEmpty else { return nil }
    return all.first { $0.uid == choice.uid } ?? all.first { $0.name == choice.name }
  }

  /// The main room's speaker keeps time for everything, so there always has to be one. While the chosen one isn't
  /// connected, the one macOS uses steps in, or this Mac's own.
  func main(_ room: Room, besides other: Room = Room()) -> Speaker? {
    if let chosen = find(room.speaker) { return chosen }
    let free = all.filter { $0 != find(other.speaker) }
    return free.first { $0.uid == normal && $0.kind != .bluetooth && $0.kind != .screen }
      ?? free.first { $0.kind == .builtIn } ?? free.first { $0.kind != .bluetooth } ?? free.first ?? all.first
  }

  /// Every place to choose from: the two rooms first, then all other speakers, then the iPhone. Screens are left out
  /// unless somebody picked one: they often have an output, but rarely a speaker.
  ///
  /// `carries`: the iPhone is connected to the other room's speaker, so the two are one place. `using`: where Claude is.
  func tiles(main room: Room, other: Room, phone: Bool, carries: Bool = false, using: String = "") -> [Tile] {
    var tiles: [Tile] = []
    let here = main(room, besides: other), there = find(other.speaker)
    if let here {
      let standIn = !room.speaker.isEmpty && find(room.speaker) == nil
      let name = room.name.isEmpty || standIn ? Self.short(here) : room.name
      tiles.append(Tile(id: Tile.mainRoom, name: name, icon: Self.icon(name)))
    }
    if !other.speaker.isEmpty, there == nil || there != here {
      let name = other.name.isEmpty ? there.map(Self.short) ?? other.speaker.name : other.name
      tiles.append(
        Tile(
          id: there?.uid ?? other.speaker.uid, name: name, icon: Self.icon(name), away: there == nil && !carries))
    }
    for s in all where s != here && s != there && (s.kind != .screen || s.uid == using) {
      tiles.append(Tile(id: s.uid, name: Self.short(s), icon: Self.icon(s.name)))
    }
    if phone && !carries { tiles.append(Tile(id: Tile.iPhone, name: "iPhone", icon: "iphone")) }
    return tiles
  }

  /// "MacBook Pro Speakers" is a mouthful for a button.
  static func short(_ s: Speaker) -> String {
    guard s.kind == .builtIn else { return s.name }
    return s.name.hasPrefix("MacBook") ? "MacBook" : s.name.replacingOccurrences(of: " Speakers", with: "")
  }

  /// A picture that goes with the name: a bed for a bedroom, headphones for headphones.
  static func icon(_ name: String) -> String {
    let n = name.lowercased()
    return icons.first { $0.words.contains { n.contains($0) } }?.icon ?? "hifispeaker"
  }
  static let icons: [(icon: String, words: [String])] = [
    ("bed.double", ["bed"]), ("sofa", ["living", "lounge", "family", "sofa"]), ("refrigerator", ["kitchen"]),
    ("fork.knife", ["dining"]), ("lamp.desk", ["office", "study", "desk"]), ("shower", ["bath"]),
    ("car", ["garage"]), ("tree", ["garden", "patio", "yard", "balcony", "terrace"]),
    ("airpodspro", ["airpods"]), ("headphones", ["headphone", "headset", "buds", "beats", "tune"]),
    ("laptopcomputer", ["macbook"]), ("desktopcomputer", ["imac", "mac mini", "mac studio", "mac pro"]),
  ]
}
