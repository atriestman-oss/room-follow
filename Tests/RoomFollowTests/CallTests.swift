import XCTest

@testable import RoomFollow

final class CallTests: XCTestCase {
  func testABlinkIsNotAHangUp() {
    let apps = ClaudeApps()
    func look(_ mic: [String], _ speaker: [String]? = nil) -> [String] {
      apps.update(microphone: mic, speaker: speaker ?? mic)
    }
    XCTAssertEqual(look(["Claude 1"], []), [], "dictation isn't a call")
    XCTAssertEqual(look(["Claude 1"]), ["Claude 1"])
    XCTAssertEqual(look(["Claude 1"], []), ["Claude 1"], "it stays one while Claude is quiet")
    XCTAssertEqual(look([]), ["Claude 1"])
    XCTAssertEqual(look(["Claude 1"]), ["Claude 1"])
    XCTAssertEqual(look(["Claude 1", "Claude 2"]), ["Claude 1", "Claude 2"], "the newest is last")
    _ = look(["Claude 2"])
    _ = look(["Claude 2"])
    XCTAssertEqual(look(["Claude 2"]), ["Claude 2"])
  }

  func testTellsClaudeAppsApart() {
    XCTAssertEqual(
      ClaudeApps.name(["x", "--user-data-dir=/Users/me/Library/Application Support/Claude-2"]), "Claude 2")
    XCTAssertEqual(ClaudeApps.name(["x", "--user-data-dir=/a b/Claude"]), "Claude 1")
    XCTAssertEqual(ClaudeApps.name(["x"]), "Claude 1")
  }

  func testOneClaudeIsJustCalledClaude() {
    var names = ClaudeNames()
    names.saw(["Claude 1"])
    XCTAssertEqual(names.title("Claude 1"), "Claude")
    XCTAssertEqual(names.name(titled: "Claude"), "Claude 1")
    names.saw(["Claude 2"])
    XCTAssertEqual(names.title("Claude 1"), "Claude 1")
    XCTAssertEqual(names.name(titled: "Claude 2"), "Claude 2")
  }

  func testTheOlderCallIsHungUp() {
    var rule = OneCall()
    XCTAssertEqual(rule.hangUp(["A"], at: 0), [])
    XCTAssertEqual(rule.hangUp(["A", "B"], at: 1), [], "something that only blinks isn't a call")
    XCTAssertEqual(rule.hangUp(["A", "B"], at: 2), ["A"])
    XCTAssertEqual(rule.hangUp(["A", "B"], at: 3), [])
    XCTAssertEqual(rule.hangUp(["A", "B"], at: 12.1), ["A"], "tried again after 10 s")
    XCTAssertEqual(rule.hangUp(["B"], at: 13), [])
    XCTAssertEqual(rule.hangUp(["B", "A"], at: 14), [])
    XCTAssertEqual(rule.hangUp(["B", "A"], at: 15), ["B"], "now B is the older one")
    XCTAssertFalse(rule.stuck(at: 20))
    XCTAssertTrue(rule.stuck(at: 27))
    var stubborn = OneCall()
    XCTAssertEqual((0..<200).flatMap { stubborn.hangUp(["A", "B"], at: Double($0)) }, ["A", "A", "A"])
  }

  @MainActor func testEachCallHasItsOwnTranscript() {
    let apps = ClaudeApps(), t = Transcript()
    func look(_ names: [String]) { t.follow(apps.update(microphone: names, speaker: names)) }
    func say(_ text: String) { t.put(.claude, "Claude", text, true) }
    look(["Claude 1"])
    say("one")
    look([])
    look(["Claude 1"])
    say("still one")
    for _ in 0..<3 { look([]) }
    XCTAssertEqual(t.calls.map(\.live), [false])
    look(["Claude 2"])
    say("two")
    t.viewing = 1
    XCTAssertEqual(t.shown, 1)
    look(["Claude 2", "Claude 1"])
    say("three")
    XCTAssertEqual(t.calls.map(\.name), ["Claude 1", "Claude 2", "Claude 1"])
    XCTAssertEqual(t.lines.map(\.call), [1, 1, 2, 3])
    XCTAssertEqual(t.shown, 3, "a new call is shown right away")
    t.viewing = 1
    t.clear()
    XCTAssertEqual(t.lines.map(\.call), [2, 3])
    XCTAssertEqual(t.calls.map(\.id), [2, 3])
  }

  @MainActor func testTranscriptGrowsAndLeavesOutTheEcho() {
    let t = Transcript()
    t.put(.microphone, "You", "turn", false)
    t.put(.microphone, "Sam", "turn it", false)
    t.put(.microphone, "Sam", "turn it down", true)
    XCTAssertEqual(t.lines, [Line(id: 1, who: "Sam", text: "turn it down", final: true)])
    t.put(.microphone, "You", "never mind", false)
    t.put(.microphone, "You", "", true)
    XCTAssertEqual(t.lines.count, 1, "taken back")
    t.put(.claude, "Claude", "The door is open and the lights are on", true)
    t.put(.microphone, "You", "the lights are on and the door is open", true)
    t.put(.microphone, "You", "turn them off then please", true)
    XCTAssertEqual(
      t.lines.map(\.text).suffix(2), ["The door is open and the lights are on", "turn them off then please"])
  }

  func testHearsItsName() {
    func hears(_ s: String) -> Bool { hearsName(s.split(separator: " ").map(String.init)) != nil }
    for s in [
      "Claude what time is it", "hey Claude", "so I said hey cloud turn it down", "Cloud, open the app", "Okay Claude.",
    ] {
      XCTAssertTrue(hears(s), s)
    }
    for s in ["put it in the cloud", "are you coming over later", "cloudy today", "", "the cloud storage is full"] {
      XCTAssertFalse(hears(s), s)
    }
  }
}
