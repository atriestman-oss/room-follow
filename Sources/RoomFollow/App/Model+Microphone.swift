import AVFoundation
import CoreAudio
import Speech

extension Model {
  // MARK: Which microphones there are

  func listMicrophones() {
    let all = Device.microphones
    // Using a room speaker's own microphone would turn its sound into that of a phone call.
    let rooms = Set([otherSpeaker, target].compactMap(Choice.bluetoothAddress))
    iPhoneMicrophone = Device.iPhoneMicrophone?.uid ?? ""
    let list = all.filter { !rooms.contains(Choice.bluetoothAddress($0.uid) ?? "") }
      .map { Microphone(id: $0.uid, name: $0.name, isShy: $0.isBluetooth || $0.uid == iPhoneMicrophone) }
    if list != microphones { microphones = list }
    builtInMicrophone = all.first(where: \.isBuiltIn)?.uid ?? ""
    normalMicrophone = Device.normalInput?.uid ?? ""
  }
  /// The microphone inside a Bluetooth speaker that belongs to one of the rooms.
  func isRoomSpeaker(_ microphone: String) -> Bool {
    guard let address = Choice.bluetoothAddress(microphone) else { return false }
    return [mainRoom, otherRoom].contains { Choice.bluetoothAddress($0.speaker.uid) == address }
  }

  private func find(_ choice: Choice) -> String? {
    if choice.uid == Tile.iPhone { return choice.uid }
    return choice.isEmpty
      ? nil : (microphones.first { $0.id == choice.uid } ?? microphones.first { $0.name == choice.name })?.id
  }

  /// What the menu shows as chosen.
  var chosenMicrophone: String { picked.isEmpty ? micChoice : picked.uid }
  /// It stays in the menu while it isn't connected.
  var missingMicrophone: Microphone? {
    let id = chosenMicrophone
    guard id != Self.followsRoom, id != Tile.iPhone || !remote.connected, !microphones.contains(where: { $0.id == id })
    else { return nil }
    let name = id == Tile.iPhone ? "iPhone app" : id == picked.uid ? picked.name : Device.uid(id)?.name
    return Microphone(id: id, name: "\(name ?? "Your microphone"), not connected")
  }

  /// The microphones that fit where Claude is, best first.
  var fitting: [String] { fitting(picked) }
  func fitting(_ picked: Choice) -> [String] {
    var list: [String] = []
    func add(_ id: String?) {
      guard let id, !id.isEmpty, !list.contains(id) else { return }
      if id == Tile.iPhone ? remote.connected : microphones.contains(where: { $0.id == id }) { list.append(id) }
    }
    if Device.uid(picked.uid) != nil { list.append(picked.uid) }
    if micChoice != Self.followsRoom { add(micChoice) }
    // In the other room it is the iPhone. Its own app comes first: it keeps sending while the iPhone is in somebody's
    // hand, when macOS gets nothing but silence from it.
    if target == Tile.iPhone || inOtherRoom {
      if target != Tile.iPhone { add(find(otherRoom.microphone)) }
      add(Tile.iPhone)
      add(iPhoneMicrophone)
    }
    add(find(mainRoom.microphone))
    add(normalMicrophone)
    add(builtInMicrophone)
    microphones.filter { $0.id != iPhoneMicrophone }.forEach { add($0.id) }
    return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? list : list.filter { $0 == Tile.iPhone }
  }
  /// A room speaker's own microphone isn't in the list. Whoever picks it in macOS has a shy one, too.
  private func isShy(_ id: String) -> Bool { id != Tile.iPhone && microphones.first { $0.id == id }?.isShy != false }
  func waitsForCall(_ id: String) -> Bool { !demand.isHeard && isShy(id) }
  /// The ones to listen to right now. None while nobody listens.
  private var wanted: [String] {
    guard on, demand.isHeard || demand.isWatched else { return [] }
    let fitting = fitting
    return fitting.first.map(waitsForCall) == false ? fitting.filter { !waitsForCall($0) } : []
  }

  // MARK: Picking one

  /// 4 times a second.
  func pickMicrophone(at t: Double) {
    if mic.isOutdated { use(mic.uid, at: t) }
    let pulse = mic.pulse(at: t), list = wanted
    if paused, mic.running {  // that needs no better one
      picker.wait(at: t)
      return listenOnTheSide(to: [])
    }
    var now = MicPicker.Look()
    now.fitting = list
    now.chosen = chosenMicrophone
    now.shy = Set(list.filter(isShy))
    now.iPhone = iPhoneMicrophone
    now.isMuted = { Device.uid($0)?.isMuted == true }
    now.isCovered = { [builtInMicrophone] in $0 == builtInMicrophone && Screen.isLidClosed }
    now.current = mic.uid
    now.pulse = pulse
    now.phoneSends = phoneEar.isAlive(at: t)
    now.tryouts = auditions.compactMapValues { $0.look(at: t) }
    let silence = mic.running ? pulse.silence(at: t) : 0
    switch picker.next(now, at: t) {
    case .stay: break
    case .use(let id): use(id, after: silence, at: t)
    case .restart:
      LogFile.add("\(micName) is stuck, so it starts again, after \(Self.short(silence)) s of silence")
      mic.restart(patience: patience(for: mic.uid))
    }
    listenOnTheSide(to: picker.trying)
    // Some send nothing for a moment while they start.
    let isMuted = mic.uid == now.current && picker.isQuiet(at: t) && silence > 1.5
    if isMuted != self.isMuted {
      self.isMuted = isMuted
      if isMuted { LogFile.add("\(micName) is silent, so somebody may have muted it") }
    }
  }
  func nameOfMicrophone(_ id: String) -> String {
    id == Tile.iPhone ? "iPhone" : microphones.first { $0.id == id }?.name ?? Device.uid(id)?.name ?? "microphone"
  }
  /// How many seconds it may take until sound comes in.
  private func patience(for id: String) -> Double { isShy(id) ? 4 : 0 }

  private func listenOnTheSide(to ids: [String]) {
    for (id, audition) in auditions where !ids.contains(id) || id == mic.uid {
      audition.stop()
      auditions[id] = nil
    }
    for id in ids where auditions[id] == nil && id != mic.uid {
      if let device = Device.uid(id) { auditions[id] = Audition(device, patience: isShy(id) ? 8 : 2) }
    }
  }

  private func use(_ id: String, after silence: Double = 0, at t: Double) {
    let device = Device.uid(id)
    guard id == Tile.iPhone || device != nil else { return picker.failed(id, at: t) }
    do {
      try mic.start(device, patience: patience(for: id))
      micName = nameOfMicrophone(id)
      micProblem = ""
      LogFile.add(
        "microphone: \(id == Tile.iPhone ? "iPhone, through its app" : micName)"
          + (silence > 1 ? ", after \(Self.short(silence)) s of silence" : ""))
      applyGates()
    } catch {
      picker.failed(id, at: t)
      micProblem = error.localizedDescription
    }
    updateEcho()
  }

  /// Right after something has changed, and every 2 seconds.
  func applyMicrophone() {
    guard live else { return }
    // In the middle of a call it only goes if somebody switches this app off, not because there is no microphone for a
    // moment.
    let fits = on && (!fitting.isEmpty || claudeListens)
    needsBlackHole = on && cable == nil
    if let cable, fits { OwnMicrophone.add(cable) } else { OwnMicrophone.remove() }
    guard cable != nil, !wanted.isEmpty || on && demand.isHeard && mic.running else {
      closeMicrophone()
      let isDenied = AVCaptureDevice.authorizationStatus(for: .audio) == .denied
      let problem = isDenied ? "Allow the microphone in System Settings, Privacy & Security" : "No microphone found"
      micProblem = !on || fits || needsBlackHole ? "" : problem
      return
    }
    // They only look at their voice now. That isn't worth headphones that sound like a phone.
    if mic.running, waitsForCall(mic.uid) { closeMicrophone() }
    pickMicrophone(at: uptime())
    checkCable()
    applyGates()
  }
  /// Whoever mutes BlackHole in the middle of a call may want it that way. But while this Mac plays into it, the volume
  /// keys change it, too, and that is only an accident.
  private func checkCable() {
    if mic.running, !deadEnd.isEmpty { cable?.letThrough() }
    let isMuted = mic.running && cable?.isMuted == true
    if isMuted != isCableMuted { isCableMuted = isMuted }
  }
  private func closeMicrophone() {
    if !on { demand = Demand() }
    listenOnTheSide(to: [])
    picker.rest()
    guard mic.running else { return }
    closedAt = uptime()
    LogFile.add("microphone closed: nobody listens")
    updateEcho(stopping: true)
    mic.stop()
    hearing = false
    isMuted = false
    isCableMuted = false
    micName = ""
    levels.clearMicrophone()
  }
  func applyGates() {
    mic.gainDb = gain
    mic.gateDb = gate > Self.gateOff ? gate : nil
    mic.onlyMe = onlyMe && knowsMe && voiceLearning == nil
    mic.byName = byName && SFSpeechRecognizer.authorizationStatus() == .authorized
    mic.introduces = introduces
  }

  // MARK: Echo

  /// Claude takes its own voice out of the microphone, but not when it comes back as late as it does from another room.
  func updateEcho(stopping: Bool = false) {
    let wanted = !stopping && on && removesEcho && !isMain && target != Tile.iPhone
    guard wanted, let speakers = router.engine, let ears = mic.mic else {
      if echoIsFor != nil { mic.removeEcho(of: nil, rate: 0) }
      echoIsFor = nil
      return
    }
    if let e = echoIsFor, e == (speakers, ears) { return }
    mic.removeEcho(of: speakers, rate: router.rate)
    echoIsFor = (speakers, ears)
  }

  // MARK: Voices

  /// Listens for 10 seconds. `friend` is a name, or nil for my own voice.
  func learnVoice(friend: String? = nil) {
    guard on, !fitting.isEmpty else {
      if !knowsMe { onlyMe = false }
      micProblem = on ? "No microphone found" : "Turn it on first, then it can learn your voice"
      return
    }
    voiceLearning = 0
    learningFriend = friend
    learnsUntil = uptime() + 60
    applyGates()
    mic.learnVoice(friend: friend) { ok in
      MainActor.assumeIsolated {
        self.voiceLearning = nil
        self.learningFriend = nil
        self.knowsMe = !self.mic.voice.prints.isEmpty
        self.friends = self.mic.voice.friends.map(\.name)
        if !self.knowsMe { self.onlyMe = false }
        if self.introduces { self.mic.prepareIntroductions() }
        self.applyGates()
        self.micProblem = ok ? "" : "I heard more than one voice. Try again somewhere quieter."
      }
    }
  }
  /// Nobody said enough. It must not keep the microphone open for that.
  func giveUpLearning() {
    mic.stopLearning()
    voiceLearning = nil
    learningFriend = nil
    if !knowsMe { onlyMe = false }
    applyGates()
    micProblem = "I didn\u{2019}t hear enough to learn that voice. Try again, and keep talking."
  }
  /// A name nobody has yet, for a friend who didn't give one.
  func freshName(_ wish: String?) -> String {
    let wish = wish?.trimmingCharacters(in: .whitespaces) ?? ""
    if !wish.isEmpty { return String(wish.prefix(40)) }
    return ["Friend"].first { !friends.contains($0) } ?? (2...).lazy.map { "Friend \($0)" }
      .first { !self.friends.contains($0) }!
  }
  func forgetFriends() {
    mic.voice.friends = []
    mic.voice.save()
    friends = []
  }

  func askForSpeechRecognition() {
    SFSpeechRecognizer.requestAuthorization { answer in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          if answer != .authorized {
            self.byName = false
            self.micProblem = "Allow speech recognition to use the name option"
          }
          self.applyMicrophone()
        }
      }
    }
  }
}
