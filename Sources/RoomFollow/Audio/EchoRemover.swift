import CEcho
import CEngine
import Foundation

/// Takes Claude's own voice out of what the microphone hears, using the exact sound the speakers were given.
///
/// Claude does this too, but only for echoes up to about half a second late. From a Bluetooth speaker in another room,
/// through an iPhone and Wi-Fi, they come later than that.
final class EchoRemover {
  private let speakers: OpaquePointer, mic: OpaquePointer
  /// What the speakers were given, at the microphone's own pace.
  private let played: OpaquePointer
  private let remover: OpaquePointer
  private let cleaner = UnsafeMutablePointer<rf_cleaner>.allocate(capacity: 1)
  private var attached = true
  /// Sound from the iPhone comes in uneven bites. Chasing each of them would shift the echo around, and the remover
  /// would lose it.
  static let haste: Float = 0.1

  /// `speakers` is the engine that plays Claude. nil if the microphone runs at a rate the remover can't handle.
  init?(speakers: OpaquePointer, rate: Double, mic: OpaquePointer, micRate: Double) {
    guard [16000, 32000, 48000].contains(micRate), let played = rf_create(rate, micRate, Router.ringTarget),
      let remover = rf_echo_create(Int32(micRate), 1000)
    else { return nil }
    self.speakers = speakers
    self.mic = mic
    self.played = played
    self.remover = remover
    rf_set_position(played, 1)
    rf_set_haste(played, Self.haste)
    cleaner.initialize(
      to: rf_cleaner(
        clean: { rf_echo_process(OpaquePointer($0), $1, $2, $3, $4) },
        context: UnsafeMutableRawPointer(remover), played: played))
    rf_set_played(speakers, played)
    rf_mic_set_cleaner(mic, cleaner)
  }
  deinit { stop() }

  /// It has found Claude's voice in the microphone, and takes it out.
  var found: Bool { rf_echo_get_stats(remover).found }
  var stats: (delay: Double, removed: Double, found: Bool) {
    let s = rf_echo_get_stats(remover)
    return (Double(s.delay_ms), Double(s.removed_db), s.found)
  }

  /// Has to come before the speakers' engine or the microphone goes away.
  func stop() {
    guard attached else { return }
    attached = false
    rf_mic_set_cleaner(mic, nil)
    rf_set_played(speakers, nil)
    let (played, remover, cleaner) = (played, remover, cleaner)
    // An audio thread may still be finishing its last few milliseconds.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      rf_echo_destroy(remover)
      rf_destroy(played)
      cleaner.deallocate()
    }
  }
}
