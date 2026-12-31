import CEngine
import CoreAudio
import Foundation

/// Seconds since this Mac started. Unlike the time of day, nobody can set it back.
func uptime() -> Double { ProcessInfo.processInfo.systemUptime }
/// For how many seconds this Mac has been asleep since it started.
func slept() -> Double {
  let all = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW), awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  return all > awake ? Double(all - awake) / 1e9 : 0
}
/// A new one every time this Mac starts.
func thisStart() -> String {
  var text = [CChar](repeating: 0, count: 64), size = text.count
  return sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 ? String(cString: text) : ""
}

/// Is sound really coming in? A real microphone always has some noise. Pure silence means that it is muted, or not really
/// there: an iPhone in somebody's hand, say.
struct Pulse {
  private var frames: UInt64 = 0, sounds: UInt64 = 0
  /// When anything at all came in last, and when real sound did, first and last.
  private var lastFrames = -Double.infinity, firstSound: Double?, lastSound = -Double.infinity
  /// Silence counts from here on. Some microphones need a few seconds to start.
  private var since: Double

  init(since t: Double = -.infinity) { since = t }
  /// The same microphone has to show once more that it works.
  mutating func startOver(since t: Double) {
    let (frames, sounds) = (frames, sounds)
    self = Pulse(since: t)
    (self.frames, self.sounds) = (frames, sounds)
  }

  /// A few times a second. `zerosCount`: it is enough that anything comes in, even pure silence.
  mutating func look(at mic: OpaquePointer, _ t: Double, zerosCount: Bool = false) {
    let (frames, sounds) = (rf_mic_now(mic), rf_mic_sounds(mic))
    defer { (self.frames, self.sounds) = (frames, sounds) }
    guard frames != self.frames else { return }
    lastFrames = t
    guard zerosCount || sounds != self.sounds else { return }
    firstSound = firstSound ?? t
    lastSound = t
  }

  func hears(at t: Double) -> Bool { t - lastSound < 0.5 }
  /// Seconds without any sound. Negative while it still has time to start.
  func silence(at t: Double) -> Double { t - max(lastSound, since) }
  /// It has sent sound for a moment, so it isn't just waking up.
  func isAwake(at t: Double) -> Bool { hears(at: t) && firstSound.map { t - $0 >= 0.25 } == true }
  /// It runs, but there is nothing in what it sends.
  func sendsNothing(at t: Double) -> Bool { t - lastFrames < 0.5 && !hears(at: t) }
  /// For how many seconds it has worked since then.
  func worked(since t: Double) -> Double { firstSound.map { lastSound - max($0, t) } ?? 0 }
}

/// Tells whether the iPhone app is sending sound right now, without using it yet.
final class PhoneEar {
  private let ear = rf_mic_create(48000)!
  private var pulse = Pulse()
  deinit { rf_mic_destroy(ear) }

  /// Always from the same thread.
  func hear(_ sound: [Float]) {
    var unused = sound
    rf_mic_process(ear, sound, &unused, UInt32(sound.count))
  }
  /// Main thread. When a room is very quiet, the iPhone app sends exact zeros.
  func isAlive(at t: Double) -> Bool {
    pulse.look(at: ear, t, zerosCount: true)
    return pulse.silence(at: t) < 1.5
  }
}

/// Finds out whether a microphone works that isn't in use yet.
struct Tryout {
  enum Finding {
    case works, fails
    /// It runs, but there is nothing in what it sends.
    case zeros
  }
  private let patience: Double
  private var pulse: Pulse

  /// `patience`: how many seconds it may take to start.
  init(patience: Double, at t: Double) { (self.patience, pulse) = (patience, Pulse(since: t)) }

  /// nil: too early to say. Ask a few times a second.
  mutating func look(at ear: OpaquePointer, _ t: Double) -> Finding? {
    pulse.look(at: ear, t)
    let silence = pulse.silence(at: t)
    if pulse.isAwake(at: t) { return .works }
    if silence > patience { return .fails }
    // Headphones that are still waking up send zeros, too.
    return silence > patience / 2 && pulse.sendsNothing(at: t) ? .zeros : nil
  }
}

/// Listens to a microphone on the side. Nobody hears what it hears.
final class Audition {
  private let device: Device, ear = rf_mic_create(48000)!, queue = DispatchQueue(label: "audition")
  private var proc: AudioDeviceIOProcID?, tryout: Tryout

  /// `patience`: how many seconds it may take to start.
  init(_ device: Device, patience: Double) {
    (self.device, tryout) = (device, Tryout(patience: patience, at: uptime()))
    // Headphones and iPhones take a second or two to wake up. The rest of the app shouldn't have to wait for that.
    queue.async { [self] in
      let ear = ear
      AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, input, _, _, _ in rf_mic_try_abl(ear, input) }
      if let proc { AudioDeviceStart(device.id, proc) }
    }
  }
  func look(at t: Double) -> Tryout.Finding? { tryout.look(at: ear, t) }

  /// A moment later, because `MicLine` may have just started to use it, and headphones shouldn't stop in between.
  func stop() {
    queue.asyncAfter(deadline: .now() + 0.5) { [self] in
      if let proc {
        AudioDeviceStop(device.id, proc)
        AudioDeviceDestroyIOProcID(device.id, proc)
      }
      proc = nil
      let ear = ear
      // An audio thread may still be finishing its last few milliseconds.
      queue.asyncAfter(deadline: .now() + 1) { rf_mic_destroy(ear) }
    }
  }
}
