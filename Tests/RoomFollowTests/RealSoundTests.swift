import AVFoundation
import CEngine
import CoreAudio
import XCTest

@testable import RoomFollow

/// Through macOS's real sound system, and in real time. It plays only into BlackHole and listens only to that, so it makes
/// no sound and opens no microphone. But whoever uses BlackHole for something else would hear it, so it only runs if
/// somebody wants it to: `RF_REAL=1 swift test --filter RealSoundTests`
final class RealSoundTests: XCTestCase {
  private func freeCable(orInUse isInUse: Bool = false) throws -> Device {
    guard ProcessInfo.processInfo.environment["RF_REAL"] == "1" else { throw XCTSkip("nobody has asked for it") }
    guard let cable = Device.blackHole else { throw XCTSkip("BlackHole isn't installed") }
    guard isInUse || !cable.isRunning else { throw XCTSkip("another app is using BlackHole") }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      throw XCTSkip("this terminal may not use a microphone, and macOS counts BlackHole as one")
    }
    return cable
  }
  private func wait(_ seconds: Double) { RunLoop.main.run(until: Date() + seconds) }

  func testOneMicrophoneAfterTheOther() throws {
    let cable = try freeCable(), route = MicRoute()
    func open() throws -> MicLine {
      let line = try MicLine(cable, to: cable)
      try line.open()
      route.change(to: line)
      return line
    }
    var first: MicLine? = try open()
    let isGone = { [weak first] in first == nil }
    wait(1)
    let heard = rf_mic_now(first!.mic)
    XCTAssertEqual(Double(heard) / cable.rate, 1, accuracy: 0.4)
    XCTAssertFalse(route.isOutdated)
    route.restart(patience: 0)
    wait(1)
    XCTAssertGreaterThan(rf_mic_now(first!.mic), heard + UInt64(cable.rate / 2), "it has started once more")

    let second = try open()
    wait(1)
    let before = (rf_mic_now(first!.mic), rf_mic_now(second.mic))
    XCTAssertGreaterThan(before.1, 0)
    wait(0.5)
    XCTAssertEqual(rf_mic_now(first!.mic), before.0, "the first one has stopped")
    XCTAssertGreaterThan(rf_mic_now(second.mic), before.1)
    first = nil
    wait(1)
    XCTAssertTrue(isGone(), "and nothing is left of it")

    route.stop()
    wait(1)
    XCTAssertFalse(cable.isRunning, "nobody uses BlackHole any more")
  }

  /// How this app tells who wants its microphone from who uses BlackHole for something else. The microphone here is one
  /// that no other app sees, and nothing is played.
  func testWhoUsesBlackHoleForSomethingElse() throws {
    let cable = try freeCable(orInUse: true)
    let what: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Room Follow test", kAudioAggregateDeviceUIDKey: "room-follow-test",
      kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceMainSubDeviceKey: cable.uid,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: cable.uid]],
    ]
    var id = AudioObjectID(0)
    try CA.check(AudioHardwareCreateAggregateDevice(what as CFDictionary, &id), "Adding a device")
    defer { AudioHardwareDestroyAggregateDevice(id) }
    let ours = Device(id: id)
    for device in [cable, ours] {
      let audition = Audition(device, patience: 3)
      wait(1)
      XCTAssertTrue(cable.isRunning)
      XCTAssertEqual(ours.isRunning, device == ours)
      audition.stop()
      wait(1)
      XCTAssertFalse(ours.isRunning)
    }
  }

  func testListeningOnTheSide() throws {
    let cable = try freeCable(), audition = Audition(cable, patience: 3)
    var findings: [Tryout.Finding] = []
    for _ in 0..<10 {
      wait(0.25)
      if let finding = audition.look(at: uptime()) { findings.append(finding) }
    }
    XCTAssertFalse(findings.isEmpty)
    XCTAssertTrue(findings.allSatisfy { $0 == .zeros }, "it runs, but nobody plays into it")
    audition.stop()
    wait(1)
    XCTAssertFalse(cable.isRunning)
  }
}
