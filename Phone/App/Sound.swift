import AVFoundation

/// Claude's voice out of this iPhone, and this iPhone's microphone back to the Mac.
final class Sound: @unchecked Sendable {
  struct Job: Equatable {
    var plays = false
    /// It plays through a room's speaker, not just for whoever holds this iPhone.
    var intoRoom = false
    /// The Mac wants to hear this iPhone's microphone.
    var listens = false
    /// The Mac may want it any moment. iOS doesn't let an app start its microphone in the background, so it already
    /// has to be on by then. Nothing is sent until the Mac asks.
    var staysReady = false
  }
  /// What has to be running for that.
  private enum Setup {
    case nothing
    /// Only Claude's voice, without a microphone.
    case speaker
    /// Speaker and microphone, just as they are. The Mac removes the echo. Both always run, so that nothing has to
    /// start when Claude or the microphone moves to this iPhone while it is locked.
    case room
    /// Claude talks right next to the microphone. Apple's own echo removal is made for that.
    case phoneCall
  }

  /// Both on the main thread.
  var onProblem: @MainActor (String) -> Void = { _ in }
  /// Another speaker was connected or disconnected.
  var onRoute: @MainActor () -> Void = {}
  /// Gets the microphone's sound, 10 ms at a time.
  var send: ((Data) -> Void)? {
    get { lock.withLock { _send } }
    set { lock.withLock { _send = newValue } }
  }

  private var job = Job(), setup = Setup.nothing, engine: AVAudioEngine?
  private let lock = NSLock()
  private var _send: ((Data) -> Void)?, listens = false
  /// Claude's voice on its way from the network to the speaker.
  private var speaker: OpaquePointer?, unused = [Float](repeating: 0, count: 4096)
  private var microphone: Microphone?
  private var watching: [NSObjectProtocol] = []

  var isBusy: Bool { engine != nil }
  /// iOS doesn't let an app start its microphone in the background, but one that is on may stay on.
  @MainActor var isInFront = true

  // MARK: The speaker this iPhone uses

  private static var output: AVAudioSessionPortDescription? {
    AVAudioSession.sharedInstance().currentRoute.outputs.first
  }
  static var speakerName: String {
    guard let output, ![.builtInSpeaker, .builtInReceiver].contains(output.portType) else { return "iPhone" }
    return output.portName
  }
  /// The Bluetooth speaker or headphones it is connected to.
  static var bluetoothSpeaker: (name: String, id: String)? {
    guard let output, [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains(output.portType) else { return nil }
    return (output.portName, output.uid)
  }

  init() {
    func when(_ name: Notification.Name, _ then: @escaping @MainActor (Sound, Notification) -> Void) {
      watching.append(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
          MainActor.assumeIsolated { if let self { then(self, note) } }
        })
    }
    when(AVAudioSession.interruptionNotification) { sound, note in
      let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      if kind == AVAudioSession.InterruptionType.ended.rawValue { sound.restartSoon() }
    }
    when(AVAudioSession.mediaServicesWereResetNotification) { sound, _ in sound.restartSoon() }
    when(.AVAudioEngineConfigurationChange) { sound, note in
      if note.object as? AVAudioEngine === sound.engine { sound.restartSoon() }
    }
    when(AVAudioSession.routeChangeNotification) { sound, _ in sound.onRoute() }
  }

  // MARK: What to do

  @MainActor func set(_ new: Job) {
    lock.withLock { listens = new.listens }
    guard new != job else { return }
    job = new
    if job.listens || job.staysReady, AVAudioApplication.shared.recordPermission == .undetermined {
      AVAudioApplication.requestRecordPermission { _ in DispatchQueue.main.async { self.start() } }
    }
    if wanted != setup || engine == nil { start() }
  }
  @MainActor private var wanted: Setup {
    let mayListen = AVAudioApplication.shared.recordPermission == .granted && (isInFront || microphone != nil)
    guard mayListen, job.listens || job.staysReady else { return job.plays ? .speaker : .nothing }
    return job.plays && !job.intoRoom ? .phoneCall : .room
  }
  /// The app is in front again. Now the microphone may start, and a phone call may have stopped everything.
  @MainActor func wake() {
    if wanted != setup || setup != .nothing && engine?.isRunning != true { start() }
  }
  @MainActor private func restartSoon() {
    guard setup != .nothing else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.start() }
  }

  // MARK: Starting and stopping

  private func stop() {
    engine?.stop()
    engine = nil
    microphone?.stop()
    microphone = nil
    let old = lock.withLock {
      defer { speaker = nil }
      return speaker
    }
    if let old { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rf_destroy(old) } }
  }

  @MainActor private func start() {
    let best = wanted  // has to be asked before the microphone stops
    var problem = start(best)
    // iOS can refuse the microphone in the background. Claude's voice goes on without it.
    if problem != nil, best != .speaker, job.plays { problem = start(.speaker) }
    let isDenied = job.listens && AVAudioApplication.shared.recordPermission == .denied
    onProblem(
      problem.map { "This iPhone\u{2019}s sound couldn\u{2019}t start. \($0)" }
        ?? (isDenied ? "Allow the microphone for Room Follow in Settings to talk through this iPhone." : ""))
  }
  /// What went wrong, if anything did.
  private func start(_ new: Setup) -> String? {
    stop()
    setup = new
    let session = AVAudioSession.sharedInstance()
    do {
      switch setup {
      case .nothing:
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        return nil
      case .speaker: try session.setCategory(.playback, options: .mixWithOthers)
      case .room:
        // Never the microphone of a Bluetooth speaker: that would turn its sound into that of a phone call.
        try session.setCategory(
          .playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
      case .phoneCall:
        try session.setCategory(
          .playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
      }
      try session.setPreferredSampleRate(48000)
      try session.setPreferredIOBufferDuration(0.01)
      try session.setActive(true)

      let engine = AVAudioEngine()
      if setup == .phoneCall { try engine.inputNode.setVoiceProcessingEnabled(true) }
      addSpeaker(to: engine, rate: session.sampleRate)
      if setup != .speaker { addMicrophone(to: engine) }
      engine.prepare()
      try engine.start()
      self.engine = engine
      return nil
    } catch {
      stop()
      return error.localizedDescription
    }
  }

  // MARK: Claude's voice

  /// 120 ms wait in between, so that a hiccup in the Wi-Fi isn't heard.
  private func addSpeaker(to engine: AVAudioEngine, rate: Double) {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
      let ring = rf_create(48000, rate, 5760)
    else { return }
    rf_set_position(ring, 1)
    rf_set_haste(ring, 0.1)  // for the Mac's echo removal, Claude has to be equally late all the time
    var stereo = [Float](repeating: 0, count: 16384)
    let source = AVAudioSourceNode(format: format) { silent, _, frames, output in
      let count = Int(frames)
      guard count * 2 <= stereo.count else {
        silent.pointee = true
        return noErr
      }
      rf_other(ring, &stereo, frames)
      for (channel, buffer) in UnsafeMutableAudioBufferListPointer(output).enumerated() {
        guard let to = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
        for i in 0..<count { to[i] = stereo[i * 2 + min(channel, 1)] }
      }
      return noErr
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    lock.withLock { speaker = ring }
  }
  /// From the network, on its own queue.
  func arrived(_ data: Data) {
    let mono = Wire.floats(data)
    lock.withLock {
      guard let speaker, mono.count <= 2048 else { return }
      rf_main(speaker, mono.flatMap { [$0, $0] }, &unused, UInt32(mono.count))
    }
  }

  // MARK: The microphone

  private func addMicrophone(to engine: AVAudioEngine) {
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, let ear = rf_mic_create(format.sampleRate) else { return }
    let sink = AVAudioSinkNode { _, _, input in
      rf_mic_try_abl(ear, input)
      return noErr
    }
    engine.attach(sink)
    engine.connect(engine.inputNode, to: sink, format: format)
    microphone = Microphone(ear, rate: format.sampleRate) { [weak self] sound in
      guard let self else { return }
      let send = self.lock.withLock { self.listens ? self._send : nil }
      send?(sound)
    }
  }

  /// Takes what the microphone heard from the audio thread, and hands it on in pieces of 10 ms at 48 kHz.
  private final class Microphone {
    private let ear: OpaquePointer, rate: Double, onSound: (Data) -> Void
    private let timer: DispatchSourceTimer
    private var read: UInt64 = 0, rest: [Float] = [], converter: AVAudioConverter?

    init(_ ear: OpaquePointer, rate: Double, onSound: @escaping (Data) -> Void) {
      self.ear = ear
      self.rate = rate
      self.onSound = onSound
      if rate != 48000, let from = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
        let to = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)
      {
        converter = AVAudioConverter(from: from, to: to)
      }
      timer = DispatchSource.makeTimerSource(
        flags: .strict, queue: DispatchQueue(label: "microphone", qos: .userInteractive))
      timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
      timer.setEventHandler { [weak self] in self?.pass() }
      timer.resume()
    }
    func stop() {
      timer.cancel()
      let ear = ear
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { rf_mic_destroy(ear) }
    }

    private func pass() {
      let now = rf_mic_now(ear)
      if now > read + UInt64(rate) { read = now - UInt64(rate / 100) }  // it was asleep
      guard now > read else { return }
      var sound = [Float](repeating: 0, count: Int(now - read))
      let isThere = rf_mic_copy(ear, read, UInt32(sound.count), &sound)
      read = now
      guard isThere else { return }
      rest += converter.map { Self.convert(sound, $0) } ?? sound
      while rest.count >= 480 {
        onSound(Wire.pcm(rest, 480))
        rest.removeFirst(480)
      }
    }
    private static func convert(_ sound: [Float], _ converter: AVAudioConverter) -> [Float] {
      let more = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
      guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: UInt32(sound.count)),
        let output = AVAudioPCMBuffer(
          pcmFormat: converter.outputFormat, frameCapacity: UInt32(Double(sound.count) * more) + 64)
      else { return [] }
      input.frameLength = UInt32(sound.count)
      input.floatChannelData![0].update(from: sound, count: sound.count)
      var given = false
      converter.convert(to: output, error: nil) { _, status in
        status.pointee = given ? .noDataNow : .haveData
        defer { given = true }
        return given ? nil : input
      }
      return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
  }
}
