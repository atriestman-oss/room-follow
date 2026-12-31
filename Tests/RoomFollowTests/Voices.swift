import AVFoundation
import XCTest

/// People for the tests: this Mac's own voices, spoken into files without a sound. Apple doesn't allow passing such
/// recordings on, so they are made when a test needs them.
final class Voices {
  nonisolated(unsafe) static let shared = Voices()
  static let sentences = [
    "We were halfway down the street when the rain came in, so we ducked into a coffee shop and waited until the sky cleared up again. Then we walked along the river and talked about where to go next summer.",
    "Can you show me what changed since last night, and put the two versions side by side so I can compare them? After that, turn the music down a little and remind me to call the office before five.",
  ]
  private var known: [String: [Float]] = [:]
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("room-follow-voices")

  /// 16000 frames a second. `number` is 1 or 2.
  func sentence(_ number: Int, by name: String) throws -> [Float] {
    let id = "\(name)-\(number)"
    if let sound = known[id] { return sound }
    let file = folder.appendingPathComponent(id + ".wav")
    if !FileManager.default.fileExists(atPath: file.path) { try speak(Self.sentences[number - 1], name, into: file) }
    let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard audio.length > 16000 else { throw XCTSkip("the voice \(name) isn't installed") }
    let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: UInt32(audio.length))!
    try audio.read(into: buffer)
    let sound = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    known[id] = sound
    return sound
  }

  private struct NoAnswer: Error { let from = "macOS's speech" }

  /// It takes a second or two. Now and then macOS's speech gets stuck, and then it needs another try.
  private func speak(_ text: String, _ name: String, into file: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for _ in 1...3 {
      let unfinished = folder.appendingPathComponent(UUID().uuidString + ".wav")
      let tool = Process(), end = DispatchSemaphore(value: 0)
      tool.executableURL = URL(fileURLWithPath: "/usr/bin/say")
      tool.arguments = ["-v", name, "--file-format=WAVE", "--data-format=LEI16@16000", "-o", unfinished.path, text]
      tool.standardError = FileHandle.nullDevice
      tool.terminationHandler = { _ in end.signal() }
      try tool.run()
      guard end.wait(timeout: .now() + 40) == .success else {
        tool.terminate()
        try? FileManager.default.removeItem(at: unfinished)
        continue
      }
      guard tool.terminationStatus == 0 else { throw XCTSkip("the voice \(name) isn't installed") }
      try? FileManager.default.moveItem(at: unfinished, to: file)
      return
    }
    throw NoAnswer()
  }
}
