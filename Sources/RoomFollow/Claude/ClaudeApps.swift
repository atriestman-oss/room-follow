import AppKit
import CoreAudio

/// The Claude apps that are open, and which of them are on a call.
///
/// macOS only says which app has the microphone open, not which chat it is for.
final class ClaudeApps {
  private var names: [pid_t: String] = [:], sounds: [AudioObjectID] = []
  private var calls: [String] = [], quiet: [String: Int] = [:], before: Set<String> = []

  /// Every Claude app that is open, on a call or not.
  func open() -> [String: pid_t] {
    let apps = NSWorkspace.shared.runningApplications.filter { app in
      Hooks.program.map { app.executableURL?.path.hasSuffix($0) == true }
        ?? (app.bundleIdentifier == "com.anthropic.claudefordesktop")
    }
    return Dictionary(apps.map { (Self.name(Self.arguments($0.processIdentifier)), $0.processIdentifier) }) {
      first, _ in first
    }
  }

  /// Looks for new audio programs. The rest works with the ones found here.
  func refresh() {
    sounds = CA.list(CA.system, kAudioHardwarePropertyProcessObjectList).filter { program in
      if let standIn = Hooks.program {
        let pid = CA.number(program, kAudioProcessPropertyPID, or: pid_t(0))
        return Self.arguments(pid).first?.hasSuffix(standIn) == true
      }
      return CA.text(program, kAudioProcessPropertyBundleID).hasPrefix("com.anthropic.claude")
    }
  }

  /// Who is on a call, newest last. Call it once a second.
  func onCall() -> [String] {
    update(
      microphone: using(kAudioProcessPropertyIsRunningInput), speaker: using(kAudioProcessPropertyIsRunningOutput))
  }
  /// Dictation opens the microphone too, but only a call also keeps the speakers open. And a microphone that is gone
  /// for less than three looks isn't a hang-up.
  func update(microphone: [String], speaker: [String]) -> [String] {
    for name in microphone {
      quiet[name] = 0
      if !calls.contains(name), speaker.contains(name) { calls.append(name) }
    }
    calls.removeAll { name in
      guard !microphone.contains(name) else { return false }
      quiet[name, default: 0] += 1
      return quiet[name]! >= 3
    }
    return calls
  }

  /// True the moment any Claude opens the microphone that didn't have it open at the last look.
  func startedListening() -> Bool {
    let now = Set(using(kAudioProcessPropertyIsRunningInput))
    defer { before = now }
    return !now.subtracting(before).isEmpty
  }

  /// As it does for as long as a call is on, even if that has lost its microphone.
  func isPlaying(_ name: String) -> Bool { using(kAudioProcessPropertyIsRunningOutput).contains(name) }

  /// The microphones that each Claude has open.
  func microphones() -> [String: Set<AudioObjectID>] {
    let speaker = Device.normalOutput?.id
    var open: [String: Set<AudioObjectID>] = [:]
    for program in sounds where CA.number(program, kAudioProcessPropertyIsRunningInput, or: UInt32(0)) != 0 {
      let devices = Set(CA.list(program, kAudioProcessPropertyDevices, CA.input))
      open[name(of: program), default: []].formUnion(Self.microphones(among: devices, speaker: speaker))
    }
    return open
  }
  /// macOS also names the speaker an app plays into, if that has an input as well, like an audio interface. Only if it names
  /// nothing else, the app listens to that one.
  static func microphones(among devices: Set<AudioObjectID>, speaker: AudioObjectID?) -> Set<AudioObjectID> {
    let others = devices.filter { $0 != speaker }
    return others.isEmpty ? devices : others
  }

  private func using(_ what: AudioObjectPropertySelector) -> [String] {
    sounds.filter { CA.number($0, what, or: UInt32(0)) != 0 }.map(name(of:))
  }
  private func name(of program: AudioObjectID) -> String {
    let pid = CA.number(program, kAudioProcessPropertyPID, or: pid_t(0))
    let name = names[pid] ?? Self.name(Self.arguments(pid))
    names[pid] = name
    return name
  }

  // MARK: Telling two Claude apps apart

  /// A second Claude runs with its own data folder: "Claude-2" makes it "Claude 2".
  static func name(_ arguments: [String]) -> String {
    let option = arguments.first { $0.hasPrefix("--user-data-dir=") }
    return name(folder: option.map { ($0 as NSString).lastPathComponent } ?? "Claude")
  }
  static func name(folder: String) -> String {
    folder == "Claude" ? "Claude 1" : folder.replacingOccurrences(of: "Claude-", with: "Claude ")
  }

  static func arguments(_ pid: pid_t) -> [String] {
    var what = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
    guard sysctl(&what, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&what, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
    return bytes[4..<size].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
  }
}

/// Which Claude apps use this app's microphone. That is chosen in Claude, once, and Claude doesn't tell. But macOS says
/// what it listens to.
struct Regulars {
  /// They used it when they listened last, or it has been chosen there since.
  private(set) var names: Set<String>
  /// What each of them listens to now, and since when.
  private var open: [String: (microphones: Set<AudioObjectID>, since: Double)] = [:]

  init(_ names: Set<String> = []) { self.names = names }

  /// This app has just been chosen there.
  mutating func choose(_ name: String) { names.insert(name) }

  /// Once a second. `calls`: who is on a call. `us`: this app's microphone, which has been there since `added`.
  mutating func look(
    _ now: [String: Set<AudioObjectID>], calls: [String], us: AudioObjectID, added: Double, at t: Double
  ) {
    open = open.filter { now[$0.key] != nil }
    for (name, microphones) in now where !microphones.isEmpty {
      let since = open[name].flatMap { $0.microphones == microphones ? $0.since : nil } ?? t
      open[name] = (microphones, since)
      if microphones.contains(us) {
        names.insert(name)
      } else if calls.contains(name), since > added + 2, t - since > 2 {
        names.remove(name)  // it could have taken this one, and took another
      }
    }
  }
}

/// With only one Claude app around, "Claude" says it better than "Claude 1".
struct ClaudeNames {
  private(set) var seen: Set<String> = []
  private var one: String? { seen.count == 1 ? seen.first : nil }
  mutating func saw(_ names: some Sequence<String>) { seen.formUnion(names) }
  func title(_ name: String) -> String { name == one ? "Claude" : name }
  func name(titled title: String) -> String { title == "Claude" ? one ?? title : title }
}

/// Two calls at once hear each other, and both answer. The newest one stays. This says which older ones to hang up, and
/// when.
struct OneCall {
  private var tries: [String: Int] = [:], last: [String: Double] = [:]
  private(set) var since: Double?

  /// `calls` is every call that is on now, oldest first.
  mutating func hangUp(_ calls: [String], at t: Double) -> [String] {
    guard calls.count > 1 else {
      self = OneCall()
      return []
    }
    let began = since ?? t
    since = began
    guard t - began >= 0.9 else { return [] }  // something that only blinks isn't a call
    return calls.dropLast().filter { name in
      guard tries[name, default: 0] < 3, t - last[name, default: -100] >= 10 else { return false }
      tries[name, default: 0] += 1
      last[name] = t
      return true
    }
  }
  /// It should have been over by now.
  func stuck(at t: Double) -> Bool { since.map { t - $0 > 12 } ?? false }
}
