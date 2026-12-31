import Accelerate
import Simulations
import XCTest

@testable import RoomFollow

/// Claude talks in the living room, and the iPhone there hears it. How much of Claude's voice gets back to Claude,
/// and how much of mine?
final class EchoTests: XCTestCase {
  private let seconds = 60.0

  /// Voices at these times, looping one of the two sentences.
  private func line(
    _ name: String, _ rate: Double, _ peak: Float, _ parts: [(from: Double, to: Double, number: Int)]
  ) throws
    -> [Float]
  {
    var x = [Float](repeating: 0, count: Int(rate * seconds))
    for part in parts {
      let voice = VoiceID.resample(try Voices.shared.sentence(part.number, by: name), from: 16000, to: rate)
      let volume = peak / vDSP.maximumMagnitude(voice), start = Int(part.from * rate)
      for i in start..<Int(part.to * rate) { x[i] = voice[(i - start) % voice.count] * volume }
    }
    return x
  }
  /// Claude talks for 24 s, I answer, it talks again, and I cut in.
  private func talk(_ room: sim_living_room) throws -> (before: [Float], after: [Float], onlyMe: [Float], delay: Double)
  {
    let claude = try line("Samantha", 44100, 0.5, [(1, 25, 1), (35, 55, 2)])
    let me = try line("Daniel", 48000, 0.15, [(26, 33, 2), (45, 52, 1)])
    func hear(_ claude: [Float], remover: Bool) -> (heard: [Float], delay: Double) {
      var room = room, heard = [Float](repeating: 0, count: me.count)
      room.remover = remover
      room.haste = EchoRemover.haste
      let delay = sim_talk_from_the_living_room(room, claude, me, &heard, Int32(seconds))
      return (heard, delay)
    }
    let after = hear(claude, remover: true), silence = [Float](repeating: 0, count: claude.count)
    return (hear(claude, remover: false).heard, after.heard, hear(silence, remover: false).heard, after.delay)
  }
  private func loudness(_ x: [Float], _ from: Double, _ to: Double) -> Float {
    10 * log10(vDSP.meanSquare(x[Int(from * 48000)..<Int(to * 48000)]) + 1e-12)
  }

  private func check(_ room: sim_living_room, _ name: String) throws {
    let r = try talk(room)
    func removed(_ from: Double, _ to: Double) -> Float { loudness(r.before, from, to) - loudness(r.after, from, to) }
    func mine(_ from: Double, _ to: Double) -> Float { loudness(r.after, from, to) - loudness(r.onlyMe, from, to) }
    XCTAssertGreaterThan(r.delay, room.speaker_ms - 60, name)
    XCTAssertLessThan(r.delay, room.speaker_ms + 120, name)
    XCTAssertGreaterThan(removed(2, 10), 20, "\(name): soon after Claude starts")
    XCTAssertGreaterThan(removed(12, 25), 40, "\(name): from then on")
    XCTAssertGreaterThan(removed(37, 44), 35, "\(name): and again after I talked")
    XCTAssertEqual(mine(26, 33), 0, accuracy: 0.3, "\(name): my voice alone isn't touched")
    XCTAssertEqual(mine(45, 52), 0, accuracy: 5, "\(name): and it gets through while Claude talks")
  }

  func testBluetoothSpeaker() throws {
    try check(
      sim_living_room(
        speaker_ms: 250, speaker_ppm: 5, phone_ppm: -10, jitter_ms: 20, stall_ms: 0, remover: true, haste: 0),
      "a normal day")
  }
  func testPoorWiFi() throws {
    try check(
      sim_living_room(
        speaker_ms: 400, speaker_ppm: -10, phone_ppm: 10, jitter_ms: 80, stall_ms: 250, remover: true, haste: 0),
      "poor Wi-Fi")
  }
  func testVeryLate() throws {
    try check(
      sim_living_room(
        speaker_ms: 750, speaker_ppm: 0, phone_ppm: 10, jitter_ms: 40, stall_ms: 0, remover: true, haste: 0),
      "very late")
  }
}
