import AVFoundation
import Accelerate
import CoreML

/// Tells one person's voice from another's. Runs on this Mac, and keeps numbers, never recordings.
///
/// Needs the voice model, which build.sh downloads. Without it everything else still works.
final class VoiceID {
  enum Person: Equatable {
    case me, friend(String), stranger
    var title: String {
      switch self {
      case .me: "You"
      case .friend(let name): name
      case .stranger: "Someone else"
      }
    }
  }
  struct Friend: Codable, Equatable { var name: String, print: [Float] }
  /// `isSure`: this friend and nobody else, sure enough to tell Claude. A stranger never is. In a real room, my own voice
  /// sometimes has so little in common with what was learned that it could be anybody's.
  struct Answer: Equatable { var person: Person, isSure = false }

  /// How much alike two voices have to be, from -1 to 1, to be the same person.
  static let match: Float = 0.55

  /// My voice sounds different through every microphone, so there is one print for each.
  var prints: [String: [Float]] = setting(json: "voice", [:])
  var friends: [Friend] = setting(json: "friendVoices", [])
  private(set) var busy = false
  private var model: MLModel?
  private let queue = DispatchQueue(label: "voiceid", qos: .userInitiated)
  /// Only for the tests, which play the same talk many times over.
  private var known: [[Float]: [Float]] = [:]

  /// Tests point this at the model; the app has it inside.
  nonisolated(unsafe) static var file = Bundle.main.url(forResource: "wespeaker", withExtension: "mlmodelc")
  static var available: Bool { file != nil }

  func save() {
    keep(json: "voice", prints)
    keep(json: "friendVoices", friends)
  }
  func warm() { queue.async { self.load() } }
  private func load() {
    if model == nil, let file = Self.file { model = try? MLModel(contentsOf: file) }
  }

  /// Who is it? Takes every print since they started talking.
  /// Me only if it is like me, and more like me than like any friend.
  func answer(_ heard: [[Float]]) -> Answer {
    let print = Self.average(heard)
    let me = prints.values.map { vDSP.dot($0, print) }.max() ?? 0
    let friend = friends.map { (name: $0.name, alike: vDSP.dot($0.print, print)) }.max { $0.alike < $1.alike }
    if let friend, friend.alike >= Self.match, friend.alike > me - 0.03 {
      return Answer(person: .friend(friend.name), isSure: friend.alike > me + 0.1)
    }
    if me >= Self.match { return Answer(person: .me) }
    // Noise makes everybody less alike, but a friend still more like themselves than like me.
    if let friend, friend.alike >= 0.4, friend.alike > me + 0.15 { return Answer(person: .friend(friend.name)) }
    return Answer(person: .stranger)
  }

  /// Without the prints from before somebody else went on talking without a pause. Looks for the moment where before and
  /// after sound least alike. With macOS's voices, two people are nearly always below 0.45 there, and one never is,
  /// except in a lot of noise. The newest print alone says less, because it may be of both.
  static func sinceLastChange(_ prints: [[Float]]) -> [[Float]] {
    var change = 0, lowest: Float = 0
    for at in prints.indices.dropFirst() {
      let alike = vDSP.dot(average(Array(prints[..<at])), average(Array(prints[at...])))
      let above = alike - (at < prints.count - 1 ? 0.45 : 0.2)
      if above < lowest { (change, lowest) = (at, above) }
    }
    return Array(prints[change...].suffix(12))
  }

  /// The same as `print`, but answers on the main thread, or right away if `wait` is set.
  func check(_ sound: [Float], _ rate: Double, wait: Bool = false, _ done: @escaping ([Float]?) -> Void) {
    if wait {
      if known[sound] == nil { known[sound] = print(sound, rate) }
      return done(known[sound])
    }
    guard !busy else { return }
    busy = true
    queue.async {
      let print = self.print(sound, rate)
      DispatchQueue.main.async {
        self.busy = false
        done(print)
      }
    }
  }

  /// Remembers a voice from about 10 seconds of talking. `friend` is a name, or nil for my own voice.
  func learn(_ sound: [Float], _ rate: Double, mic: String, friend: String?, _ done: @escaping (Bool) -> Void) {
    queue.async {
      let piece = Int(rate * 3)
      let parts = stride(from: 0, to: max(1, sound.count - piece + 1), by: piece).compactMap {
        self.print(Array(sound[$0..<min(sound.count, $0 + piece)]), rate)
      }
      // Every part has to sound like the same person, or somebody else was talking too.
      let ok = parts.count >= 3 && parts.allSatisfy { a in parts.allSatisfy { vDSP.dot(a, $0) > 0.45 } }
      let print = Self.average(parts)
      DispatchQueue.main.async {
        if ok {
          if let friend {
            self.friends.removeAll { $0.name == friend }
            self.friends.append(Friend(name: friend, print: print))
          } else {
            self.prints[mic] = print
          }
          self.save()
        }
        done(ok)
      }
    }
  }

  static func average(_ prints: [[Float]]) -> [Float] {
    let sum = prints.reduce([Float](repeating: 0, count: 256)) { vDSP.add($0, $1) }
    let length = sqrt(vDSP.sumOfSquares(sum))
    return length > 0 ? vDSP.divide(sum, length) : sum
  }

  /// A voice as 256 numbers. Two prints of the same person point in nearly the same direction. nil if there is too
  /// little to go by.
  func print(_ sound: [Float], _ rate: Double) -> [Float]? {
    load()
    let x = Self.resample(sound, from: rate, to: 16000)
    guard let model, x.count > 6000,
      let waveform = try? MLMultiArray(shape: [3, 160_000], dataType: .float32),
      let mask = try? MLMultiArray(shape: [3, 589], dataType: .float32)
    else { return nil }
    let w = waveform.dataPointer.assumingMemoryBound(to: Float.self)
    let m = mask.dataPointer.assumingMemoryBound(to: Float.self)
    // The model wants three clips of 10 s. We use one, and repeat it to fill the time.
    for i in 0..<480_000 { w[i] = i < 160_000 ? x[i % x.count] : 0 }
    for i in 0..<3 * 589 { m[i] = i < 589 ? 1 : 0 }
    guard let input = try? MLDictionaryFeatureProvider(dictionary: ["waveform": waveform, "mask": mask]),
      let output = try? model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue
    else { return nil }
    let numbers = (0..<256).map { output[[0, NSNumber(value: $0)]].floatValue }
    let length = sqrt(vDSP.sumOfSquares(numbers))
    return length > 0 ? vDSP.divide(numbers, length) : nil
  }

  static func resample(_ x: [Float], from: Double, to: Double) -> [Float] {
    guard from != to, let from = AVAudioFormat(standardFormatWithSampleRate: from, channels: 1),
      let to = AVAudioFormat(standardFormatWithSampleRate: to, channels: 1),
      let converter = AVAudioConverter(from: from, to: to),
      let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: UInt32(x.count)),
      let output = AVAudioPCMBuffer(
        pcmFormat: to, frameCapacity: UInt32(Double(x.count) * to.sampleRate / from.sampleRate) + 64)
    else { return x }
    input.frameLength = UInt32(x.count)
    x.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
    var given = false
    converter.convert(to: output, error: nil) { _, status in
      status.pointee = given ? .endOfStream : .haveData
      defer { given = true }
      return given ? nil : input
    }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
  }
}
