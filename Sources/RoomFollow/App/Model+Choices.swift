import AppKit
import CoreAudio

/// Something to tell the person in front of this Mac or iPhone. `button` does something about it; empty if nothing can.
struct Notice: Identifiable, Equatable { let id, text, button: String }

/// Whoever picks a microphone or a speaker in macOS has the last word. This app goes along, and never changes it back.
extension Model {
  private func look(_ chosen: Device?) -> Choosing.Look {
    Choosing.Look(
      chosen: chosen?.uid ?? "", all: Set(Device.all.map(\.uid)), slept: slept(), isChoosing: { SoundMenu.isOpen })
  }

  // MARK: The microphone

  /// Claude hears them through the one they have picked. The Mac's setting itself is theirs, for all their other apps.
  func followPickedMicrophone() {
    guard live, let device = Device.normalInput else { return }
    seen.microphone = device.uid
    let step = microphoneSetting.next(look(device), isOn: on, spare: builtInMicrophone, at: uptime()) {
      isRoomSpeaker($0) || Device.uid($0)?.leadsToClaude == true
    }
    switch step {
    case .nothing: break
    case .goAlong: goAlong(with: device)
    case .forget: forgetPick(for: device)
    case .putBack(let id): putBack(id)
    }
  }
  private func goAlong(with device: Device) {
    LogFile.add("microphone picked in macOS: \(device.name)")
    keep("pickedByHand", device.uid)
    picker.clicked()
    // It may be this app itself, or the one Claude hears here anyway.
    let isSame = device.leadsToClaude || fitting(Choice()).first == device.uid
    picked = isSame ? Choice() : Choice(uid: device.uid, name: device.name)
  }
  /// Somebody picked this one while this app was off, or closed. So whatever they picked before is history.
  private func forgetPick(for device: Device) {
    keep("pickedByHand", device.uid)
    if !picked.isEmpty { picked = Choice() }
  }
  /// The only time this app changes the Mac's microphone.
  private func putBack(_ id: String) {
    guard let microphone = Device.uid(id) else { return }
    LogFile.add("macOS switched to a microphone nobody can want, so back to: \(microphone.name)")
    microphoneSetting.weChoose(id)
    Device.normalInput = microphone
    seen.microphone = id
  }
  /// Somebody chose one in this app, which is the later click.
  func choose(microphone id: String) {
    if id != micChoice { micChoice = id }
    picker.clicked()
    picked = Choice()
  }

  // MARK: The speaker

  /// Claude's voice goes along, or will be there once this app is switched on. If that isn't a speaker but something made
  /// of software, this app lets go of the voice, and Claude plays there itself.
  func followPickedSpeaker() {
    guard live, let device = Device.normalOutput else { return }
    let deadEnd = device.leadsToClaude ? device.name : ""
    if deadEnd != self.deadEnd { self.deadEnd = deadEnd }
    if speakerChoosing.look(look(device), at: uptime()) == .byHand { follow(picked: device) }
  }
  private func follow(picked device: Device) {
    guard !device.leadsToClaude else { return }
    LogFile.add("speaker picked in macOS: \(device.name)")
    let uid = device.uid, isSpeaker = speakers.all.contains { $0.uid == uid }
    let id = uid == mainSpeaker?.uid ? Tile.mainRoom : isSpeaker ? uid : Tile.elsewhere
    if on, id != target { stay() }
    picker.clicked()
    go(id)
  }
  /// Somebody said where Claude should be, so it no longer moves by itself.
  func stay() { if follow { staysPut = true } }

  // MARK: While this app was closed

  /// Before anything else. Whoever has picked a microphone in the meantime means that one, and not the one before.
  func catchUp() {
    let then = setting(json: "lastSeen", LastSeen())
    keep("lastSeen", nil)  // after a crash, it would be an old one
    guard let microphone = Device.normalInput else { return }
    let now = LastSeen(start: thisStart(), microphone: microphone.uid, all: Set(Device.all.map(\.uid)))
    guard now.hasPickedMicrophone(since: then) else { return }
    microphoneSetting = MicrophoneSetting(pickedByHand: microphone.uid)
    forgetPick(for: microphone)
  }
  /// After everything else.
  func rememberForNextTime() {
    seen.start = thisStart()
    seen.all = Set(Device.all.map(\.uid))
    keep(json: "lastSeen", seen)
  }

  // MARK: What to say about it

  var notices: [Notice] { voiceNotices + [roomNotice].compactMap { $0 } }
  var voiceNotices: [Notice] { [setUpNotice, cableNotice, micNotice].compactMap { $0 } }

  /// The Claude apps that are open and don't use this app's microphone yet.
  var strangers: [String] { claudes.filter { !regulars.names.contains($0) } }
  /// Claude has to be told once. While it is on a call, it doesn't let anybody change its microphone there.
  var setUpNotice: Notice? {
    guard on, !needsBlackHole, micProblem.isEmpty, !strangers.isEmpty else { return nil }
    let who = strangers.map(names.title).formatted(), then = "Then Claude hears you in every room."
    let choice = "choose \(OwnMicrophone.name)."
    let byHand = "right-click the microphone button next to the message box in \(who), and \(choice)"
    var text = "Room Follow has to be chosen as the microphone in \(who), just once. \(then)"
    var button = canPress ? "Do it for me" : ""
    if !settingUp.isEmpty {
      (text, button) = ("One moment. Choosing Room Follow as the microphone in \(names.title(settingUp))\u{2026}", "")
    } else if strangers.allSatisfy(onCall.contains) {
      (text, button) = ("When this call is over: \(byHand) You need to do that just once.", "")
    } else if !setUpProblem.isEmpty {
      (text, button) = ("\(setUpProblem) Or \(byHand)", "Try again")
    } else if !canPress {
      text = "Just once, \(byHand) \(then)"
    }
    return Notice(id: "setup", text: text, button: button)
  }
  var cableNotice: Notice? {
    guard on, isCableMuted else { return nil }
    return Notice(id: "cable", text: "BlackHole is muted, so nothing you say gets through to Claude.", button: "Unmute")
  }
  var micNotice: Notice? {
    guard on, !picked.isEmpty, !live || Device.uid(picked.uid) != nil else { return nil }
    return Notice(
      id: "mic", text: "You picked the \(picked.name) on your Mac, so Claude hears you through it.",
      button: micChoice == Self.followsRoom ? "Follow the room again" : "Use the \(nameOfMicrophone(micChoice)) again")
  }
  var roomNotice: Notice? {
    if on, !deadEnd.isEmpty, let speaker = mainSpeaker {
      return Notice(
        id: "speaker",
        text: "Your Mac plays into \(deadEnd). That\u{2019}s a microphone, so nobody hears it except for Claude.",
        button: "Use the \(speaker.name)")
    }
    if on, target == Tile.elsewhere {
      let name = live ? Device.normalOutput?.name : nil
      return Notice(
        id: "elsewhere",
        text:
          "You picked \(name ?? "another output") on your Mac, so Claude plays there. Choose a room to bring it back.",
        button: "")
    }
    guard on, follow, staysPut else { return nil }
    return Notice(
      id: "follow", text: "You picked the room yourself, so Claude no longer moves with you.",
      button: "Move with me again")
  }
  /// The button was clicked.
  func act(on notice: String) {
    switch notice {
    case "setup": setUp()
    case "cable":
      if live { cable?.letThrough() }
      isCableMuted = false
    case "mic":
      picker.clicked()
      picked = Choice()
    case "speaker":
      guard live, !deadEnd.isEmpty, let speaker = mainSpeaker else { return }
      speakerChoosing.weChoose(speaker.uid)
      Device.normalOutput = speaker
    case "follow": staysPut = false
    default: break
    }
  }

  /// Chooses this app in every Claude that doesn't use it yet, one after the other.
  private func setUp() {
    let all = strangers.filter { !onCall.contains($0) }, before = NSWorkspace.shared.frontmostApplication
    guard live, settingUp.isEmpty, let first = all.first else { return }
    setUpProblem = ""
    settingUp = first
    pressing += 1  // a waiting message steps aside for it
    ClaudeButton.queue.async {
      for name in all { self.chooseUs(in: name) }
      if let before { ClaudeButton.show(before.processIdentifier) }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self.pressing -= 1
          self.settingUp = ""
        }
      }
    }
  }
  /// Not on the main thread.
  private nonisolated func chooseUs(in name: String) {
    func onMain<T: Sendable>(_ work: @MainActor () -> T) -> T {
      DispatchQueue.main.sync { MainActor.assumeIsolated(work) }
    }
    let pid = onMain {
      settingUp = name
      return apps.open()[name]
    }
    guard let pid else { return }
    ClaudeButton.show(pid)
    let outcome = ClaudeButton.choose(microphone: OwnMicrophone.name, in: pid)
    let isOpen = ClaudeButton.note == "open"
    onMain {
      let title = names.title(name)
      LogFile.add("choose Room Follow in \(name): \(outcome.rawValue)\(isOpen ? ", its menu is still open" : "")")
      if isOpen { note("Click anywhere in \(title) to close its menu.") }
      switch outcome {
      case .pressed:
        regulars.choose(name)
        keep("regulars", regulars.names.sorted())
      case .notFound: setUpProblem = "Open a chat in \(title) first, then try again."
      case .locked: setUpProblem = "Unlock your Mac first, then try again."
      default: setUpProblem = "That didn\u{2019}t work in \(title)."
      }
    }
  }

  // MARK: Who listens

  /// 20 times a second. Opens the microphone as soon as somebody listens, and closes it when nobody does any more.
  func watchListeners(at t: Double) {
    let isOurs = mic.running || t < closedAt + 1, wasHeard = demand.isHeard, offered = OwnMicrophone.offered(cable)
    let now = Demand.Look(
      isNeeded: claudeListens || voiceLearning != nil,
      isRunning: !isOurs && offered?.isRunning == true, isOurs: isOurs, isWatched: isVisible || remote.isOpen)
    switch demand.look(now, at: t) {
    case .same: break
    case .changed: demandChanged(wasHeard: wasHeard)
    case .ask:
      let answer = { @MainActor [weak self] (isHeard: Bool) in
        guard let self else { return }
        let wasHeard = demand.isHeard
        if demand.answer(isHeard, at: uptime()) == .changed { demandChanged(wasHeard: wasHeard) }
      }
      // Without BlackHole, nobody can.
      if let cable, let offered { OwnMicrophone.ask(cable, offered: offered, answer) } else { answer(false) }
    }
  }
  private func demandChanged(wasHeard: Bool) {
    let isNewCall = demand.isHeard && !wasHeard
    if isNewCall { cable?.letThrough() }  // it may have been muted since the last one
    applyMicrophone()
    if isNewCall { mic.callStarted() }
  }
  /// This app's window, or its panel in the menu bar. The icon there is a window, too, but a small one.
  private var isVisible: Bool {
    guard !isLocked, let windows = NSApp?.windows else { return false }
    return windows.contains { $0.frame.height > 200 && $0.isVisible && $0.occlusionState.contains(.visible) }
  }

  /// Once a second, and as soon as a Claude opens a microphone.
  func watchCallMicrophone(at t: Double) {
    let open = apps.microphones(), us = cable?.id ?? 0
    let listens = open.values.contains { $0.contains(us) }
    if claudeListens != listens { claudeListens = listens }
    let before = regulars.names
    regulars.look(open, calls: onCall, us: us, added: OwnMicrophone.since, at: t)
    if regulars.names != before {
      keep("regulars", regulars.names.sorted())
      LogFile.add("use \(OwnMicrophone.name): \(regulars.names.sorted().formatted())")
    }
    // It may be closed for a moment in the middle of a call.
    if onCall.isEmpty || !open.isEmpty {
      let used: [AudioObjectID] = onCall.isEmpty || claudeListens ? [] : open.values.flatMap { $0 }
      let direct = used.first { $0 == Device.normalInput?.id } ?? used.min()
      let name = direct.map { Device(id: $0).name } ?? ""
      if name != heardDirectly { heardDirectly = name }
    }
  }

  /// Once a second. Switched off in the middle of a call, this app takes its microphone away, and Claude goes on with the
  /// Mac's by itself. If it doesn't, somebody has to know.
  func watchHandover(at t: Double) {
    guard let (name, since) = handedOver else { return }
    guard !on, apps.isPlaying(name) else { return handedOver = nil }  // the call is over
    guard t - since > 2 else { return }  // it needs a moment
    if let next = apps.microphones()[name]?.first(where: { $0 != cable?.id }) {
      LogFile.add("\(name) goes on with the \(Device(id: next).name)")
    } else if t - since > 8 {
      LogFile.add("\(name) goes on without a microphone")
      callNote = "\(names.title(name)) may not hear you any more. If so, hang up and call again."
      noteUntil = t + 30
    } else {
      return
    }
    handedOver = nil
  }
}
