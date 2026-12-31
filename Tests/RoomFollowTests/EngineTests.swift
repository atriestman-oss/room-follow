import CEngine
import Simulations
import XCTest

final class EngineTests: XCTestCase {
  func testTwoClocksStayTogether() {
    for ppm in [-300.0, -50, 0, 50, 300] {
      let r = sim_two_clocks(ppm, 240)
      XCTAssertEqual(r.dropouts, 0, "\(ppm) ppm")
      XCTAssertEqual(r.overruns, 0, "\(ppm) ppm")
      XCTAssertLessThan(r.drift, 900, "\(ppm) ppm")
      XCTAssertLessThan(r.noise_db, -60, "\(ppm) ppm")
    }
    // Without correction, 300 ppm would empty the buffer well before that. Otherwise the test would prove nothing.
    XCTAssertLessThan(2048 / (44100 * 300e-6), 240)
  }

  func testAVoiceIsHeardOnceWhenItChangesRooms() {
    let r = sim_walk_out_and_back()
    XCTAssertLessThan(r.both_ms, 5)
    XCTAssertEqual(r.heard_once, 1, accuracy: 0.03)
    XCTAssertEqual(r.delay_after_pause, 0, "the main room is on time again after the next pause")
  }

  func testMusicIsInTimeInBothRooms() {
    let r = sim_music_click()
    XCTAssertLessThan(r.apart, 150)
    XCTAssertEqual(r.main_level, 0.707, accuracy: 0.02)
    XCTAssertGreaterThan(r.other_level, 0.6)
  }

  func testPauseCarriesOnWithTheSameWord() {
    let r = sim_pause_and_resume()
    XCTAssertEqual(r.loudest_while_paused, 0)
    XCTAssertGreaterThanOrEqual(r.words, 39)
    XCTAssertTrue(r.in_order)
    XCTAssertEqual(r.share, 0.99, accuracy: 0.02)
    XCTAssertGreaterThan(r.seconds_to_live, 0)
  }

  func testAGateThatOpensLateMissesNothing() {
    let r = sim_late_opening()
    XCTAssertEqual(r.leaked, 0)
    XCTAssertEqual(r.before, 0)
    XCTAssertEqual(r.after, 20)
    XCTAssertTrue(r.in_order)
    XCTAssertGreaterThan(r.most_behind, 1)
    XCTAssertTrue((0...6).contains(r.seconds_to_live), "\(r.seconds_to_live)")
  }

  func testClosingAndFullVolume() {
    let mic = rf_mic_create(48000)!
    defer { rf_mic_destroy(mic) }
    let tone = (0..<256).map { 0.3 * sinf(Float($0) * 0.1) }
    var out = tone
    func loudest(after skip: Int) -> Float {
      (0..<20).map { i in
        rf_mic_process(mic, tone, &out, 256)
        return i < skip ? 0 : out.map(abs).max()!
      }.max()!
    }
    rf_mic_open(mic, 0)
    XCTAssertGreaterThan(loudest(after: 0), 0.2)
    rf_mic_close(mic)
    XCTAssertEqual(loudest(after: 3), 0)
    rf_mic_set_gain(mic, 40)
    rf_mic_open(mic, rf_mic_now(mic))
    let peak = loudest(after: 0)
    XCTAssertTrue(peak > 0.8 && peak <= 1, "\(peak)")
  }

  /// What is said to Claude reaches Claude, once each time, and not the transcript.
  func testWordsThatOnlyClaudeHears() {
    let mic = rf_mic_create(48000)!, transcript = rf_mic_create(48000)!, claude = rf_create(48000, 48000, 1024)!
    defer {
      rf_mic_destroy(mic)
      rf_mic_destroy(transcript)
      rf_destroy(claude)
    }
    rf_mic_set_monitor(mic, transcript)
    rf_mic_open(mic, 0)
    rf_set_position(claude, 1)
    let sound = [Float](repeating: 0.5, count: 9600), room = [Float](repeating: 0, count: 480)
    sound.withUnsafeBufferPointer { sound in
      var words = rf_words(sound: sound.baseAddress!, frames: 9600), heard: [Float] = [],
        out = [Float](repeating: 0, count: 960)
      func pass(_ seconds: Double) {
        for _ in 0..<Int(seconds * 100) {
          rf_mic_feed(mic, claude, room, 1, 480)
          rf_other(claude, &out, 480)
          heard += out
        }
      }
      func loud() -> Int { heard.filter { $0 > 0.25 }.count / 2 }
      withUnsafePointer(to: &words) { words in
        pass(0.5)
        XCTAssertEqual(loud(), 0)
        for times in 1...2 {
          rf_mic_say(mic, words)
          pass(0.5)
          XCTAssertEqual(Double(loud()), 9600 * Double(times), accuracy: 100)
        }
        rf_mic_say(mic, words)
        pass(0.1)
        rf_mic_say(mic, nil)
        pass(0.5)
        XCTAssertEqual(Double(loud()), 9600 * 2.5, accuracy: 600)
      }
    }
    var copy = [Float](repeating: 1, count: 48000)
    XCTAssertTrue(rf_mic_copy(transcript, rf_mic_now(transcript) - 48000, 48000, &copy))
    XCTAssertEqual(copy.max() ?? 1, 0, accuracy: 0.001)
  }

  /// Claude takes total silence for a broken microphone, and ends the call.
  func testClaudeNeverHearsTotalSilence() {
    let claude = rf_create(48000, 44100, 1536)!
    defer { rf_destroy(claude) }
    rf_set_position(claude, 1)
    var sound = [Float](repeating: 1, count: 1024)
    func quietest() -> Float {
      sound.withUnsafeMutableBytes { bytes in
        var out = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
        return (0..<50).map { _ in
          rf_other_abl(claude, &out)
          return bytes.bindMemory(to: Float.self).map(abs).max()!
        }.min()!
      }
    }
    XCTAssertEqual(quietest(), 0, "a speaker may be silent")
    rf_set_whisper(claude, true)
    XCTAssertGreaterThan(quietest(), 1e-4, "even while no microphone is open")
    XCTAssertLessThan(sound.map(abs).max()!, 1e-3)
  }

  /// Nothing may hide that a microphone is muted, also not what the echo removal leaves behind.
  func testAMutedMicrophoneIsSilent() {
    let mic = rf_mic_create(48000)!, claude = rf_create(48000, 48000, 1024)!, played = rf_create(48000, 48000, 1024)!
    var cleaner = rf_cleaner(
      clean: { _, _, _, out, frames in for i in 0..<Int(frames) { out![i] = i % 2 == 0 ? 0.001 : -0.001 } },
      context: nil, played: played)
    withUnsafePointer(to: &cleaner) { cleaner in
      rf_mic_set_cleaner(mic, cleaner)
      func sounds(_ level: Float) -> UInt64 {
        let before = rf_mic_sounds(mic), sound = (0..<480).map { Float($0 % 2 * 2 - 1) * level }
        for _ in 0..<20 { rf_mic_feed(mic, claude, sound, 1, 480) }
        return rf_mic_sounds(mic) - before
      }
      XCTAssertGreaterThan(sounds(0.01), 30)
      _ = sounds(0)  // the rumble filter fades out
      XCTAssertEqual(sounds(0), 0)
      XCTAssertGreaterThan(sounds(0.00001), 30, "the quietest room is louder than that")
      rf_mic_set_cleaner(mic, nil)
    }
    [claude, played].forEach(rf_destroy)
    rf_mic_destroy(mic)
  }

  /// With nobody in the other room, nothing is collected for it.
  func testAlone() {
    let e = rf_create(44100, 44100, 2048)!
    defer { rf_destroy(e) }
    let sound = [Float](repeating: 0.1, count: 1024)
    var out = sound
    rf_set_alone(e, true)
    for _ in 0..<500 { rf_main(e, sound, &out, 512) }
    XCTAssertEqual(rf_get_stats(e).overruns, 0)
    rf_set_alone(e, false)
    for _ in 0..<500 { rf_main(e, sound, &out, 512) }
    XCTAssertGreaterThan(rf_get_stats(e).overruns, 0, "and with a speaker that never plays, it says so")
  }

  /// Some drivers send a sample now and then that isn't a number. Every filter would keep that for good.
  func testOneBrokenSampleIsSoonForgotten() {
    let mic = rf_mic_create(48000)!, engine = rf_create(48000, 48000, 1536)!
    defer {
      rf_mic_destroy(mic)
      rf_destroy(engine)
    }
    rf_set_position(engine, 1)
    rf_mic_open(mic, 0)
    var out = [Float](repeating: 0, count: 512)
    func send(broken: Float? = nil) {
      var sound = (0..<256).map { _ in Float.random(in: -0.1...0.1) }
      if let broken { sound[10] = broken }
      rf_mic_feed(mic, engine, sound, 1, 256)
      rf_other(engine, &out, 256)
    }
    for broken in [Float.nan, .infinity, -.infinity] {
      for _ in 0..<50 { send() }
      send(broken: broken)
      XCTAssertTrue(out.allSatisfy(\.isFinite))
      let before = rf_mic_sounds(mic)
      for _ in 0..<50 {
        send()
        XCTAssertTrue(out.allSatisfy(\.isFinite))
      }
      XCTAssertEqual(rf_mic_sounds(mic) - before, 50, "it is heard as before")
      XCTAssertTrue(rf_mic_level(mic) > 0.001)
    }
  }
}
