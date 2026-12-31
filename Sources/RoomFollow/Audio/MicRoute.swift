import AVFoundation
import Accelerate
import CEngine
import CoreAudio

/// Real microphone, echo removal, volume, gate, then BlackHole. Claude hears that as `OwnMicrophone`.
///
/// All times in here are counted in microphone frames, so that tests can run faster than real time.
final class MicRoute {
  // MARK: Settings

  var gainDb = 0.0 { didSet { mic.map(applyGain) } }
  /// The noise gate, in dB. What is quieter, or isn't a voice, never reaches Claude. nil is off.
  var gateDb: Double? { didSet { if (gateDb == nil) != (oldValue == nil) { reset() } } }
  /// Only the person whose voice it has learned gets through.
  var onlyMe = false { didSet { if onlyMe != oldValue { reset() } } }
  /// Nothing gets through until someone says Claude's name.
  var byName = false { didSet { if byName != oldValue { reset() } } }
  var paused = false {
    didSet {
      guard paused != oldValue else { return }
      reset()
      if paused { leaving?.shut() }
      // The iPhone app has sent nothing in the meantime, and needs a moment to start again.
      if !paused, line?.uid == Tile.iPhone { line?.pulse.startOver(since: uptime() + 2) }
    }
  }
  /// Tells Claude when a friend has talked.
  var introduces = false { didSet { if introduces { prepareIntroductions() } } }

  // MARK: What it knows

  let voice = VoiceID()
  private(set) var isOpen = false
  private(set) var level: Float = 0
  private(set) var bands = [Float](repeating: 0, count: VoiceAnalysis.bandCount)
  private(set) var pitch = 0.0
  /// Who is talking, going by the last two seconds. nil until it has heard enough to say.
  private(set) var person: VoiceID.Person?
  /// Who is talking, going by all they have said since the last pause.
  private var talker: VoiceID.Answer?
  private var heard: [[Float]] = []
  /// Whose words these are, for the transcript. In doubt they are mine, as most are, unless only mine may get through.
  var speaker: String? {
    guard let person, let talker else { return nil }
    if onlyMe { return person.title }
    return (talker.person == .stranger ? .me : talker.person).title
  }
  /// How far it has come with learning a voice, 0 to 1.
  private(set) var learned = 0.0

  // MARK: The way through

  private var line: MicLine?
  /// The one before. Claude hears it until the new one has started.
  private weak var leaving: MicLine?
  /// The iPhone's sound arrives on its own thread.
  private let lock = NSLock()
  private(set) var rate = 48000.0
  private(set) var echo: EchoRemover?
  var mic: OpaquePointer? { line?.mic }
  var heardByClaude: OpaquePointer? { line?.heardByClaude }
  var uid: String { line?.uid ?? "" }
  var running: Bool { line != nil }
  var isOutdated: Bool { line?.isOutdated == true }
  /// Gaps in what Claude heard since the microphone started.
  var gaps: Int { line?.gaps ?? 0 }

  /// Listens through `device` from now on, or through the iPhone app if it is nil. If that fails, nothing changes.
  /// `patience`: how many seconds it may take until sound comes in.
  func start(_ device: Device?, patience: Double = 0) throws {
    guard let cable = Device.blackHole else { throw Problem("BlackHole isn't installed") }
    if let device, device.leadsToClaude {
      throw Problem("\(device.name) has BlackHole in it, and Claude would hear itself. Pick another microphone.")
    }
    let new = try MicLine(device, to: cable)
    applyGain(to: new.mic)
    do {
      try new.open()
    } catch {
      new.close()
      throw error
    }
    new.pulse = Pulse(since: uptime() + patience)
    change(to: new)
  }
  /// Also in the middle of a sentence, or of a conversation: nobody has to say the name again.
  func change(to new: MicLine) {
    let wasOpen = isOpen, goesOn = running && inConversation
    let hello = mic.map { seconds(from: rf_mic_now($0), to: helloUntil) } ?? 0
    leaving = line
    stop(for: new)
    take(new)
    inConversation = goesOn
    if hello > 0 { return sayHello(for: hello) }
    guard wasOpen, soft || goesOn else { return }
    lastVoice = 1  // so the noise gate stays open for another second
    open()
  }
  private func take(_ new: MicLine) {
    lock.withLock { line = new }
    rate = new.rate
    naps = slept()
    reset()
  }
  /// For a microphone that has sent nothing for a long time.
  func restart(patience: Double) {
    line?.restart()
    line?.pulse.startOver(since: uptime() + patience)
  }

  /// `next` takes over, if there is one.
  func stop(for next: MicLine? = nil) {
    removeEcho(of: nil, rate: 0)
    name.stop()
    if learning != nil { learning = [] }  // the next microphone starts over
    forgetTalker()
    talkStart = nil
    introduced = nil
    // These count the frames of this microphone. The next one starts at 0.
    (lastTalk, lastMe, lastClaude, nextCheck) = (0, 0, 0, 0)
    isOpen = false
    let old = lock.withLock {
      defer { line = nil }
      return line
    }
    old?.close(after: next)
  }

  /// Sound from the iPhone app. Any thread.
  func feedPhone(_ sound: [Float]) {
    lock.withLock { if let line, line.uid == Tile.iPhone { line.hear(sound) } }
  }

  /// Takes Claude's voice out of the microphone from now on. `speakers` is the engine that plays it; nil stops it.
  func removeEcho(of speakers: OpaquePointer?, rate speakerRate: Double) {
    echo?.stop()
    echo = nil
    if let speakers, let m = mic {
      echo = EchoRemover(speakers: speakers, rate: speakerRate, mic: m, micRate: rate)
    }
  }

  private func applyGain(to mic: OpaquePointer) { rf_mic_set_gain(mic, Float(pow(10, gainDb / 20))) }

  private var naps = slept()
  /// How this microphone is doing. Ask a few times a second.
  func pulse(at t: Double) -> Pulse {
    guard let line else { return Pulse() }
    if slept() > naps + 1 {  // the Mac has just woken up, and so has the microphone
      naps = slept()
      line.pulse.startOver(since: t + 2)
    }
    // When a room is very quiet, the iPhone app sends exact zeros.
    line.pulse.look(at: line.mic, t, zerosCount: line.uid == Tile.iPhone)
    return line.pulse
  }

  // MARK: The gate

  private let name = NameListener()
  private var talkStart: UInt64?, lastTalk: UInt64 = 0, lastMe: UInt64 = 0, nextCheck: UInt64 = 0
  private var nameSaid: UInt64?, lastClaude: UInt64 = 0
  /// The name was said, and since then it hasn't been quiet for long.
  private var inConversation = false
  /// Claude has heard everything up to here. Opening the gate must not play it again.
  private var heardUntil: UInt64 = 0
  private var ticks = 0, voicedRun = 0, lastVoice: UInt64 = 0
  /// How loud the room is when nobody talks.
  private var floor: Float = 0.002
  private var testing = false

  /// The noise gate only turns the room down between words. It never cuts, replays or shifts sound, because Claude's
  /// own echo removal needs one unbroken stream that is always equally late.
  private var soft: Bool { gateDb != nil && !byName && !onlyMe && !paused }
  static let closed: Float = 0.06  // -24 dB
  private var free: Bool { gateDb == nil && !byName && !onlyMe && !paused }

  init() { name.onName = { [weak self] in if self?.nameSaid == nil { self?.nameSaid = $0 } } }

  private func reset() {
    helloUntil = 0
    voicedRun = 0
    lastVoice = 0
    name.stop()
    nameSaid = nil
    inConversation = false
    heardUntil = 0
    forgetTalker()
    talkStart = nil
    if onlyMe || !voice.prints.isEmpty { voice.warm() }
    if introduces { prepareIntroductions() }
    free ? open() : shut()
  }
  private func open(from: UInt64? = nil) {
    guard let m = mic else { return }
    isOpen = true
    rf_mic_soft(m, soft ? 1 : -1)
    if !soft { rf_mic_open(m, max(from ?? rf_mic_now(m), heardUntil)) }
  }
  private func shut() {
    guard let line else { return }
    if isOpen { heardUntil = rf_mic_now(line.mic) }
    isOpen = false
    soft ? rf_mic_soft(line.mic, Self.closed) : line.shut()
  }

  // Claude checks at the start of a call that the microphone works. A closed gate would look like a muted one.
  private var helloUntil: UInt64 = 0
  func callStarted() { sayHello(for: byName || onlyMe ? 1.5 : 4) }
  private func sayHello(for seconds: Double) {
    guard let m = mic, !paused, !free else { return }
    helloUntil = rf_mic_now(m) + frames(seconds)
    if !isOpen { open() }
  }

  /// Called 20 times a second on the main thread. `claudeTalking` is true while the microphone may be hearing Claude.
  func tick(claudeTalking: Bool) {
    guard let m = mic else { return }
    let now = rf_mic_now(m)
    level = rf_mic_level(m)
    analyze(m, now)
    // Claude isn't background noise.
    if level < floor { floor += 0.2 * (level - floor) } else if !claudeTalking { floor += 0.004 * (level - floor) }

    let gate = gateDb.map { Float(pow(10, $0 / 20)) } ?? 0
    let voiced = !claudeTalking && level > max(gate, floor * 2.5) && pitch > 0
    voicedRun = voiced ? min(voicedRun + (level > 2 * gate ? 2 : 1), 6) : max(0, voicedRun - ticks % 2)
    ticks += 1
    if voicedRun >= 3 || claudeTalking { lastVoice = now }

    let talking = !claudeTalking && level > max(0.004, floor * 3, gate)
    if talking {
      if talkStart == nil {
        talkStart = now > frames(0.3) ? now - frames(0.3) : 0
        forgetTalker()
        nextCheck = now + frames(1.1)
      }
      lastTalk = now
    }
    if learning != nil { learn(talking, now) }
    if now < helloUntil { return }
    if helloUntil > 0 {
      helloUntil = 0
      if (byName || onlyMe) && !inConversation && person != .me && nameSaid == nil && isOpen { shut() }
    }
    if soft {
      let want = lastVoice > 0 && seconds(from: lastVoice, to: now) < 1
      if want != isOpen { want ? open() : shut() }
    }
    guard !paused else { return }
    let ended = talkStart != nil && seconds(from: lastTalk, to: now) > 0.6
    if onlyMe || !voice.prints.isEmpty { askWho(now, ended) }
    if introduces { introduce(m, now, claudeTalking) }
    if byName || onlyMe { decide(m, now, claudeTalking) }
    if ended { talkStart = nil }
  }

  /// The two strict gates: silence until the right person, or the name, opens them.
  private func decide(_ m: OpaquePointer, _ now: UInt64, _ claudeTalking: Bool) {
    if claudeTalking { lastClaude = now }
    if byName && nameSaid == nil && !inConversation && !testing { name.feed(m, rate: rate) }
    if let said = nameSaid {  // the name opens the gate, once we know who said it
      if !onlyMe || person == .me {
        inConversation = true
        lastMe = max(lastMe, now)
        if !isOpen { open(from: said) }
        nameSaid = nil
      } else if seconds(from: said, to: now) > (person == nil ? 6 : 2.5) {
        nameSaid = nil
      }
    }
    if byName && inConversation {
      inConversation = seconds(from: max(onlyMe ? lastMe : lastTalk, lastClaude), to: now) < 8
    }
    guard isOpen, rf_mic_lag(m) < 0.06 else { return }  // it hasn't caught up with the present yet
    let someoneElse = onlyMe && person != nil && person != .me
    let quiet = byName ? !inConversation : seconds(from: lastTalk, to: now) > 1.5
    if someoneElse || quiet { shut() }
  }

  /// Compares the last seconds of talking with the voices it knows.
  private func askWho(_ now: UInt64, _ ended: Bool) {
    // Something short is over before the first look. Then look as soon as it goes quiet.
    let short = person == nil && seconds(from: lastTalk, to: now) > 0.2
    guard let start = talkStart, !voice.busy, now >= nextCheck || short else { return }
    let end = min(now, lastTalk + frames(0.1))
    let from = max(start, end > frames(2.2) ? end - frames(2.2) : 0)
    nextCheck = now + frames(0.8)
    guard seconds(from: lastTalk, to: now) < 0.3 || ended, let sound = copy(from, end) else { return }
    voice.check(sound, rate, wait: testing) { [weak self, line] print in
      // If the microphone has changed in the meantime, `end` means nothing any more.
      guard let self, let print, !paused, line === self.line else { return }
      heard = VoiceID.sinceLastChange(heard + [print])
      person = voice.answer([print]).person
      talker = voice.answer(heard)
      guard person == .me else { return }
      lastMe = end
      if onlyMe && (!byName || inConversation) && !isOpen { open(from: start) }
    }
  }

  private func forgetTalker() {
    person = nil
    talker = nil
    heard = []
  }

  // MARK: Telling Claude who it was

  private let introductions = Introductions()
  /// Who it told Claude about last, and when.
  private var introduced: (person: VoiceID.Person, at: UInt64)?
  /// For the tests: everybody it told Claude about.
  private(set) var told: [VoiceID.Person] = []

  /// The words have to be ready before they are needed.
  func prepareIntroductions() {
    guard rate > 0, !testing, !voice.prints.isEmpty else { return }
    for friend in voice.friends { _ = introductions.line(.friend(friend.name), rate: rate) }
  }
  /// "That was Sam", in the pause after Sam has talked, while Claude still waits for more. Better nothing than a wrong
  /// name, and not after every breath. The last two seconds alone have to sound like Sam, too: if I have just taken over,
  /// the time before that still outweighs me.
  private func introduce(_ m: OpaquePointer, _ now: UInt64, _ claudeTalking: Bool) {
    guard isOpen, !claudeTalking, let talker, talker.isSure, talker.person == self.person, rf_mic_lag(m) < 0.06
    else { return }
    let person = talker.person
    let pause = seconds(from: lastTalk, to: now)
    guard pause > 0.35, pause < 0.6, seconds(from: talkStart ?? now, to: lastTalk) > 0.8 else { return }
    if let introduced, introduced.person == person, seconds(from: introduced.at, to: now) < 5 { return }
    if !testing {
      guard let line = introductions.line(person, rate: rate) else { return }
      rf_mic_say(m, line)
    }
    introduced = (person, now)
    told.append(person)
  }

  private func frames(_ seconds: Double) -> UInt64 { UInt64(seconds * rate) }
  private func seconds(from: UInt64, to: UInt64) -> Double { to > from ? Double(to - from) / rate : 0 }
  private func copy(_ from: UInt64, _ to: UInt64) -> [Float]? {
    guard let m = mic, to > from else { return nil }
    var sound = [Float](repeating: 0, count: Int(to - from))
    return rf_mic_copy(m, from, UInt32(to - from), &sound) ? sound : nil
  }

  private func analyze(_ m: OpaquePointer, _ now: UInt64) {
    let count = UInt64(VoiceAnalysis.frames)
    var sound = [Float](repeating: 0, count: Int(count))
    guard now > count, rf_mic_copy(m, now - count, UInt32(count), &sound) else { return }
    let v = VoiceAnalysis(sound, rate: rate)
    for i in bands.indices { bands[i] = max(v.bands[i], bands[i] * 0.8) }
    pitch = v.pitch
  }

  // MARK: Learning a voice

  private var learning: [Float]?, learningFriend: String?, onLearned: ((Bool) -> Void)?

  /// Collects 10 seconds of talking. `friend` is a name, or nil for my own voice.
  func learnVoice(friend: String?, _ done: @escaping (Bool) -> Void) {
    learningFriend = friend
    learning = []
    learned = 0
    onLearned = done
  }
  func stopLearning() {
    learning = nil
    onLearned = nil
  }
  private func learn(_ talking: Bool, _ now: UInt64) {
    if talking, let sound = copy(now > frames(0.05) ? now - frames(0.05) : 0, now) { learning! += sound }
    learned = min(1, Double(learning!.count) / rate / 10)
    guard learned >= 1, let sound = learning else { return }
    learning = nil
    voice.learn(sound, rate, mic: uid, friend: learningFriend) { [onLearned] in onLearned?($0) }
    onLearned = nil
  }

  // MARK: For the tests

  /// The same gate, fed from memory, as fast as it goes. Times are in seconds, `nameAt` in frames. From `change` on, the
  /// sound comes in through another microphone.
  func simulate(
    _ sound: [Float], rate: Double, nameAt: UInt64? = nil, call: Double? = nil, claudePlays: [Float]? = nil,
    change: Double? = nil
  ) -> [Float] {
    testing = true
    floor = 0.002
    told = []
    introduced = nil
    pretend(rate: rate)
    var out = [Float](repeating: 0, count: sound.count)
    let step = 256
    var i = 0, nextTick = 0
    func passed(_ frame: Double) -> Bool { Double(i) >= frame && Double(i - step) < frame }
    while i + step <= sound.count {
      sound.withUnsafeBufferPointer { from in
        out.withUnsafeMutableBufferPointer { to in
          rf_mic_process(mic!, from.baseAddress! + i, to.baseAddress! + i, UInt32(step))
        }
      }
      i += step
      if let nameAt, passed(Double(nameAt + frames(0.9))) { nameSaid = nameAt }
      if let call, passed(call * rate) { callStarted() }
      if let change, passed(change * rate) { self.change(to: try! MicLine(rate: rate)) }
      if i >= nextTick {
        let playing = claudePlays.map { $0[max(0, i - 800)..<i].contains { abs($0) > 0.02 } } ?? false
        tick(claudeTalking: playing)
        nextTick = i + Int(rate / 20)
      }
    }
    stop()
    return out
  }
  /// Runs without any device; `push` is the only thing it hears.
  func pretend(rate: Double) { take(try! MicLine(rate: rate)) }
  func push(_ sound: [Float]) {
    var unused = sound
    if let m = mic { rf_mic_process(m, sound, &unused, UInt32(sound.count)) }
  }
}
