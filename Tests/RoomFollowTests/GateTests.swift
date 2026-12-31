import Accelerate
import CEngine
import XCTest

@testable import RoomFollow

/// The way from the microphone to Claude, fed from memory, much faster than real time.
final class GateTests: XCTestCase {
  private let rate = 16000
  private func noise(_ count: Int, _ loudness: Float) -> [Float] {
    (0..<count).map { _ in Float.random(in: -1...1) * loudness }
  }
  /// The soft roar of a fan.
  private func fan(_ count: Int) -> [Float] {
    var low: Float = 0
    return (0..<count).map { _ in
      low += 0.08 * (Float.random(in: -1...1) - low)
      return low * 0.02
    }
  }
  private func peak(_ x: [Float]) -> Float { vDSP.maximumMagnitude(x) }

  /// Claude only removes its own echo if what it hears is one unbroken recording that is always equally late, with
  /// its own voice whole.
  func testTheNoiseGateNeverCutsOrShifts() throws {
    for name in ["Daniel", "Karen"] {
      let voice = try Voices.shared.sentence(1, by: name), other = try Voices.shared.sentence(2, by: "Samantha")
      let me = vDSP.multiply(0.12 / peak(voice), voice), louder = 0.5 / peak(other)
      // Claude talks for 8 s and I answer. It talks for another 8 s, and I cut in half way. Then the room is quiet.
      var claude: [Float] = [], next = 0
      func talk(_ seconds: Int) {
        for _ in 0..<seconds * rate {
          claude.append(other[next % other.count] * louder)
          next += 1
        }
      }
      func hush(_ frames: Int) { claude += [Float](repeating: 0, count: frames) }
      hush(rate)
      talk(8)
      hush(me.count + 2 * rate)
      let again = claude.count
      talk(8)
      hush(4 * rate)
      var ear = noise(claude.count, 0.001)
      for i in claude.indices {
        if i >= 1600 { ear[i] += claude[i - 1600] * 0.25 }
        if i >= 2300 { ear[i] += claude[i - 2300] * 0.1 }
      }
      for i in me.indices {
        ear[9 * rate + rate / 2 + i] += me[i]
        if again + 4 * rate + i < ear.count { ear[again + 4 * rate + i] += me[i] }
      }
      let open = MicRoute(), gated = MicRoute()
      gated.gateDb = -46
      let plain = open.simulate(ear, rate: Double(rate))
      let out = gated.simulate(ear, rate: Double(rate), claudePlays: claude)

      // Find every tenth of a second again in the recording without a gate.
      var delays: Set<Int> = [], pieces = 0, changed = 0, claudeAll = 0, claudeLost = 0
      let w = rate / 10, late = rate * 16 / 100
      func energy(_ x: [Float], _ from: Int) -> Float { vDSP.sumOfSquares(x[from..<from + w]) }
      for at in stride(from: rate, to: out.count - w, by: w) {
        let there = energy(plain, at - late), here = energy(out, at)
        if peak(Array(claude[max(0, at - late - 1600)..<at - late])) > 0.05, there / Float(w) > 1e-5 {
          claudeAll += 1
          if here < there * 0.1 { claudeLost += 1 }
        }
        guard here / Float(w) > 1e-6 else { continue }
        pieces += 1
        var best = (delay: 0, alike: Float(-1))
        out.withUnsafeBufferPointer { o in
          plain.withUnsafeBufferPointer { p in
            for d in 0..<min(rate * 7 / 10, at) {
              var product: Float = 0, e: Float = 0
              vDSP_dotpr(o.baseAddress! + at, 1, p.baseAddress! + at - d, 1, &product, vDSP_Length(w))
              vDSP_svesq(p.baseAddress! + at - d, 1, &e, vDSP_Length(w))
              let alike = product / sqrt(e * here + 1e-12)
              if alike > best.alike { best = (d, alike) }
            }
          }
        }
        if best.alike < 0.98 { changed += 1 } else { delays.insert(best.delay) }
      }
      XCTAssertEqual(delays, [late], "\(name): always 160 ms late")
      XCTAssertLessThanOrEqual(changed, pieces / 20, "\(name): of \(pieces) pieces")
      XCTAssertGreaterThan(claudeAll, 50)
      XCTAssertEqual(claudeLost, 0, "\(name): Claude's voice arrives whole")
    }
  }

  func testSpeechGetsThroughAndNoiseDoesNot() throws {
    var knocks = [Float](repeating: 0, count: rate * 6)
    for k in 0..<12 {
      for i in 0..<2400 { knocks[k * rate / 2 + 900 + i] = .random(in: -0.4...0.4) * exp(-Float(i) / 300) }
    }
    let water = noise(rate * 6, 0.03), rest = [Float](repeating: 0, count: rate * 2)
    let farAway = vDSP.multiply(0.012, try Voices.shared.sentence(1, by: "Daniel"))
    for (name, sentence) in [("Daniel", 1), ("Karen", 1), ("Fred", 1), ("Samantha", 2)] {
      let voice = try Voices.shared.sentence(sentence, by: name)
      let loudest = stride(from: 0, to: voice.count - 1600, by: 1600).map { vDSP.rootMeanSquare(voice[$0..<$0 + 1600]) }
        .max()!
      let parts: [(name: String, sound: [Float])] = [
        ("quiet", fan(rate * 3)), ("knocks", knocks), ("", rest), ("water", water), ("", rest),
        ("another room", farAway),
        ("", rest), ("speech", vDSP.multiply(0.05 / loudest, voice) + rest + rest),
      ]
      let all = parts.flatMap(\.sound), ear = vDSP.add(all, vDSP.multiply(0.3, fan(all.count)))
      let m = MicRoute()
      let plain = m.simulate(ear, rate: Double(rate))
      m.gateDb = -46
      let out = m.simulate(ear, rate: Double(rate))
      var at = 0
      for part in parts {
        let range = at..<at + part.sound.count
        at += part.sound.count
        guard !["", "quiet"].contains(part.name) else { continue }
        let share = vDSP.sumOfSquares(out[range]) / max(1e-9, vDSP.sumOfSquares(plain[range]))
        if part.name == "speech" {
          XCTAssertEqual(share, 1, accuracy: 0.03, "\(name)")
        } else {
          XCTAssertLessThan(share, 0.01, "\(name): \(part.name)")
        }
      }
    }
  }

  /// Claude tests the microphone when a call starts. A closed gate must not look like a broken one.
  func testANewCallFindsALiveMicrophone() {
    let room = fan(rate * 10), m = MicRoute()
    let plain = m.simulate(room, rate: Double(rate))
    m.gateDb = -46
    for change in [nil, 3.5] {
      let out = m.simulate(room, rate: Double(rate), call: 3, change: change)
      func share(_ from: Int, _ to: Int) -> Float {
        vDSP.sumOfSquares(out[from * rate..<to * rate]) / vDSP.sumOfSquares(plain[from * rate..<to * rate])
      }
      XCTAssertLessThan(share(0, 3), 0.05)
      XCTAssertGreaterThan(share(4, 6), 0.9, "also if a better one is found in the meantime")
      XCTAssertLessThan(share(8, 10), 0.05)
    }
  }

  /// An iPhone that is picked up goes on "sending", but only zeros. So does a microphone that is muted.
  func testNoticesADeadMicrophone() {
    var pulse = Pulse()
    /// `loudness` for each millisecond, nil when nothing arrives at all. Returns when the microphone was given up.
    func diesAt(_ loudness: (Int) -> Float?) -> Double? {
      let m = rf_mic_create(48000)!
      defer { rf_mic_destroy(m) }
      pulse = Pulse(since: 1)
      for t in stride(from: 0.05, to: 8, by: 0.05) {
        if let l = loudness(Int(t * 1000)) {
          let sound = l == 0 ? [Float](repeating: 0, count: 2400) : noise(2400, l)
          var unused = sound
          rf_mic_process(m, sound, &unused, 2400)
        }
        pulse.look(at: m, t)
        if pulse.silence(at: t) > 1.5 { return t }
      }
      return nil
    }
    XCTAssertNil(diesAt { _ in 1e-4 }, "a very quiet room")
    XCTAssertNil(diesAt { $0 < 2000 ? 0 : 0.01 }, "a slow start")
    XCTAssertEqual(diesAt { $0 < 4000 ? 0.01 : 0 } ?? 0, 5.5, accuracy: 0.3, "muted")
    XCTAssertTrue(pulse.sendsNothing(at: 5.5))
    XCTAssertEqual(pulse.worked(since: 0), 4, accuracy: 0.3)
    XCTAssertEqual(pulse.worked(since: 3), 1, accuracy: 0.3)
    XCTAssertLessThan(pulse.worked(since: 5), 0)
    XCTAssertEqual(diesAt { $0 < 4000 ? 0.01 : nil } ?? 0, 5.5, accuracy: 0.3, "gone")
    XCTAssertFalse(pulse.sendsNothing(at: 5.5))
    XCTAssertEqual(diesAt { _ in 0 } ?? 0, 2.5, accuracy: 0.3, "never there")
    XCTAssertEqual(pulse.worked(since: 0), 0)
  }

  /// Headphones that are waking up send zeros for a moment. If they are muted, they never send anything else.
  func testTryingOutHeadphones() {
    func finds(_ loudness: (Double) -> Float?) -> [(at: Double, what: Tryout.Finding)] {
      let m = rf_mic_create(48000)!
      defer { rf_mic_destroy(m) }
      var tryout = Tryout(patience: 8, at: 0), all: [(at: Double, what: Tryout.Finding)] = []
      for t in stride(from: 0.25, to: 12, by: 0.25) {
        if let l = loudness(t) {
          let sound = l == 0 ? [Float](repeating: 0, count: 4800) : noise(4800, l)
          var unused = sound
          rf_mic_process(m, sound, &unused, 4800)
        }
        if let what = tryout.look(at: m, t), what != all.last?.what { all.append((t, what)) }
      }
      return all
    }
    let slow = finds { $0 < 3 ? 0 : 0.01 }, muted = finds { _ in 0 }, gone = finds { _ in nil }
    XCTAssertEqual(slow.map(\.what), [.works])
    XCTAssertEqual(slow[0].at, 3.25, accuracy: 0.3)
    XCTAssertEqual(muted.map(\.what), [.zeros, .fails], "it is up to somebody else whether that will do")
    XCTAssertEqual(muted[0].at, 4.25, accuracy: 0.3)
    XCTAssertEqual(gone.map(\.what), [.fails])
    XCTAssertEqual(gone[0].at, 8.25, accuracy: 0.3)
  }

  /// Every microphone counts its own frames, from 0. What was noted about the last one must not count for the next.
  func testAnotherMicrophoneStartsAfresh() {
    let m = MicRoute(), long = noise(rate * 60, 0.001), claude = [Float](repeating: 0.5, count: rate * 60)
    m.byName = true
    _ = m.simulate(long, rate: Double(rate), nameAt: UInt64(rate), claudePlays: claude)
    let out = m.simulate(noise(rate * 30, 0.001), rate: Double(rate), nameAt: UInt64(rate))
    XCTAssertGreaterThan(vDSP.sumOfSquares(out[2 * rate..<6 * rate]), 0, "somebody said Claude's name")
    XCTAssertEqual(vDSP.sumOfSquares(out[20 * rate..<30 * rate]), 0, "and then nothing for a long time")
  }

  /// Nobody should have to say the name again only because the microphone has followed them to another room.
  func testTheConversationGoesOnThroughAnotherMicrophone() {
    var talk: [Float] = []
    for _ in 0..<40 { talk += noise(rate / 5, 0.1) + noise(rate / 20, 0.001) }  // 10 seconds
    func share(_ out: [Float], _ from: Int, _ to: Int) -> Float {
      vDSP.rootMeanSquare(out[from * rate..<to * rate]) / vDSP.rootMeanSquare(talk[from * rate..<to * rate])
    }
    for change in [nil, 5.0] {
      let m = MicRoute()
      m.byName = true
      let out = m.simulate(talk, rate: Double(rate), nameAt: UInt64(rate), change: change)
      XCTAssertGreaterThan(share(out, 3, 4), 0.8)
      XCTAssertGreaterThan(share(out, 6, 9), 0.8, "changed after \(change ?? 0) s")
      let strangers = m.simulate(talk, rate: Double(rate), change: change)
      XCTAssertEqual(share(strangers, 1, 9), 0, "but another microphone is no way in")
      let second = m.simulate(talk, rate: Double(rate), nameAt: UInt64(rate), call: 4, change: change)
      XCTAssertGreaterThan(share(second, 6, 9), 0.8, "and another Claude that starts to listen is no way out")
    }
  }

  /// While the next microphone is still starting, Claude hears the last one. A pause is for both.
  func testAPauseInTheMiddleOfAChange() throws {
    let m = MicRoute(), lines = try [MicLine(rate: 48000), MicLine(rate: 48000)]
    lines.forEach { m.change(to: $0) }
    func comesThrough(_ line: MicLine) -> Float {
      let sound = noise(9600, 0.1)
      var out = sound
      rf_mic_process(line.mic, sound, &out, 9600)
      return peak(Array(out[4800...]))
    }
    XCTAssertTrue(lines.allSatisfy { comesThrough($0) > 0.05 })
    m.paused = true
    XCTAssertEqual(lines.map(comesThrough), [0, 0])
  }

  /// The same for the transcript. There, the next one is often in the same place in memory as the last one.
  func testTheTranscriptGoesOnWithAnotherMicrophone() throws {
    let ears = Listener(), sound = noise(4800, 0.1)
    var unused = sound, places: [OpaquePointer] = []
    for _ in 0..<10 {
      let mic = rf_mic_create(48000)!
      places.append(mic)
      for _ in 0..<5 {
        rf_mic_process(mic, sound, &unused, 4800)
        ears.feed(mic, rate: 48000)
      }
      rf_mic_destroy(mic)
    }
    try XCTSkipIf(Set(places).count == places.count, "none was in the same place, so this shows nothing")
  }

  /// A pause must not wake any other microphone. The iPhone app sends nothing then, but it isn't gone.
  @MainActor func testAPauseLeavesTheMicrophoneAlone() {
    Settings.areReal = false
    defer { Settings.areReal = true }
    let m = Model(live: false)
    m.mic.pretend(rate: 48000)
    m.paused = true
    for t in stride(from: uptime(), to: uptime() + 60, by: 0.25) { m.pickMicrophone(at: t) }
    XCTAssertTrue(m.mic.running)
    XCTAssertTrue(m.auditions.isEmpty)
    XCTAssertFalse(m.picker.wantsPhone)
    m.paused = false
    XCTAssertLessThan(m.mic.pulse(at: uptime()).silence(at: uptime()), 0, "it gets a moment to start again")
    m.mic.stop()
  }

  func testKnowsWhenTheiPhoneAppSends() {
    let ear = PhoneEar()
    XCTAssertFalse(ear.isAlive(at: 100))
    ear.hear([Float](repeating: 0, count: 960))
    XCTAssertTrue(ear.isAlive(at: 100.1), "it sends exact zeros when the room is very quiet")
    XCTAssertTrue(ear.isAlive(at: 101))
    XCTAssertFalse(ear.isAlive(at: 102))
  }

  func testPitchAndSpectrum() {
    for hz in [85.0, 118, 210, 330] {
      for rate in [8000.0, 11025, 16000, 44100, 48000, 96000] {
        let buzz: [Float] = (0..<VoiceAnalysis.frames).map { i in
          let angle = 2 * Double.pi * hz * Double(i) / rate
          let sum = (1...12).reduce(0.0) { $0 + sin(angle * Double($1)) / Double($1) }
          return Float(sum * 0.1)
        }
        let v = VoiceAnalysis(buzz, rate: rate)
        XCTAssertEqual(v.pitch, hz, accuracy: hz * 0.03)
        XCTAssertGreaterThan(v.bands.max()!, 0.5)
      }
    }
    let silence = VoiceAnalysis([Float](repeating: 0, count: VoiceAnalysis.frames), rate: 48000)
    XCTAssertEqual(silence.pitch, 0)
    XCTAssertEqual(silence.bands.max(), 0)
  }
}
