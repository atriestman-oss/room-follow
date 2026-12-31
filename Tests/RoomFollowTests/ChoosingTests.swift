import XCTest

@testable import RoomFollow

/// Whoever picks a microphone or a speaker in macOS has the last word.
final class ChoosingTests: XCTestCase {
  /// This app itself, as other apps see it.
  private static let us = "Room Follow"
  private static func isUseless(_ microphone: String) -> Bool { [us, "ceiling"].contains(microphone) }

  /// A Mac whose microphone is changed by its owner, by macOS and by this app.
  private struct Mac {
    var all: Set<String> = [us, "built-in", "desk"], chosen = "built-in"
    var isOn = true, hasSettingsOpen = false
    /// The one Claude hears because somebody picked it.
    var picked = ""
    private var setting = MicrophoneSetting()
    private(set) var t = 100.0, slept = 0.0
    /// How often this app has changed the Mac's microphone.
    private(set) var changes = 0

    init(chosen: String = "built-in", isOn: Bool = true) {
      self.chosen = chosen
      self.isOn = isOn
    }

    /// Looks every 2 seconds, like the app does.
    mutating func wait(_ seconds: Double) {
      let end = t + seconds
      while t < end {
        t = min(end, t + 2)
        look()
      }
    }
    /// And right after every change, a little late.
    mutating func look() {
      t += 0.05
      let isOpen = hasSettingsOpen
      let now = Choosing.Look(chosen: chosen, all: all, slept: slept, isChoosing: { isOpen })
      switch setting.next(now, isOn: isOn, spare: "built-in", at: t, isUseless: isUseless) {
      case .nothing: break
      case .goAlong(let id): picked = id == us ? "" : id
      case .forget: picked = ""
      case .putBack(let id):
        XCTAssertNotEqual(id, chosen, "nothing to change")
        setting.weChoose(id)
        changes += 1
        choose(id)
      }
    }
    mutating func choose(_ device: String) {
      chosen = device
      look()
    }
    /// macOS has none chosen for a moment.
    mutating func pick(_ device: String) {
      chosen = ""
      look()
      choose(device)
    }
    mutating func plugIn(_ device: String, switchesAfter delay: Double? = nil) {
      all.insert(device)
      look()
      guard let delay else { return }
      t += delay
      choose(device)
    }
    mutating func unplug(_ device: String, to next: String = "built-in") {
      all.remove(device)
      if chosen == device { choose(next) } else { look() }
    }
    mutating func sleep(_ hours: Double) { slept += hours * 3600 }
    mutating func turn(on: Bool) {
      isOn = on
      look()
    }
  }
  private func opened() -> Mac {
    var mac = Mac()
    mac.look()
    mac.wait(20)
    return mac
  }

  /// What happened on the day this was written: five clicks in the middle of a video call, and an older version undid each
  /// within a second.
  func testClickingAgainAndAgain() {
    var mac = opened()
    XCTAssertEqual(mac.chosen, "built-in", "being open changes nothing")
    for (pick, pause) in [("built-in", 1.5), ("desk", 1.7), ("built-in", 5.7), ("desk", 56), ("built-in", 0.2)] {
      mac.pick(pick)
      XCTAssertEqual(mac.chosen, pick)
      mac.wait(pause)
      XCTAssertEqual(mac.chosen, pick)
    }
    XCTAssertEqual(mac.picked, "built-in", "and Claude hears them through it, too")
    XCTAssertEqual(mac.changes, 0)
  }
  func testAPickOutlastsEverything() {
    var mac = opened()
    mac.pick("desk")
    mac.sleep(8)
    mac.wait(10)
    mac.turn(on: false)
    mac.wait(10)
    mac.turn(on: true)
    mac.wait(10)
    XCTAssertEqual([mac.chosen, mac.picked], ["desk", "desk"], "sleep, and switching the app off and on")
    mac.unplug("desk")
    mac.wait(10)
    XCTAssertEqual([mac.chosen, mac.picked], ["built-in", "desk"], "macOS chooses while it is gone")
    mac.plugIn("desk", switchesAfter: 0.3)
    mac.wait(60)
    XCTAssertEqual([mac.chosen, mac.picked], ["desk", "desk"], "unplugging it and back")
    XCTAssertEqual(mac.changes, 0)
  }
  func testPickingThisAppInMacOSGivesItBack() {
    var mac = opened()
    mac.pick("desk")
    XCTAssertEqual(mac.picked, "desk")
    mac.wait(20)
    mac.pick(Self.us)
    XCTAssertEqual([mac.chosen, mac.picked], [Self.us, ""])
    mac.wait(20)
    XCTAssertEqual(mac.changes, 0, "somebody who wants it as the Mac's microphone can have it")
    mac.unplug(Self.us)
    mac.wait(60)
    mac.plugIn(Self.us, switchesAfter: 0.3)
    mac.wait(60)
    XCTAssertEqual([mac.chosen, "\(mac.changes)"], [Self.us, "0"], "also after this app was closed for a while")
  }

  /// A headset connects, and macOS switches to it by itself. That is between macOS and its owner.
  func testWhatNobodyPickedIsNotAPick() {
    var mac = opened()
    mac.plugIn("headset", switchesAfter: 0.4)
    mac.wait(4)
    XCTAssertEqual([mac.chosen, mac.picked], ["headset", ""])
    mac.unplug("headset")
    mac.wait(4)
    XCTAssertEqual([mac.chosen, mac.picked], ["built-in", ""])
    XCTAssertEqual(mac.changes, 0)
  }
  /// Somebody connects a room's speaker, maybe in macOS's own menu. They want its sound, not its microphone.
  func testASpeakersOwnMicrophone() {
    for hasSettingsOpen in [false, true] {
      var mac = opened()
      mac.pick("desk")
      mac.wait(20)
      mac.hasSettingsOpen = hasSettingsOpen
      mac.plugIn("ceiling", switchesAfter: 0.8)
      XCTAssertEqual([mac.chosen, mac.picked], ["desk", "desk"], "back to the one they had")
      mac.wait(60)
      XCTAssertEqual(mac.changes, 1)
      mac.pick("ceiling")
      mac.wait(60)
      XCTAssertEqual([mac.chosen, mac.picked], ["ceiling", "ceiling"], "unless they click on it")
      mac.unplug("ceiling")
      mac.wait(60)
      mac.plugIn("ceiling", switchesAfter: 0.8)
      mac.wait(60)
      XCTAssertEqual(mac.chosen, "ceiling", "and then it is theirs, also when it comes back")
      XCTAssertEqual(mac.changes, 1)
    }
    var speaker = Choosing()
    _ = speaker.look(.init(chosen: "mac", all: ["mac"]), at: 0)
    let connected = Choosing.Look(chosen: "ceiling", all: ["mac", "ceiling"], isChoosing: { true })
    XCTAssertEqual(speaker.look(connected, at: 10), .byHand, "and the speaker itself is a pick")
  }
  /// The microphone goes, and macOS takes one that every other app hears nothing through.
  func testMacOSNeverChoosesThisAppByItself() {
    var mac = opened()
    mac.pick("desk")
    mac.wait(20)
    mac.unplug("desk", to: Self.us)
    XCTAssertEqual([mac.chosen, mac.picked], ["built-in", "desk"])
    mac.turn(on: false)
    mac.wait(20)
    mac.plugIn("ceiling", switchesAfter: 0.8)
    mac.wait(20)
    XCTAssertEqual(mac.chosen, "ceiling", "switched off, it changes nothing at all")
    XCTAssertEqual(mac.changes, 1)
  }
  func testAMicrophoneThatWasJustPluggedInCanBePicked() {
    var mac = opened()
    mac.hasSettingsOpen = true
    mac.plugIn("usb")
    mac.wait(3)
    mac.pick("usb")
    XCTAssertEqual(mac.picked, "usb")
  }
  func testWakingUpIsNotAPick() {
    var mac = opened()
    mac.sleep(8)
    mac.choose("desk")
    mac.wait(4)
    XCTAssertEqual([mac.chosen, mac.picked], ["desk", ""])
    mac.wait(10)
    mac.pick("built-in")
    XCTAssertEqual(mac.picked, "built-in", "a while later it is one")
  }
  func testWhileItIsOffItOnlyWatches() {
    var mac = Mac(isOn: false)
    mac.look()
    mac.pick("desk")
    mac.wait(20)
    XCTAssertEqual(mac.picked, "")
    mac.turn(on: true)
    mac.wait(20)
    XCTAssertEqual(mac.picked, "", "switching it on is the later click")
    XCTAssertEqual([mac.chosen, "\(mac.changes)"], ["desk", "0"])

    mac.pick("built-in")
    XCTAssertEqual(mac.picked, "built-in")
    mac.wait(20)
    mac.turn(on: false)
    mac.pick("desk")
    mac.wait(20)
    mac.turn(on: true)
    XCTAssertEqual(mac.picked, "", "and the pick before that is an old one")
  }
  func testSpeakers() {
    var speaker = Choosing(), all: Set<String> = ["mac", "desk"]
    func look(_ chosen: String, at t: Double) -> Choosing.Change {
      speaker.look(.init(chosen: chosen, all: all), at: t)
    }
    XCTAssertEqual(look("desk", at: 0), .none, "what was chosen before")
    XCTAssertEqual(look("mac", at: 1), .byHand)
    XCTAssertEqual(look("mac", at: 3), .none)
    all.insert("headphones")
    XCTAssertEqual(look("headphones", at: 10), .byItself, "just connected")
    XCTAssertEqual(look("desk", at: 11), .byHand)
    XCTAssertEqual(look("headphones", at: 30), .byHand)
    all.remove("headphones")
    XCTAssertEqual(look("", at: 40), .none, "macOS is still thinking")
    XCTAssertEqual(look("mac", at: 40.1), .byItself, "unplugged")
  }
  /// Room Follow was closed, then somebody picked another microphone, then they opened it again.
  func testPickedWhileItWasClosed() {
    let then = LastSeen(start: "today", microphone: "desk", all: ["usb", "desk", "mac"])
    func isPicked(_ change: (inout LastSeen) -> Void) -> Bool {
      var now = then
      change(&now)
      return now.hasPickedMicrophone(since: then)
    }
    XCTAssertFalse(isPicked { _ in })
    XCTAssertTrue(isPicked { $0.microphone = "mac" })
    XCTAssertFalse(isPicked { ($0.microphone, $0.start) = ("mac", "tomorrow") }, "the Mac has started again")
    XCTAssertFalse(isPicked { ($0.microphone, $0.all) = ("mac", ["usb", "mac"]) }, "the old one is gone")
    XCTAssertFalse(
      isPicked {
        $0.all.insert("headset")
        $0.microphone = "headset"
      }, "it has just come, so macOS may have switched by itself")
    var now = then
    now.microphone = "mac"
    XCTAssertFalse(now.hasPickedMicrophone(since: LastSeen()), "opened for the first time")
    let headset = "12-34-56-78-9A-BC:input"
    now.microphone = headset
    now.all.insert(headset)
    XCTAssertFalse(now.hasPickedMicrophone(since: LastSeen(start: "today", microphone: "desk", all: now.all)))
  }
}
