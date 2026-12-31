import AVFoundation
import CEngine
import Speech
import SwiftUI

/// The fast-moving part, so that only the meters redraw, not the whole window.
@MainActor final class Levels: ObservableObject {
  /// Claude, 0 to 1.
  @Published var claude: Float = 0
  /// The microphone, on the noise gate's scale.
  @Published var mic: Float = 0
  @Published var bands = [Float](repeating: 0, count: VoiceAnalysis.bandCount)
  @Published var pitch = 0.0

  /// The microphone is off.
  func clearMicrophone() {
    guard mic > 0 || pitch > 0 || bands.contains(where: { $0 > 0 }) else { return }
    mic = 0
    pitch = 0
    bands = bands.map { _ in 0 }
  }
  /// -70 to -10 dB as 0 to 1, like the noise gate's slider.
  nonisolated static func scale(_ level: Float) -> Float {
    max(0, min(1, (20 * log10(max(level, 1e-6)) + 70) / 60))
  }
}

struct Microphone: Identifiable, Equatable {
  let id, name: String
  /// Better left alone until somebody listens. One in headphones makes them sound like a phone, and an iPhone shows on
  /// its screen that this Mac has taken it.
  var isShy = false
}

/// Everything the window and the iPhone show, and everything they can change.
///
/// The extensions of this class do the work: +Rooms, +Microphone, +Calls, +iPhone and +Teaching.
@MainActor final class Model: ObservableObject {
  let levels = Levels()
  let router = Router(), mic = MicRoute(), transcript = Transcript(), remote: Remote

  // MARK: Rooms

  /// Moves Claude's voice, and passes the microphone on to Claude. Only a person switches it on, every time this app is
  /// opened. Until then it only shows what there is: it opens no microphone, changes nothing and presses nothing.
  @Published var on = false {
    didSet {
      guard live, on != oldValue else { return }
      picker.clicked()
      on ? begin() : end()
    }
  }
  /// Where Claude talks: `Tile.mainRoom`, a speaker's ID, or `Tile.iPhone`.
  @Published var target = ""
  @Published var tiles: [Tile] = []
  @Published var mainRoom: Room = setting(json: "mainRoom", Room()) { didSet { changed(mainRoom, from: oldValue) } }
  @Published var otherRoom: Room = setting(json: "otherRoom", Room()) { didSet { changed(otherRoom, from: oldValue) } }
  /// The speaker that is being connected, as a tile's ID.
  @Published var connecting = ""
  @Published var paused = false {
    didSet {
      guard paused != oldValue else { return }
      mic.paused = paused
      if let e = router.engine { rf_set_paused(e, paused) }
    }
  }
  /// The volume where Claude is now. nil if it can't be changed from here.
  @Published var volume: Double?
  /// Moves everything this Mac plays, not only Claude.
  @Published var everything = setting("everything", false) {
    didSet {
      keep("everything", everything)
      restart()
    }
  }
  @Published var problem = ""
  /// Something good to know that isn't a problem.
  @Published var remark = ""

  var speakers = Speakers()
  /// The place where Bluetooth hardly reaches, if Claude is there.
  var weakSignal = ""
  /// A speaker to move to as soon as it is there.
  var awaited: (id: String, until: Double)?
  /// The last speaker that wasn't the main room's. It stays ready, so that a tap moves Claude at once.
  var lastOther = setting("lastOther", "") { didSet { keep("lastOther", lastOther) } }
  /// For speakers without a volume of their own.
  var mainVolume = setting("mainVolume", 1.0) { didSet { keep("mainVolume", mainVolume) } }
  var phoneVolume = setting("phoneVol", 1.0) { didSet { keep("phoneVol", phoneVolume) } }
  var restarts = 0
  var speakerChoosing = Choosing()
  /// The Mac plays into BlackHole or this app's microphone, by this name. Nobody hears that except for Claude.
  @Published var deadEnd = ""

  // MARK: Microphone

  static let followsRoom = "auto"
  /// `followsRoom`, a microphone's ID, or `Tile.iPhone` for the one in the iPhone app.
  @Published var micChoice = setting("micChoice", Model.followsRoom) {
    didSet {
      keep("micChoice", micChoice)
      applyMicrophone()
    }
  }
  /// The microphone somebody picked in macOS after that. It counts until they choose one here, or send Claude to another
  /// room.
  @Published var picked = setting(json: "picked", Choice()) {
    didSet {
      keep(json: "picked", picked)
      applyMicrophone()
    }
  }
  var microphoneSetting = MicrophoneSetting(pickedByHand: setting("pickedByHand", "")), seen = LastSeen()
  /// BlackHole, if it is installed.
  var cable: Device?
  var demand = Demand(), closedAt = -Double.infinity
  /// Claude uses this app's microphone right now.
  @Published var claudeListens = false
  /// The Claude apps that have been told to.
  @Published var regulars = Regulars(Set(setting("regulars", [String]())))
  /// The one that is being told right now.
  @Published var settingUp = ""
  /// Why that didn't work the last time.
  @Published var setUpProblem = ""
  /// The microphone of a call that doesn't go through this app.
  @Published var heardDirectly = ""
  /// The call that was on when this app was switched off, and when that was.
  var handedOver: (name: String, at: Double)?
  @Published var microphones: [Microphone] = []
  /// The Mac's own, and the one that all other apps use.
  var builtInMicrophone = "", normalMicrophone = ""
  /// The one Claude hears right now.
  @Published var micName = ""
  @Published var micProblem = ""
  @Published var needsBlackHole = false
  /// It sends nothing at all, although it is there. Somebody may have muted it.
  @Published var isMuted = false
  /// Somebody has muted BlackHole, so nothing gets through to Claude.
  @Published var isCableMuted = false
  /// Sound is getting through to Claude.
  @Published var hearing = false
  /// Who is talking, once voices have been learned.
  @Published var who = ""
  @Published var gain = setting("gain", 0.0) {
    didSet {
      keep("gain", gain)
      applyGates()
    }
  }
  static let gateOff = -70.0
  @Published var gate = setting("gate", Model.gateOff) {
    didSet {
      keep("gate", gate)
      applyGates()
    }
  }
  @Published var byName = setting("byName", false) {
    didSet {
      keep("byName", byName)
      byName ? askForSpeechRecognition() : applyMicrophone()
    }
  }
  @Published var onlyMe = setting("onlyMe", false) {
    didSet {
      keep("onlyMe", onlyMe)
      applyMicrophone()
      if onlyMe && !knowsMe { learnVoice() }
    }
  }
  /// Takes Claude's own voice out of the microphone when it talks in the other room.
  @Published var removesEcho = setting("removesEcho", true) {
    didSet {
      keep("removesEcho", removesEcho)
      updateEcho()
    }
  }
  /// Tells Claude when a friend has talked whose voice it knows. That goes into the microphone, between my own words, so
  /// it is off until somebody wants it.
  @Published var introduces = setting("introduces", false) {
    didSet {
      keep("introduces", introduces)
      applyGates()
    }
  }
  /// How far it has come with learning a voice, 0 to 1. nil when it isn't learning one.
  @Published var voiceLearning: Double?
  /// Whose voice it is learning. nil for my own.
  @Published var learningFriend: String?
  var learnsUntil = 0.0
  @Published var knowsMe = false
  @Published var friends: [String] = []

  /// The iPhone app is connected.
  @Published var phoneConnected = false
  let phoneEar = PhoneEar()
  var picker = MicPicker()
  /// The microphones it listens to on the side, to find out whether they work.
  var auditions: [String: Audition] = [:]
  /// The iPhone's own microphone in macOS, if there is one.
  var iPhoneMicrophone = ""
  var echoIsFor: (OpaquePointer, OpaquePointer)?

  // MARK: Calls

  /// Which Claude apps are open, and which are on a call. Newest call last.
  @Published var claudes: [String] = []
  @Published var onCall: [String] = []
  @Published var names = ClaudeNames()
  @Published var callNote = ""
  @Published var canPress = ClaudeButton.allowed
  /// Two calls hear each other, and both answer.
  @Published var oneCall = setting("oneCall", false) {
    didSet {
      keep("oneCall", oneCall)
      if oneCall && !canPress { ClaudeButton.ask() }
    }
  }
  /// What you say on a call goes in at once, even while Claude is busy with something else.
  @Published var sendNow = setting("sendNow", false) {
    didSet {
      keep("sendNow", sendNow)
      if sendNow && !canPress { ClaudeButton.ask() }
      if sendNow != oldValue { readFromStart() }
    }
  }
  /// Nobody can press Claude's buttons while this Mac is locked.
  @Published var staysUnlocked = setting("staysUnlocked", false) { didSet { keep("staysUnlocked", staysUnlocked) } }
  var isLocked = false
  let apps = ClaudeApps(), claudeLog = ClaudeLog()
  var waiting = WaitingMessages(app: ClaudeLog.owner), rule = OneCall()
  var sending = false, pressing = 0, keptAwake = [pid_t](), lately: [String: Double] = [:], noteUntil = 0.0

  // MARK: Moving by itself

  @Published var follow = setting("follow", false) {
    didSet {
      keep("follow", follow)
      if follow { staysPut = false }
    }
  }
  /// It moved by itself until somebody picked a room. Now it waits until they want it to move again.
  @Published var staysPut = setting("staysPut", false) { didSet { keep("staysPut", staysPut) } }
  @Published var spots: [String: Spot] = setting(json: "signals", [:])
  /// The room it is learning, and for how many more seconds.
  @Published var teaching = ""
  @Published var countdown = 0
  let tracker = Tracker()
  var decider = RoomDecider()
  var readings: [String: [Double]] = [:], mainReadings: [String: [Double]] = [:]

  // MARK: Life

  let live: Bool
  private var timer: Timer?, awake: NSObjectProtocol?, ticks = 0
  private var lastClaude = 0.0

  /// `live`: false only draws. It listens to nothing, and nobody can connect.
  init(live: Bool = true) {
    self.live = live
    remote = Remote(key: live ? nil : "sample")
    knowsMe = !mic.voice.prints.isEmpty
    friends = mic.voice.friends.map(\.name)
    applyGates()
    guard live else { return }
    OwnMicrophone.remove()  // it may be left over from a Mac that lost its power
    catchUp()
    wire()
    refresh()
    target = firstPlace
    remote.start(port: Hooks.port ?? Wire.port)
    // macOS puts an app without sound or window to sleep, and then the iPhone finds nobody.
    awake = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep, reason: "The iPhone app talks to this Mac")
  }

  private func wire() {
    remote.state = { [weak self] in MainActor.assumeIsolated { self?.phoneState() ?? [:] } }
    remote.act = { [weak self] command in MainActor.assumeIsolated { self?.phoneAsks(command) } }
    remote.onChange = { [weak self] in MainActor.assumeIsolated { self?.phoneChanged() } }
    remote.onMic = { [mic, phoneEar] sound in
      phoneEar.hear(sound)
      mic.feedPhone(sound)
    }
    router.onStop = { [weak self] in
      MainActor.assumeIsolated {
        self?.remote.stopSpeaker()
        self?.updateEcho(stopping: true)
      }
    }
    transcript.speaker = { [weak self] in
      MainActor.assumeIsolated { self?.mic.speaker ?? "You" }
    }
    tracker.onSample = { [weak self] in self?.heardSignal($0, $1) }
    CA.onDevicesChanged { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    // A window may have come into view.
    for change in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
      NSWorkspace.shared.notificationCenter.addObserver(forName: change, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.waiting.hurry(at: uptime()) }
      }
    }
    let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func begin() {
    transcript.you.start()
    transcript.claude.start()
    readFromStart()
    restart()
    AVCaptureDevice.requestAccess(for: .audio) { _ in
      DispatchQueue.main.async { MainActor.assumeIsolated { self.applyMicrophone() } }
    }
  }
  /// Also in the middle of a call. That goes on with the Mac's own speaker and microphone.
  private func end() {
    if claudeListens, let name = onCall.last { handedOver = (name, uptime()) }
    paused = false
    voiceLearning = nil
    learningFriend = nil
    mic.stopLearning()
    transcript.stop()
    router.stop()
    applyMicrophone()
    leaveCallsAlone()
    tracker.stop()
    teaching = ""
    awaited = nil
    connecting = ""
    problem = ""
    levels.claude = 0
    hearing = false
    claudeListens = false
    heardDirectly = ""
    who = ""
  }
  /// Leaves everything the way it was before.
  func shutdown() {
    on = false
    rememberForNextTime()
    ClaudeButton.release()
  }

  /// 20 times a second.
  private func tick() {
    ticks += 1
    let t = uptime()
    if ticks % 3 == 0 { remote.push() }
    if ticks % 20 == 0 {
      watchCalls(at: t)
      watchHandover(at: t)
      showVolume()
    }
    if ticks % 40 == 0 { refresh() }
    if on { work(at: t) }
  }
  private func work(at t: Double) {
    listen(at: t)
    watchListeners(at: t)
    if ticks % 3 == 0, apps.startedListening() {
      watchCallMicrophone(at: t)
      mic.callStarted()
    }
    if ticks % 5 == 0 {
      pickMicrophone(at: t)
      followSignals(at: t)
    }
    if ticks % 10 == 0 { sendWaiting(at: t) }
    if ticks % 20 == 0 {
      actOnCalls(at: t)
      watchCallMicrophone(at: t)
      teachSecond()
      if voiceLearning != nil, t > learnsUntil { giveUpLearning() }
    }
    if ticks % 100 == 0 { report() }
    if ticks % 1200 == 400 { checkSignal() }
  }

  /// The meters, the noise gate and the transcript.
  private func listen(at t: Double) {
    if let e = router.engine {
      let level = rf_get_stats(e).level
      if abs(level - levels.claude) > 0.004 { levels.claude = level }
      if level > 0.004 { lastClaude = t }
    }
    if let m = router.monitor { transcript.claude.feed(m, rate: router.rate) }
    if let m = mic.heardByClaude, !paused { transcript.you.feed(m, rate: mic.rate) }
    if mic.running {
      // From another room, Claude's voice comes back a good deal later. Once it is taken out, there is nothing to
      // wait for.
      let mayHearClaude = t - lastClaude < (isMain ? 0.6 : 1.2) && mic.echo?.found != true
      mic.tick(claudeTalking: mayHearClaude)
      if ticks % 2 == 0 {
        levels.bands = mic.bands
        levels.mic = Levels.scale(mic.level)
        if levels.pitch != mic.pitch { levels.pitch = mic.pitch }
      }
      if voiceLearning != nil { voiceLearning = mic.learned }
      let person = knowsMe ? mic.speaker ?? "" : ""
      if person != who { who = person }
      let isHeard = mic.isOpen && claudeListens && !isMuted && !isCableMuted
      if hearing != isHeard { hearing = isHeard }
    }
    remote.meter(levels.bands, me: mic.level, claude: paused ? 0 : levels.claude, pitch: levels.pitch)
  }

  /// One sentence on what is going on.
  var status: String {
    if paused {
      return heardDirectly.isEmpty
        ? "Paused. Claude can\u{2019}t hear you." : "Claude is quiet. It still hears you through the \(heardDirectly)."
    }
    if voiceLearning != nil {
      return learningFriend.map { "Only \($0) talks now, for 10 seconds" }
        ?? "Keep talking normally, just you, for 10 seconds"
    }
    if !heardDirectly.isEmpty {
      return "Claude hears you through the \(heardDirectly)"
        + (strangers.isEmpty ? " until this call is over. The next one follows the room." : ".")
    }
    if live, !mic.running {
      let best = fitting.first ?? "", name = nameOfMicrophone(best)
      return waitsForCall(best) ? "You\u{2019}ll see your voice once Claude listens, through the \(name)." : ""
    }
    if isMuted { return "Your microphone is silent. Is the \(micName) muted?" }
    if isCableMuted { return "Claude can\u{2019}t hear you." }
    if !claudeListens { return "Claude isn\u{2019}t listening. This is your voice through the \(micName)." }
    if hearing { return "Claude is listening through the \(micName)" }
    return byName ? "Say \u{201C}Claude\u{201D} to talk" : "Waiting for your voice, through the \(micName)"
  }

  /// One line every 5 seconds.
  private func report() {
    guard let e = router.engine else { return }
    let s = rf_get_stats(e)
    let echo = mic.echo.map {
      let s = $0.stats
      return s.found ? "\(Int(s.delay))ms/-\(Int(s.removed))dB" : "looking"
    }
    LogFile.add(
      "in=\(here?.name ?? "?") mic=\(micName) open=\(hearing) gate=\(Int(gate)) echo=\(echo ?? "off")"
        + " dropouts=\(s.underruns) overruns=\(s.overruns) fill=\(Int(s.fill)) ppm=\(Int(s.ppm))"
        + " mic-gaps=\(mic.gaps) restarts=\(restarts)")
  }
}
