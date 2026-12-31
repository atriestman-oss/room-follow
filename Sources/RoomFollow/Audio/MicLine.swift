import CEngine
import CoreAudio

/// One open microphone, all the way to Claude: through an `rf_mic`, across to BlackHole's clock, and into BlackHole,
/// which Claude hears as `OwnMicrophone`.
///
/// When the microphone changes, the new line opens before the old one closes. So Claude hears no gap.
final class MicLine {
  /// The microphone's ID, or `Tile.iPhone` for the iPhone app. That one sends its sound to `hear`.
  let uid: String, rate: Double
  let mic: OpaquePointer
  /// Exactly what Claude hears, for the transcript.
  let heardByClaude: OpaquePointer
  var pulse = Pulse()

  private let toClaude: OpaquePointer, microphone: Device?, cable: Device?, cableRate: Double
  private var micProc: AudioDeviceIOProcID?, claudeProc: AudioDeviceIOProcID?
  private let restarts = CA.restarts
  /// Headphones take a second or two to start, and the rest of the app shouldn't have to wait for that. Neither should
  /// the next microphone if one hangs, so each has a queue of its own.
  private let queue = DispatchQueue(label: "microphone", qos: .userInitiated), started = DispatchGroup()

  /// `microphone`: nil for the iPhone app.
  convenience init(_ microphone: Device?, to cable: Device) throws {
    try self.init(
      microphone?.uid ?? Tile.iPhone, rate: microphone?.rate ?? 48000, microphone, cable, cableRate: cable.rate)
  }
  /// For the tests: no device at all.
  convenience init(rate: Double) throws { try self.init(Tile.iPhone, rate: rate, nil, nil, cableRate: rate) }

  private init(_ uid: String, rate: Double, _ microphone: Device?, _ cable: Device?, cableRate: Double) throws {
    guard rate > 0, cableRate > 0 else { throw Problem("The microphone is gone") }
    guard let mic = rf_mic_create(rate), let heardByClaude = rf_mic_create(rate),
      let toClaude = rf_create(rate, cableRate, microphone == nil ? 4096 : 1536)
    else { throw Problem("Out of memory") }
    (self.uid, self.rate, self.microphone, self.cable, self.cableRate) = (uid, rate, microphone, cable, cableRate)
    (self.mic, self.heardByClaude, self.toClaude) = (mic, heardByClaude, toClaude)
    rf_mic_set_monitor(mic, heardByClaude)
    rf_set_position(toClaude, 1)
    rf_set_whisper(toClaude, true)  // Claude takes total silence for a broken microphone, and ends the call
  }

  /// If this fails, `close` what has been opened so far. A microphone that doesn't start only stays silent.
  func open() throws {
    guard let cable else { return }
    let toClaude = toClaude
    try CA.check(
      AudioDeviceCreateIOProcIDWithBlock(&claudeProc, cable.id, nil) { _, _, _, output, _ in
        rf_other_abl(toClaude, output)
      }, "Claude's microphone")
    try CA.check(AudioDeviceStart(cable.id, claudeProc), "Claude's microphone")
    queue.async(group: started) { self.startMicrophone() }
  }
  private func startMicrophone() {
    guard let microphone else { return }
    let mic = mic, toClaude = toClaude
    AudioDeviceCreateIOProcIDWithBlock(&micProc, microphone.id, nil) { _, input, _, _, _ in
      rf_mic_abl(mic, toClaude, input)
    }
    if let micProc { AudioDeviceStart(microphone.id, micProc) }
  }
  private func stopMicrophone() {
    guard let microphone, let proc = micProc else { return }
    AudioDeviceStop(microphone.id, proc)
    AudioDeviceDestroyIOProcID(microphone.id, proc)
    micProc = nil
  }
  /// For a microphone that is stuck. Claude's end stays open.
  func restart() {
    queue.async {
      self.stopMicrophone()
      self.startMicrophone()
    }
  }

  /// If `next` takes over, that one starts first.
  func close(after next: MicLine? = nil) {
    guard let cable else { return }
    queue.async { [self] in
      _ = next?.started.wait(timeout: .now() + 3)
      stopMicrophone()
      if let claudeProc {
        AudioDeviceStop(cable.id, claudeProc)
        AudioDeviceDestroyIOProcID(cable.id, claudeProc)
      }
      // An audio thread may still be finishing its last few milliseconds.
      queue.asyncAfter(deadline: .now() + 1) { withExtendedLifetime(self) {} }
    }
  }
  deinit {
    rf_mic_destroy(mic)
    rf_mic_destroy(heardByClaude)
    rf_destroy(toClaude)
  }

  /// Nothing gets through any more.
  func shut() {
    rf_mic_soft(mic, -1)
    rf_mic_close(mic)
  }

  /// Sound from the iPhone app.
  func hear(_ sound: [Float]) { rf_mic_feed(mic, toClaude, sound, 1, UInt32(sound.count)) }

  /// macOS has changed something under it: a sample rate, or everything, because its sound system has started again.
  var isOutdated: Bool {
    guard let cable, let cableNow = Device.blackHole else { return false }
    let now = Device.uid(uid)
    if microphone != nil, now == nil { return false }  // unplugged, so another one takes over
    return restarts != CA.restarts || cableNow != cable || cableNow.rate != cableRate || now != microphone
      || now.map { $0.rate != rate } == true
  }

  /// Gaps in what Claude heard since it was opened.
  var gaps: Int {
    let s = rf_get_stats(toClaude)
    return Int(s.underruns) + Int(s.overruns)
  }
}
