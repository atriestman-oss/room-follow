import AVFoundation
import Accelerate
import CEngine

/// Tells Claude which friend has just talked: "That was Sam." Only Claude hears it, not the room.
///
/// Claude gets one microphone, however many people there are. Saying it out loud is the one way that works on every
/// kind of call. But it goes in between somebody's own words, so it has to be right.
final class Introductions {
  /// Whoever isn't introduced is the person Claude knows, or nobody this app has heard before.
  static func words(for person: VoiceID.Person) -> String? {
    if case .friend(let name) = person { "That was \(name)." } else { nil }
  }

  private struct Key: Hashable { let words: String, rate: Double }
  /// Never thrown away: an audio thread may be reading them.
  private var ready: [Key: UnsafePointer<rf_words>] = [:]
  private var speaking: [Key: AVSpeechSynthesizer] = [:]

  /// nil while it is still being made. macOS needs about half a second for the first one.
  func line(_ person: VoiceID.Person, rate: Double) -> UnsafePointer<rf_words>? {
    guard let words = Self.words(for: person) else { return nil }
    let key = Key(words: words, rate: rate)
    if ready[key] == nil { make(key) }
    return ready[key]
  }

  private func make(_ key: Key) {
    guard speaking[key] == nil else { return }
    let voice = AVSpeechSynthesizer(), text = AVSpeechUtterance(string: key.words)
    text.voice = AVSpeechSynthesisVoice(language: "en-US")
    speaking[key] = voice
    var sound: [Float] = []
    voice.write(text) { [weak self] piece in
      guard let piece = piece as? AVAudioPCMBuffer else { return }
      if piece.frameLength > 0 {
        sound += VoiceID.resample(Self.floats(piece), from: piece.format.sampleRate, to: key.rate)
        return
      }
      let line = Self.keep(Self.trimmed(sound))  // an empty piece is the end
      DispatchQueue.main.async {
        self?.speaking[key] = nil
        self?.ready[key] = line
      }
    }
  }

  private static func floats(_ b: AVAudioPCMBuffer) -> [Float] {
    let n = Int(b.frameLength), step = b.stride
    if let x = b.floatChannelData?[0] { return (0..<n).map { x[$0 * step] } }
    if let x = b.int16ChannelData?[0] { return (0..<n).map { Float(x[$0 * step]) / 32768 } }
    return []
  }
  /// Without the silence around it, and as loud as somebody who talks normally.
  private static func trimmed(_ x: [Float]) -> [Float] {
    guard let from = x.firstIndex(where: { abs($0) > 0.01 }), let to = x.lastIndex(where: { abs($0) > 0.01 })
    else { return [] }
    let words = Array(x[from...to])
    return vDSP.multiply(0.08 / max(1e-4, vDSP.rootMeanSquare(words)), words)
  }
  private static func keep(_ x: [Float]) -> UnsafePointer<rf_words>? {
    guard !x.isEmpty else { return nil }
    let sound = UnsafeMutablePointer<Float>.allocate(capacity: x.count)
    sound.initialize(from: x, count: x.count)
    let line = UnsafeMutablePointer<rf_words>.allocate(capacity: 1)
    line.initialize(to: rf_words(sound: sound, frames: UInt32(x.count)))
    return UnsafePointer(line)
  }
}
