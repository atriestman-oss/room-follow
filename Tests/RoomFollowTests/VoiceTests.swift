import Accelerate
import CEngine
import XCTest

@testable import RoomFollow

/// Two people take turns. Does only mine reach Claude? Needs the voice model that build.sh downloads.
final class VoiceTests: XCTestCase {
  private let rate = 16000
  private let gap = (0..<32000).map { _ in Float.random(in: -0.0003...0.0003) }

  override func setUpWithError() throws {
    let model = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("voice-model/wespeaker.mlmodelc")
    guard FileManager.default.fileExists(atPath: model.path) else { throw XCTSkip("no voice model: run ./build.sh") }
    VoiceID.file = model
  }

  /// Learned from one sentence, tested with another.
  private func learned(_ route: MicRoute, _ name: String) throws -> [Float] {
    let voice = try Voices.shared.sentence(1, by: name), third = voice.count / 3
    let parts = (0..<3).compactMap { route.voice.print(Array(voice[$0 * third..<($0 + 1) * third]), Double(rate)) }
    XCTAssertEqual(parts.count, 3)
    return VoiceID.average(parts)
  }
  private func energy(_ x: some AccelerateBuffer<Float>) -> Float { vDSP.sumOfSquares(x) }

  private func onlyMe(_ me: String, _ friend: String, friendIsKnown: Bool) throws {
    let route = MicRoute()
    route.voice.prints = ["test": try learned(route, me)]
    route.voice.friends = friendIsKnown ? [.init(name: friend, print: try learned(route, friend))] : []
    let mine = try Voices.shared.sentence(2, by: me), theirs = try Voices.shared.sentence(2, by: friend)
    let talk = gap + mine + gap + theirs + gap + mine + gap
    let from = gap.count + mine.count + gap.count, to = from + theirs.count + rate
    let plain = route.simulate(talk, rate: Double(rate))
    route.onlyMe = true
    let out = route.simulate(talk, rate: Double(rate))
    let got = (energy(out[..<from]) + energy(out[to...])) / (energy(plain[..<from]) + energy(plain[to...]))
    XCTAssertEqual(got, 1, accuracy: 0.05, "\(me)'s own words, next to \(friend)")
    XCTAssertLessThan(energy(out[from..<to]) / energy(theirs), 0.12, "\(friend)'s words, next to \(me)")

    route.byName = true
    XCTAssertEqual(energy(route.simulate(talk, rate: Double(rate))), 0, "nobody said the name")
    let friendSays = route.simulate(talk, rate: Double(rate), nameAt: UInt64(from + 8000))
    XCTAssertEqual(energy(friendSays[..<to]), 0, "only the friend said it")
    let iSay = route.simulate(talk, rate: Double(rate), nameAt: UInt64(to + rate))
    // From the name on, everything but the first second gets through, and nothing twice.
    XCTAssertEqual(energy(iSay[to...]) / energy(mine), 0.9, accuracy: 0.12, "\(me) said it")
  }

  func testOnlyMe1() throws { try onlyMe("Daniel", "Samantha", friendIsKnown: false) }
  func testOnlyMe2() throws { try onlyMe("Karen", "Moira", friendIsKnown: false) }
  func testOnlyMe3() throws { try onlyMe("Fred", "Daniel", friendIsKnown: false) }
  func testOnlyMe4() throws { try onlyMe("Tessa", "Karen", friendIsKnown: false) }
  /// These two sound alike. Learning the friend's voice as well is what tells them apart.
  func testAFriendWhoSoundsLikeMe1() throws { try onlyMe("Rishi", "Aman", friendIsKnown: true) }
  func testAFriendWhoSoundsLikeMe2() throws { try onlyMe("Aman", "Rishi", friendIsKnown: true) }

  func testKnowsFriendsByName() throws {
    let route = MicRoute()
    route.voice.prints = ["test": try learned(route, "Daniel")]
    route.voice.friends = [
      .init(name: "Sam", print: try learned(route, "Samantha")), .init(name: "Mo", print: try learned(route, "Moira")),
    ]
    func who(_ name: String) throws -> VoiceID.Person {
      route.voice.answer([route.voice.print(try Voices.shared.sentence(2, by: name), Double(rate))!]).person
    }
    XCTAssertEqual(try who("Daniel"), .me)
    XCTAssertEqual(try who("Samantha"), .friend("Sam"))
    XCTAssertEqual(try who("Moira"), .friend("Mo"))
    XCTAssertEqual(try who("Fred"), .stranger)
  }

  /// Claude is told about Sam, never about me or a stranger, not after every breath, and not when in doubt.
  func testTellsClaudeWhichFriendTalked() throws {
    let route = MicRoute()
    route.voice.prints = ["test": try learned(route, "Daniel")]
    route.voice.friends = [.init(name: "Sam", print: try learned(route, "Samantha"))]
    route.introduces = true
    func talk(_ name: String) throws -> [Float] { Array(try Voices.shared.sentence(2, by: name)[..<(rate * 9 / 2)]) }
    let me = try talk("Daniel"), sam = try talk("Samantha"), tessa = try talk("Tessa")
    let breath = [Float](gap[..<(rate * 45 / 100)])
    func told(_ talk: [Float]) -> [VoiceID.Person] {
      _ = route.simulate(gap + talk + gap, rate: Double(rate))
      return route.told
    }
    XCTAssertEqual(told(me + gap + sam + gap + me + gap + tessa), [.friend("Sam")])
    XCTAssertEqual(told(me + sam), [.friend("Sam")], "without a pause between them")
    for seconds in [2, 3.5, 4.5] {
      let before = sam[..<Int(seconds * Double(rate))]
      XCTAssertEqual(told(before + me), [], "Sam is over after \(seconds) s, and it's my turn")
    }
    XCTAssertEqual(told(tessa), [], "nobody has heard her before, but it could be me with a cold")
    route.voice.prints = ["test": try learned(route, "Fred")]
    XCTAssertEqual(told(me), [], "my voice is nothing like what was learned")
    route.voice.prints = ["test": try learned(route, "Daniel")]
    XCTAssertEqual(told(sam + breath + sam[..<(rate * 2)]), [.friend("Sam")])
    let noise = (0..<me.count).map { _ in Float.random(in: -0.02...0.02) }
    XCTAssertEqual(told(vDSP.add(me, noise)), [])
    route.introduces = false
    XCTAssertEqual(told(sam), [])
  }

  /// "That was Sam" is a short, audible piece of speech.
  func testIntroductionsAreShort() throws {
    let introductions = Introductions(), until = Date() + 20
    XCTAssertNil(introductions.line(.me, rate: 48000))
    XCTAssertNil(introductions.line(.stranger, rate: 48000))
    XCTAssertNil(Introductions.words(for: .stranger))
    while introductions.line(.friend("Sam"), rate: 48000) == nil, Date() < until {
      RunLoop.main.run(until: Date() + 0.05)
    }
    guard let line = introductions.line(.friend("Sam"), rate: 48000)?.pointee else {
      throw XCTSkip("macOS can't speak")
    }
    let sound = UnsafeBufferPointer(start: line.sound, count: Int(line.frames))
    XCTAssertEqual(Double(line.frames) / 48000, 0.9, accuracy: 0.5)
    XCTAssertEqual(vDSP.rootMeanSquare(sound), 0.08, accuracy: 0.001)
  }

  /// Both sides of a call at once, at real speed. Needs macOS's own speech model for English.
  @MainActor func testLiveTranscript() throws {
    let t = Transcript(), you = rf_mic_create(16000)!, claude = rf_mic_create(16000)!
    let mine = try Voices.shared.sentence(2, by: "Daniel"), theirs = try Voices.shared.sentence(1, by: "Samantha")
    let silence = [Float](repeating: 0, count: 800)
    t.you.start()
    t.claude.start()
    func feed() {
      t.you.feed(you, rate: 16000)
      t.claude.feed(claude, rate: 16000)
    }
    feed()
    let began = Date()
    var out = silence
    for at in stride(from: 0, to: max(mine.count, theirs.count) + 40000, by: 800) {
      for (mic, voice) in [(you, mine), (claude, theirs)] {
        rf_mic_process(mic, at + 800 <= voice.count ? Array(voice[at..<at + 800]) : silence, &out, 800)
      }
      feed()
      RunLoop.main.run(until: began + Double(at + 800) / 16000)
    }
    RunLoop.main.run(until: Date() + 1.5)
    t.stop()
    guard !t.lines.isEmpty else { throw XCTSkip("no speech model on this Mac yet") }
    func said(_ who: String) -> String { t.lines.filter { $0.who == who }.map(\.text).joined(separator: " ") }
    for words in ["show me what changed since last night", "side by side"] {
      XCTAssertTrue(said("You").contains(words), said("You"))
    }
    for words in ["ducked into a coffee shop", "cleared up again"] {
      XCTAssertTrue(said("Claude").contains(words), said("Claude"))
    }
  }
}
