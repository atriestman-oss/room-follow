import CEngine
import XCTest

@testable import RoomFollow

/// Pretend evenings: does the microphone follow the room, and is Claude ever without ears?
final class MicPickerTests: XCTestCase {
  private enum Sends {
    case sound
    /// It is there, but muted. Or it is an iPhone in somebody's hand.
    case zeros
    /// Unplugged, or no Wi-Fi.
    case nothing
  }
  private let desk = "desk", mac = "mac", usb = "usb", app = Tile.iPhone, continuity = "continuity", buds = "buds"
  private var bedroom: [String] { [desk, mac] }
  /// Claude is in the living room, with the iPhone app open.
  private var living: [String] { [app, continuity, desk, mac] }

  /// Listens to a pretend microphone the way the app listens to a real one.
  private final class Ear {
    private let mic = rf_mic_create(16000)!
    var pulse: Pulse
    private var tryout: Tryout
    init(at t: Double, patience: Double) {
      (pulse, tryout) = (Pulse(since: t + patience), Tryout(patience: patience, at: t))
    }
    deinit { rf_mic_destroy(mic) }

    private func hear(_ what: Sends) {
      guard what != .nothing else { return }
      let sound = (0..<64).map { _ in what == .zeros ? 0 : Float.random(in: -0.01...0.01) }
      var unused = sound
      rf_mic_process(mic, sound, &unused, 64)
    }
    /// For Claude.
    func hear(_ what: Sends, at t: Double, zerosCount: Bool) {
      hear(what)
      pulse.look(at: mic, t, zerosCount: zerosCount)
    }
    /// On the side.
    func tryOut(_ what: Sends, at t: Double) -> Tryout.Finding? {
      hear(what)
      return tryout.look(at: mic, t)
    }
  }

  private struct Result {
    /// What Claude hears from when on.
    var changes: [(at: Double, mic: String)] = []
    /// When each microphone was opened, for Claude or on the side.
    var opened: [String: [Double]] = [:]
    var deaf = 0.0, restarts = 0
    func mic(at t: Double) -> String { changes.last { $0.at <= t }?.mic ?? "" }
  }

  /// - Parameters:
  ///   - fits: the list at a moment.
  ///   - chosen: the one somebody has chosen by hand by then.
  ///   - clicks: when somebody clicks on a microphone or a room.
  ///   - calls: is somebody listening at a moment?
  ///   - pauses: has somebody paused it at a moment?
  ///   - naps: when the Mac sleeps for a while.
  ///   - broken: can't this one be started at a moment?
  ///   - muted: is this one muted in macOS at a moment?
  ///   - covered: is this one in a MacBook that is closed at a moment?
  ///   - sends: what a microphone sends at a moment, if it is open.
  private func evening(
    _ seconds: Double, fits: (Double) -> [String], chosen: (Double) -> String = { _ in "" }, clicks: [Double] = [],
    calls: (Double) -> Bool = { _ in true }, pauses: (Double) -> Bool = { _ in false }, naps: [Double] = [],
    broken: (String, Double) -> Bool = { _, _ in false }, muted: @escaping (String, Double) -> Bool = { _, _ in false },
    covered: @escaping (String, Double) -> Bool = { _, _ in false },
    sends: @escaping (String, Double) -> Sends = { _, _ in .sound }
  ) -> Result {
    let shy: Set<String> = [continuity, buds]
    var picker = MicPicker(), r = Result(), current = "", ear: Ear?, side: [String: Ear] = [:]
    var openSince: [String: Double] = [:], asked: Double?

    for t in stride(from: 0.0, to: seconds, by: 0.25) {
      if clicks.contains(t) { picker.clicked() }
      guard calls(t) else {
        picker.rest()
        (current, ear, side, openSince, asked) = ("", nil, [:], [:], nil)
        continue
      }
      if pauses(t) {
        picker.wait(at: t)
        ear?.pulse.startOver(since: t + 2)
        side = [:]
        continue
      }
      /// Headphones and iPhones take 2 seconds to start, and the iPhone app 1 from being asked.
      func now(_ id: String) -> Sends {
        if id == app { return asked.map { t - $0 >= 1 } == true ? sends(id, t) : .nothing }
        return t - (openSince[id] ?? .infinity) >= (shy.contains(id) ? 2 : 0.1) ? sends(id, t) : .nothing
      }
      asked = picker.wantsPhone ? asked ?? t : nil
      if naps.contains(t) { ear?.pulse.startOver(since: t + 2) }
      ear?.hear(now(current), at: t, zerosCount: current == app)

      var look = MicPicker.Look(fitting: fits(t), chosen: chosen(t), shy: shy, iPhone: continuity)
      look.isMuted = { muted($0, t) }
      look.isCovered = { covered($0, t) }
      look.current = current
      look.pulse = ear?.pulse ?? Pulse()
      look.phoneSends = now(app) == .sound
      for (id, ear) in side { look.tryouts[id] = ear.tryOut(now(id), at: t) }

      func open(_ id: String) {
        guard openSince[id] == nil, id != app, !broken(id, t) else { return }
        openSince[id] = t
        r.opened[id, default: []].append(t)
      }
      func use(_ id: String) {
        guard !broken(id, t) else { return picker.failed(id, at: t) }
        XCTAssertNotEqual(id, current)
        open(id)
        current = id
        ear = Ear(at: t, patience: shy.contains(id) ? 4 : 0)
        r.changes.append((t, id))
      }
      switch picker.next(look, at: t) {
      case .stay: break
      case .use(let id): use(id)
      case .restart:
        r.restarts += 1
        openSince[current] = t
        ear?.pulse.startOver(since: t + (shy.contains(current) ? 4 : 0))
      }
      side = side.filter { picker.trying.contains($0.key) && $0.key != current }
      for id in picker.trying where side[id] == nil && id != current {
        side[id] = Ear(at: t, patience: shy.contains(id) ? 8 : 2)
        open(id)
      }
      openSince = openSince.filter { $0.key == current || side[$0.key] != nil }
      if current.isEmpty || now(current) != .sound { r.deaf += 0.25 }
    }
    return r
  }

  // MARK: From room to room

  func testFollowsClaudeToTheOtherRoomAndBack() {
    let r = evening(120, fits: { $0 >= 10 && $0 < 60 ? living : bedroom })
    XCTAssertEqual(r.mic(at: 9), desk)
    XCTAssertEqual(r.mic(at: 12), app, "within 2 seconds")
    XCTAssertEqual(r.mic(at: 59), app)
    XCTAssertEqual(r.mic(at: 61), desk, "within a second")
    XCTAssertEqual(r.changes.count, 3, "and nothing else, not even for a moment")
    XCTAssertNil(r.opened[continuity], "the app is enough, so macOS never wakes the iPhone")
    XCTAssertLessThanOrEqual(r.deaf, 0.25)
  }

  /// What went wrong once: the iPhone was in somebody's hand, and macOS got a few seconds of sound from it at a time.
  func testAniPhoneInTheHand() {
    func sends(_ mic: String, _ t: Double) -> Sends {
      mic != continuity || t.truncatingRemainder(dividingBy: 50) < 20 ? .sound : .zeros
    }
    let without = evening(600, fits: { _ in [continuity, desk, mac] }, sends: sends)
    let wakes = without.opened[continuity]!.count
    XCTAssertLessThan(wakes, 8, "tried less and less often")
    XCTAssertLessThan(without.deaf, 2.0 * Double(wakes + 1), "2 seconds each time at most")

    let with = evening(600, fits: { $0 < 100 ? [continuity, desk, mac] : living }, sends: sends)
    XCTAssertEqual(with.mic(at: 102.5), app, "opening the app settles it")
    XCTAssertEqual(with.changes.last?.mic, app)
    XCTAssertLessThan(with.changes.last!.at, 103)
    XCTAssertTrue(with.opened[continuity]!.allSatisfy { $0 < 100 })
  }

  func testAShortGapInTheWiFi() {
    let r = evening(100, fits: { _ in living }, sends: { $0 != Tile.iPhone || $1 < 30 || $1 >= 34 ? .sound : .nothing })
    XCTAssertEqual(r.mic(at: 29), app)
    XCTAssertEqual(r.mic(at: 32), desk, "another one steps in")
    XCTAssertEqual(r.mic(at: 35), app, "and it comes right back")
    XCTAssertLessThan(r.deaf, 2.5)
    XCTAssertNil(r.opened[continuity], "too short to wake the iPhone through macOS")
  }

  func testComingBackFromAPause() {
    let r = evening(
      200, fits: { _ in living }, pauses: { $0 >= 100 && $0 < 160 },
      sends: { $0 != Tile.iPhone || $1 < 100 || $1 >= 165 ? .sound : .nothing })
    XCTAssertEqual(r.mic(at: 164), desk, "the app needs a moment")
    XCTAssertEqual(r.mic(at: 166), app)
    XCTAssertNil(r.opened[continuity], "but nobody thinks that it is gone")
  }

  func testAnAppThatMayNotUseItsMicrophone() {
    let r = evening(60, fits: { _ in living }, sends: { mic, _ in mic == Tile.iPhone ? .nothing : .sound })
    XCTAssertEqual(r.mic(at: 5), desk)
    XCTAssertEqual(r.opened[continuity]?.count, 1, "then macOS is asked for the iPhone's microphone")
    XCTAssertEqual(r.mic(at: 12), continuity)
    XCTAssertLessThanOrEqual(r.deaf, 0.25)
  }

  // MARK: Microphones that don't work

  /// A MacBook with its lid closed: its microphone is there, and sends nothing.
  func testTheFirstChoiceIsDeaf() {
    let r = evening(900, fits: { _ in [mac, usb] }, sends: { mic, _ in mic == "mac" ? .zeros : .sound })
    XCTAssertEqual(r.changes.map(\.mic), [mac, usb], "once, and never again")
    XCTAssertLessThanOrEqual(r.deaf, 2, "in a quarter of an hour")
    let opened = evening(900, fits: { _ in [mac, usb] }, sends: { $0 == "usb" || $1 > 300 ? .sound : .zeros })
    XCTAssertEqual(opened.changes.map(\.mic), [mac, usb, mac], "and it notices when somebody opens the lid")
    XCTAssertLessThan(opened.changes.last!.at, 313)
  }
  func testAShortSilenceDoesNotBringTheDeafOneBack() {
    let r = evening(
      900, fits: { _ in [mac, usb] },
      sends: { mic, t in mic == "mac" ? .zeros : t < 300 || t >= 302 ? .sound : .nothing })
    XCTAssertEqual(r.changes.map(\.mic), [mac, usb])
    XCTAssertLessThanOrEqual(r.deaf, 4, "2 seconds in the beginning, and 2 in the middle")
  }
  func testOneThatCannotBeStarted() {
    let r = evening(900, fits: { _ in [usb, mac] }, broken: { mic, _ in mic == "usb" })
    XCTAssertEqual(r.changes.map(\.mic), [mac])
    XCTAssertLessThanOrEqual(r.deaf, 0.75, "no holes")
  }
  func testUnpluggedInTheMiddleOfAWord() {
    let r = evening(60, fits: { $0 < 30 ? [usb, mac] : [mac] }, sends: { $0 == "usb" && $1 >= 30 ? .nothing : .sound })
    XCTAssertEqual(r.changes.map(\.mic), [usb, mac])
    XCTAssertLessThanOrEqual(r.deaf, 1.25)
  }
  /// Claude would take nothing at all for a broken microphone. So the line stays, with a whisper of noise on it.
  func testTheOnlyOneIsUnplugged() {
    let r = evening(
      120, fits: { $0 < 20 || $0 >= 70 ? [desk] : [] }, sends: { $1 < 20 || $1 >= 70 ? .sound : .nothing })
    XCTAssertEqual(r.changes.map(\.at).filter { $0 > 1 && $0 < 70 }, [], "nobody closes it")
    XCTAssertEqual(r.mic(at: 119), desk)
    XCTAssertLessThan(r.deaf, 52)
  }
  func testNothingWorksForAWhile() {
    let r = evening(120, fits: { _ in [desk] }, sends: { $1 < 20 || $1 > 70 ? .sound : .nothing })
    XCTAssertGreaterThan(r.restarts, 1)
    XCTAssertLessThan(r.restarts, 8)
    XCTAssertEqual(r.mic(at: 119), desk)
    XCTAssertLessThan(r.deaf, 52)
    XCTAssertEqual(evening(5, fits: { _ in [] }).changes.count, 0)
  }

  // MARK: Headphones

  func testHeadphonesThatStartSlowly() {
    let r = evening(60, fits: { _ in [buds, desk, mac] })
    XCTAssertEqual(r.changes.map(\.mic), [desk, buds], "until they are ready, Claude hears another one")
    XCTAssertLessThanOrEqual(r.deaf, 0.25)
    XCTAssertEqual(r.opened[buds]?.count, 1)
    XCTAssertNil(r.opened[mac])
    let picked = evening(60, fits: { _ in [buds, desk, mac] }, chosen: { _ in "buds" })
    XCTAssertEqual(picked.changes.map(\.mic), [buds], "whoever has picked them is heard through nothing else")
    XCTAssertEqual(Array(picked.opened.keys), [buds])
  }
  /// Their sound turns into that of a phone call when their microphone opens. So that is the last resort.
  func testNobodyWakesHeadphonesWithoutNeed() {
    let gap = evening(
      300, fits: { _ in [desk, mac, buds] }, sends: { $0 == "desk" && $1 >= 100 && $1 < 110 ? .nothing : .sound })
    XCTAssertNil(gap.opened[buds])
    XCTAssertEqual(gap.changes.map(\.mic), [desk, mac, desk])
    let last = evening(
      300, fits: { _ in [desk, mac, buds] }, sends: { mic, t in mic == "buds" || t < 100 ? .sound : .nothing })
    XCTAssertEqual(last.mic(at: 299), buds, "with nothing else left, they are found")
    XCTAssertLessThan(last.deaf, 10)
  }

  /// The way to the next room, and a microphone that is unplugged, are over in a moment.
  func testNobodyWakesHeadphonesInBetween() {
    let walk = evening(120, fits: { ($0 >= 10 && $0 < 60 ? living : bedroom) + [buds] })
    XCTAssertEqual(walk.changes.map(\.mic), [desk, app, desk])
    XCTAssertNil(walk.opened[buds])
    let unplugged = evening(
      60, fits: { $0 < 30 ? [usb, mac, buds] : [mac, buds] }, sends: { $0 == "usb" && $1 >= 30 ? .nothing : .sound })
    XCTAssertEqual(unplugged.changes.map(\.mic), [usb, mac])
    XCTAssertNil(unplugged.opened[buds])
  }

  // MARK: Muted

  /// The one on the desk is muted from then on.
  private func muting(at start: Double, _ end: Double = .infinity) -> (String, Double) -> Sends {
    { $0 == "desk" && $1 >= start && $1 < end ? .zeros : .sound }
  }

  /// Whoever mutes their microphone doesn't want to be heard through the one next to it.
  func testMutingAMicrophoneOpensNoOther() {
    for start in [1.0, 60] {
      let r = evening(900, fits: { _ in [desk, mac, usb] }, sends: muting(at: start, 800))
      XCTAssertEqual(r.changes.map(\.mic), [desk], "after \(start) s")
      XCTAssertEqual(Array(r.opened.keys), [desk])
      XCTAssertEqual(r.restarts, 0)
    }
  }
  func testAClickEndsAMute() {
    let picked = evening(
      300, fits: { $0 < 200 ? [desk, mac, usb] : [usb, desk, mac] }, chosen: { $0 < 200 ? "" : "usb" }, clicks: [200],
      sends: muting(at: 60))
    XCTAssertEqual(picked.changes.map(\.mic), [desk, usb], "they have picked another one")
    XCTAssertLessThan(picked.changes.last!.at, 201)
    XCTAssertNil(picked.opened[mac], "and only that one opens")
    let moved = evening(300, fits: { $0 < 200 ? bedroom : living }, clicks: [200], sends: muting(at: 60))
    XCTAssertEqual(moved.changes.map(\.mic), [desk, app], "or they are in another room")
    XCTAssertNil(moved.opened[mac])
    XCTAssertNil(moved.opened[continuity])
    let gone = evening(
      300, fits: { $0 < 200 ? [desk, mac] : [mac] },
      sends: { $0 != "desk" || $1 < 60 ? .sound : $1 < 200 ? .zeros : .nothing })
    XCTAssertEqual(gone.changes.map(\.mic), [desk, mac], "unplugging it is as good as a click")
    XCTAssertEqual(gone.changes.last!.at, 205, accuracy: 0.5)
  }
  /// The app may not use the microphone, and macOS gets nothing from an iPhone that is in somebody's hand.
  func testWhatTheyClickOnDoesNotWork() {
    let r = evening(
      300, fits: { $0 < 200 ? bedroom : living }, clicks: [200],
      sends: { mic, t in
        mic == Tile.iPhone ? .nothing : mic == "continuity" || mic == "desk" && t >= 60 ? .zeros : .sound
      })
    XCTAssertEqual(r.changes.map(\.mic), [desk, mac], "they no longer want to be muted")
    XCTAssertEqual(r.changes.last!.at, 210, accuracy: 1, "but the iPhone gets its chance first")
  }
  /// Headphones connect, the iPhone app opens, or a speaker disconnects and Claude goes back to the main room.
  func testNothingElseEndsAMute() {
    for better in [buds, app, usb, mac] {
      let now = [better] + bedroom.filter { $0 != better }
      let r = evening(300, fits: { $0 < 200 ? bedroom : now }, sends: muting(at: 60))
      XCTAssertEqual(r.changes.map(\.mic), [desk], "nobody has clicked on \(better)")
      XCTAssertEqual(Array(r.opened.keys), [desk])
    }
    let back = evening(300, fits: { $0 < 20 || $0 >= 200 ? [app, desk, mac] : [desk, mac] }, sends: muting(at: 60))
    XCTAssertEqual(back.changes.map(\.mic), [desk, app, desk], "it was there before, and comes back")
  }
  /// It sleeps along with the Mac, or stops for a moment because another app has changed its sample rate.
  func testStaysMutedWhenNothingArrivesForAWhile() {
    let nap = evening(300, fits: { _ in [desk, mac] }, naps: [200], sends: muting(at: 60))
    XCTAssertEqual(nap.changes.map(\.mic), [desk])
    let slow = evening(
      300, fits: { $0 >= 200 && $0 < 203 ? [mac] : [desk, mac] }, naps: [200],
      sends: { $0 != "desk" || $1 < 60 ? .sound : $1 >= 200 && $1 < 203 ? .nothing : .zeros })
    XCTAssertEqual(slow.changes.map(\.mic), [desk], "some take a moment until they are there again")
    XCTAssertEqual(
      evening(300, fits: { _ in [desk, mac] }, naps: [200]).changes.map(\.mic), [desk], "nor without a mute")
    for gap in [0.5, 0.75, 1, 1.25, 4, 30] {
      let r = evening(
        300, fits: { _ in [desk, mac] },
        sends: { $0 != "desk" || $1 < 60 ? .sound : $1 >= 200 && $1 < 200 + gap ? .nothing : .zeros })
      XCTAssertEqual(r.changes.map(\.mic), [desk], "\(gap) s")
      XCTAssertEqual(r.restarts, gap < 8 ? 0 : 3, "and if it is stuck, it starts again")
    }
  }
  func testStillMutedInTheNextCall() {
    let calls = { (t: Double) in t < 100 || t >= 200 }
    let r = evening(
      300, fits: { _ in [usb, desk, mac] }, calls: calls,
      sends: { $0 == "usb" ? .nothing : $0 == "desk" && $1 >= 60 ? .zeros : .sound })
    XCTAssertEqual(r.changes.map(\.mic), [usb, desk, desk], "even if it is only the second choice")
    let slow = evening(
      300, fits: { _ in bedroom }, calls: calls, broken: { $0 == "desk" && $1 >= 200 && $1 < 202 },
      sends: muting(at: 60))
    XCTAssertEqual(slow.changes.map(\.mic), [desk, desk], "or if it doesn't start at once")
    let off = evening(300, fits: { _ in bedroom }, calls: calls, sends: muting(at: 60, 150))
    XCTAssertEqual(off.changes.map(\.mic), [desk, desk])
    XCTAssertLessThanOrEqual(off.deaf, 41, "it works again")
    let clicked = evening(
      300, fits: { $0 < 150 ? bedroom : living }, clicks: [150], calls: calls, sends: muting(at: 60))
    XCTAssertEqual(clicked.mic(at: 203), app, "unless they have clicked on another room in between")
  }
  /// They pick another one, and mute the old one while the new one isn't ready yet.
  func testAClickCountsUntilItHasComeTrue() {
    let r = evening(
      300, fits: { $0 < 100 ? [desk, mac] : [buds, desk, mac] }, chosen: { $0 < 100 ? "" : "buds" }, clicks: [100],
      sends: muting(at: 101))
    XCTAssertEqual(r.changes.map(\.mic), [desk, buds])
    XCTAssertLessThan(r.changes.last!.at, 104)
    // The app in the living room can't send. So they go on through the one on the desk, and mute that a minute later.
    let settled = evening(
      600, fits: { $0 < 100 ? bedroom : [app, desk, mac] }, clicks: [100],
      sends: { $0 == Tile.iPhone ? $1 < 300 ? .nothing : .sound : $0 == "desk" && $1 >= 160 ? .zeros : .sound })
    XCTAssertEqual(settled.changes.map(\.mic), [desk], "that click is long gone when the app works again")
  }
  /// Another one had to step in, and is muted. Then they click on the best one, which has been first in the list before.
  func testClickingOnTheBestOneWhileTheStandInIsMuted() {
    let r = evening(
      300, fits: { _ in [usb, desk, mac] }, chosen: { $0 < 150 ? "" : "usb" }, clicks: [150],
      sends: { mic, t in
        mic == "usb" ? (t < 100 ? .nothing : .sound) : mic == "desk" && t >= 60 ? .zeros : .sound
      })
    XCTAssertEqual(r.mic(at: 149), desk, "it works again, but nobody has clicked")
    XCTAssertEqual(r.mic(at: 152), usb)
  }
  func testAMuteIsHistoryOnceSomebodyIsHeard() {
    let r = evening(
      400, fits: { $0 >= 100 && $0 < 150 ? [mac] : [desk, mac] }, calls: { $0 < 200 || $0 >= 210 },
      sends: { $0 != "desk" || $1 < 60 ? .sound : $1 >= 100 && $1 < 150 ? .nothing : .zeros })
    XCTAssertEqual(r.mic(at: 160), mac, "it was unplugged, and Claude has heard them since")
    XCTAssertEqual(r.mic(at: 399), mac, "also in the next call")
  }
  /// The iPhone app loses the Wi-Fi and comes back, while the microphone that stepped in for it is muted.
  func testMutedWhileAnotherOneComesAndGoes() {
    let r = evening(
      300, fits: { $0 < 20 || $0 > 100 && $0 < 110 ? [desk, mac] : [app, desk, mac] },
      sends: { $0 == Tile.iPhone ? .nothing : $0 == "desk" && $1 > 60 ? .zeros : .sound })
    XCTAssertEqual(r.changes.map(\.mic), [desk])
    XCTAssertNil(r.opened[mac])
  }
  func testABetterOneComesToLifeWhileThisOneIsMuted() {
    let r = evening(
      300, fits: { _ in [usb, desk, mac] },
      sends: { mic, t in
        mic == "usb" ? (t < 100 ? .nothing : .sound) : mic == "desk" && t >= 60 && t < 200 ? .zeros : .sound
      })
    XCTAssertEqual(r.mic(at: 199), desk, "it stays muted")
    XCTAssertEqual(r.opened[usb]!.filter { $0 > 63 && $0 < 200 }, [], "and nobody even listens to the better one")
    XCTAssertEqual(r.mic(at: 215), usb)
    XCTAssertNil(r.opened[mac]?.first { $0 > 10 })
  }
  func testAPickThatIsMuted() {
    let r = evening(
      300, fits: { $0 < 60 ? [desk, mac] : [usb, desk, mac] }, chosen: { $0 < 60 ? "" : "usb" }, clicks: [60],
      sends: { mic, t in mic == "usb" && t < 200 ? .zeros : .sound })
    XCTAssertEqual(r.changes.map(\.mic), [desk, usb], "it is used all the same")
    XCTAssertLessThan(r.changes[1].at, 62)
    XCTAssertNil(r.opened[mac])
    XCTAssertEqual(r.restarts, 0)
  }
  /// macOS says so itself, so there is no doubt. Not even when the MacBook is closed, or when it was never heard.
  func testMutedInMacOS() {
    func closing(muted: @escaping (String, Double) -> Bool) -> Result {
      evening(
        300, fits: { _ in [mac, usb] }, muted: muted, covered: { $0 == "mac" && $1 >= 60 },
        sends: { mic, t in mic == "mac" && t >= 60 ? .zeros : .sound })
    }
    XCTAssertEqual(
      closing { _, _ in false }.changes.map(\.mic), [mac, usb], "closing the MacBook is no wish for silence")
    XCTAssertEqual(closing { $0 == "mac" && $1 >= 60 }.changes.map(\.mic), [mac])
    let over = closing { $0 == "mac" && $1 >= 60 && $1 < 100 }
    XCTAssertEqual(over.changes.map(\.mic), [mac, usb], "they want to be heard again")
    XCTAssertEqual(over.changes.last!.at, 101.5, accuracy: 0.5)

    func plugIn(isMuted: Bool) -> [String] {
      evening(
        300, fits: { $0 < 60 ? [desk, mac] : [usb, desk, mac] }, muted: { mic, _ in isMuted && mic == "usb" },
        sends: { mic, _ in mic == "usb" ? .zeros : .sound }
      ).changes.map(\.mic)
    }
    XCTAssertEqual(plugIn(isMuted: false), [desk], "it doesn't work")
    XCTAssertEqual(plugIn(isMuted: true), [desk, usb], "it does")
    let second = evening(
      300, fits: { _ in [usb, desk, mac] }, muted: { mic, _ in mic == "desk" },
      sends: { mic, _ in mic == "mac" ? .sound : .zeros })
    XCTAssertEqual(second.mic(at: 299), mac, "nobody wants the second one in particular")
  }
  /// Nobody has muted this one while they talked. It has always been that way, and was never meant to be heard.
  func testAMutedOneStepsInForAMoment() {
    let r = evening(
      300, fits: { $0 >= 60 && $0 < 62 ? [mac] : [usb, mac] }, muted: { mic, _ in mic == "mac" },
      sends: { mic, t in mic == "mac" ? .zeros : t >= 60 && t < 62 ? .nothing : .sound })
    XCTAssertEqual(r.mic(at: 63), usb, "then the first one is back")
    XCTAssertLessThan(r.deaf, 4)
  }
  /// They have picked the iPhone's microphone in macOS, and hold the iPhone in their hand. Then Claude follows them into
  /// the other room.
  func testAniPhoneInTheHandIsNotMuted() {
    let r = evening(
      300, fits: { $0 < 120 ? [continuity, desk, mac] : [desk, continuity, mac] },
      chosen: { $0 >= 20 && $0 < 120 ? "continuity" : "" }, clicks: [20],
      sends: { $0 == "continuity" && $1 >= 100 ? .zeros : .sound })
    XCTAssertEqual(r.mic(at: 119), continuity, "they wanted that one and no other")
    XCTAssertEqual(r.mic(at: 122), desk, "now they no longer do")
  }
}
