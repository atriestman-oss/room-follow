import AppKit

/// Tells what somebody picked in macOS from what changed by itself. One for the microphone, one for the speaker.
///
/// macOS says that another one is chosen now, but not by whom. This app knows what it has chosen itself, and macOS only
/// changes something when a device comes or goes, or when the Mac wakes up. Everything else was a person. In doubt it
/// was one, too: undoing somebody's choice is far worse than leaving something alone.
struct Choosing {
  /// What macOS says.
  struct Look {
    /// The one that is chosen. While that changes, there may be none for a moment.
    var chosen = ""
    /// Every device there is.
    var all: Set<String> = []
    /// For how many seconds this Mac has been asleep, all in all.
    var slept = 0.0
    /// Somebody has macOS's sound settings in front of them. Only asked when it matters.
    var isChoosing: () -> Bool = { false }
  }
  enum Change: Equatable { case none, byItself, byHand }

  /// For so many seconds after a device has come, nobody can have picked it.
  var settling = 0.0
  /// Since when each device has been there.
  private var devices: [String: Double] = [:]
  private(set) var chosen = ""
  private var ours = "", slept = 0.0, awakeSince = -Double.infinity

  init(settling: Double = 0) { self.settling = settling }

  /// This app is about to choose a device itself.
  mutating func weChoose(_ device: String) { ours = device }

  /// Right after something changed, and every 2 seconds.
  mutating func look(_ now: Look, at t: Double) -> Change {
    let before = chosen, isFirst = before.isEmpty
    if now.slept > slept + 1, !isFirst { awakeSince = t }
    slept = now.slept
    devices = Dictionary(
      uniqueKeysWithValues: now.all.map { ($0, devices[$0] ?? (isFirst ? -.infinity : t)) })
    guard !now.chosen.isEmpty, now.chosen != before else { return .none }
    chosen = now.chosen
    if isFirst { return .none }
    defer { ours = "" }
    if chosen == ours { return .none }
    if devices[before] == nil { return .byItself }  // unplugged
    let age = t - (devices[chosen] ?? t)
    if age < settling || min(age, t - awakeSince) < 5 && !now.isChoosing() { return .byItself }
    return .byHand
  }
}

/// The Mac's microphone setting belongs to whoever uses the Mac. This says what to do when it changes.
struct MicrophoneSetting {
  enum Step: Equatable {
    case nothing
    /// Somebody picked this one. Claude goes along.
    case goAlong(String)
    /// Somebody picked one while this app was switched off. That is between them and macOS, but it makes any earlier pick
    /// an old one.
    case forget
    /// macOS has switched to one that nobody can want, so choose this one again.
    case putBack(String)
  }
  /// macOS switches to a new speaker's microphone a moment after the speaker.
  private var choosing = Choosing(settling: 2)
  /// The last one somebody has picked. Whatever it is, they want it, also when it comes back later.
  private(set) var pickedByHand: String

  init(pickedByHand: String = "") { self.pickedByHand = pickedByHand }

  /// This app is about to choose one itself.
  mutating func weChoose(_ device: String) { choosing.weChoose(device) }

  /// - Parameters:
  ///   - spare: what to choose if the last one is gone.
  ///   - isUseless: nobody can want this one, unless they have picked it. It is part of a Bluetooth speaker in one of the
  ///     rooms, which would sound like a phone as soon as any app listens to it. Or it is made of software, and all other
  ///     apps would hear nothing.
  mutating func next(
    _ now: Choosing.Look, isOn: Bool, spare: String, at t: Double, isUseless: (String) -> Bool
  ) -> Step {
    let before = choosing.chosen, change = choosing.look(now, at: t)
    if change == .byHand {
      pickedByHand = now.chosen
      return isOn ? .goAlong(now.chosen) : .forget
    }
    guard isOn, change == .byItself, now.chosen != pickedByHand, isUseless(now.chosen) else { return .nothing }
    let last = now.all.contains(before) && (before == pickedByHand || !isUseless(before)) ? before : spare
    return last.isEmpty ? .nothing : .putBack(last)
  }
}

/// The microphone that was chosen when this app was closed. If it is another one when the app is opened again, somebody may
/// have picked it.
struct LastSeen: Codable, Equatable {
  /// `thisStart()`: while a Mac starts, macOS chooses by itself.
  var start = ""
  var microphone = ""
  /// Every device there was.
  var all: Set<String> = []

  /// Only if nothing else can have been the reason: both have been there all the time. Something with Bluetooth may have
  /// been away in between, and then macOS switches to it by itself.
  func hasPickedMicrophone(since then: LastSeen) -> Bool {
    microphone != then.microphone && start == then.start && then.all.isSuperset(of: [microphone, then.microphone])
      && all.contains(then.microphone) && Choice.bluetoothAddress(microphone) == nil
  }
}

/// macOS's own menus and settings for microphones and speakers.
enum SoundMenu {
  static var isOpen: Bool {
    let settings = ["com.apple.systempreferences", "com.apple.audio.AudioMIDISetup"]
    if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, settings.contains(front) { return true }
    let menuBar = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter")
      .map(\.processIdentifier)
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (windows as? [[String: Any]] ?? []).contains { window in
      guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, menuBar.contains(owner),
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
      else { return false }
      return bounds["Height"] ?? 0 > 60  // the icons in the menu bar are windows, too
    }
  }
}
