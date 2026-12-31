import XCTest

@testable import RoomFollow

final class SettingsTests: XCTestCase {
  func testPicturesLeaveMySettingsAlone() {
    let key = "test \(UUID())"
    defer { UserDefaults.standard.removeObject(forKey: key) }
    keep(key, 1)
    Settings.areReal = false
    keep(key, 2)
    XCTAssertEqual(setting(key, 0), 0)
    Settings.areReal = true
    XCTAssertEqual(setting(key, 0), 1)
  }

  /// A picture is a `Model`, too, and once it made BlackHole this Mac's microphone.
  @MainActor func testPicturesLeaveTheMicrophoneAlone() {
    Settings.areReal = false
    defer { Settings.areReal = true }
    let before = Device.normalInput, all = Device.all, isMuted = Device.blackHole?.isMuted, m = Model(live: false)
    m.on = true
    m.onlyMe = false
    m.micChoice = "another one"
    m.picked = Choice(uid: "one more", name: "")
    m.go("somewhere else")
    m.refresh()
    m.isCableMuted = true
    XCTAssertTrue(m.voiceNotices.contains { $0.id == "cable" && !$0.button.isEmpty })
    XCTAssertTrue(m.voiceNotices.allSatisfy(m.notices.contains), "the Mac and the iPhone say the same")
    ["mic", "cable", "speaker"].forEach(m.act)
    XCTAssertFalse(m.notices.contains { $0.id == "cable" })
    XCTAssertEqual(m.seen, LastSeen(), "it didn't even look")
    XCTAssertEqual(Device.normalInput, before)
    XCTAssertEqual(Device.blackHole?.isMuted, isMuted)
    XCTAssertEqual(Device.all, all, "and other apps have no new microphone")
    XCTAssertFalse(m.mic.running)
    XCTAssertNil(m.router.engine)
  }

  /// Somebody who has switched it off, or hasn't switched it on yet, wants to be left alone.
  @MainActor func testOnlyItsSwitchTurnsItOn() {
    Settings.areReal = false
    defer { Settings.areReal = true }
    let m = Model(live: false)
    m.knowsMe = true
    m.friends = ["Sam"]
    XCTAssertFalse(m.introduces, "that says something to Claude, between somebody's own words")
    for command in [
      ["out": Tile.mainRoom], ["volume": "50"], ["auto": "1"], ["teach": "1"], ["pause": "1"], ["mic": Tile.iPhone],
      ["learnVoice": "0"], ["introduces": "1"], ["notice": "mic"], ["view": "0"],
    ] {
      m.phoneAsks(command)
      XCTAssertFalse(m.on, "\(command)")
    }
    XCTAssertFalse(m.paused)
    XCTAssertEqual(m.teaching, "")
    XCTAssertNil(m.voiceLearning)
    m.phoneAsks(["on": "1"])
    XCTAssertTrue(m.on)
  }

  /// Two at once would take the microphone away from each other.
  @MainActor func testKnowsWhetherItIsAlreadyOpen() throws {
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty else {
      throw XCTSkip("no Finder here")  // which is always open, where people are
    }
    let open = try XCTUnwrap(AppDelegate.otherCopy(of: "Finder"))
    XCTAssertNil(AppDelegate.otherCopy(of: "Finder", not: open.processIdentifier), "that one is closing")
    XCTAssertNil(AppDelegate.otherCopy(of: "nobody has this"))
  }
}
