import XCTest

@testable import RoomFollow

final class RoomsTests: XCTestCase {
  private let desk = Speakers.Speaker(uid: "desk", name: "Desk Speakers")
  private let mac = Speakers.Speaker(uid: "mac", name: "MacBook Pro Speakers", kind: .builtIn)
  private let ceiling = Speakers.Speaker(uid: "12-34-56-78-9A-BC:output", name: "Ceiling", kind: .bluetooth)
  private let screen = Speakers.Speaker(uid: "screen", name: "A Screen", kind: .screen)
  private var bedroom: Room { Room(name: "Bedroom", speaker: Choice(uid: "desk", name: "Desk Speakers")) }
  private var living: Room { Room(name: "Living room", speaker: Choice(uid: ceiling.uid, name: "Ceiling")) }

  private func tiles(_ all: [Speakers.Speaker], normal: String = "mac", main: Room, other: Room) -> [Tile] {
    Speakers(all: all, normal: normal).tiles(main: main, other: other, phone: false)
  }

  func testTwoRoomsAndTheRest() {
    let t = tiles([mac, screen, ceiling, desk], main: bedroom, other: living)
    XCTAssertEqual(t.map(\.name), ["Bedroom", "Living room", "MacBook"], "a screen isn't offered as a speaker")
    XCTAssertEqual(t.map(\.id), [Tile.mainRoom, ceiling.uid, "mac"])
    XCTAssertEqual(t.map(\.icon), ["bed.double", "sofa", "laptopcomputer"])
    XCTAssertFalse(t.contains(where: \.away))
  }

  func testTheMacStepsInForAMissingSpeaker() {
    let t = tiles([mac, ceiling], main: bedroom, other: living)
    XCTAssertEqual(t.map(\.name), ["MacBook", "Living room"], "the name says which speaker it really is")
    XCTAssertEqual(t[0].id, Tile.mainRoom)
  }

  func testARoomThatIsNotConnectedCanStillBeChosen() {
    let t = tiles([mac, desk], main: bedroom, other: living)
    XCTAssertEqual(t[1], Tile(id: ceiling.uid, name: "Living room", icon: "sofa", away: true))
  }

  func testWithoutAnySetup() {
    XCTAssertEqual(tiles([mac], main: Room(), other: Room()).map(\.name), ["MacBook"])
    let s = Speakers(all: [mac, desk, ceiling], normal: "desk")
    XCTAssertEqual(s.main(Room()), desk, "the speaker macOS uses, if it is always there")
    XCTAssertEqual(Speakers(all: [mac, ceiling], normal: ceiling.uid).main(Room()), mac, "never a Bluetooth one")
    XCTAssertEqual(Speakers(all: [mac, screen], normal: "screen").main(Room()), mac, "nor a screen")
    XCTAssertEqual(Speakers(all: [ceiling], normal: ceiling.uid).main(Room()), ceiling, "unless there is no other")
    XCTAssertNil(Speakers().main(Room()))
    XCTAssertEqual(tiles([], main: Room(), other: Room()), [])
  }

  func testTheOtherRoomsSpeakerDoesNotStepIn() {
    let s = Speakers(all: [desk, mac], normal: "desk")
    XCTAssertEqual(s.main(Room(), besides: Room(speaker: Choice(uid: "desk", name: ""))), mac)
  }

  func testASpeakerWithANewIDIsKnownByItsName() {
    let moved = Speakers.Speaker(uid: "desk-2", name: "Desk Speakers")
    XCTAssertEqual(Speakers(all: [mac, moved], normal: "mac").main(bedroom), moved)
  }

  func testAChosenScreenIsShown() {
    let office = Room(name: "Office", speaker: Choice(uid: "screen", name: "A Screen"))
    XCTAssertEqual(tiles([mac, screen], main: Room(), other: office).map(\.name), ["MacBook", "Office"])
  }

  /// Somebody picked it in macOS, and Claude went along.
  func testAScreenIsShownWhileClaudeIsThere() {
    let s = Speakers(all: [mac, screen, desk], normal: "screen")
    XCTAssertEqual(
      s.tiles(main: bedroom, other: Room(), phone: false, using: "screen").map(\.name),
      ["Bedroom", "MacBook", "A Screen"])
    XCTAssertEqual(s.tiles(main: bedroom, other: Room(), phone: false).map(\.name), ["Bedroom", "MacBook"])
  }

  func testTheSameSpeakerOnBothDevices() {
    let here = Choice(uid: "12-34-56-78-9A-BC:output", name: "Ceiling")
    XCTAssertEqual(Choice.bluetoothAddress(here.uid), "12-34-56-78-9A-BC")
    XCTAssertNil(Choice.bluetoothAddress("BuiltInSpeakerDevice"))
    XCTAssertNil(Choice.bluetoothAddress(""))
    XCTAssertTrue(here.isSameSpeaker(as: Choice(uid: "12:34:56:78:9a:bc-tacl", name: "Renamed")))
    XCTAssertFalse(here.isSameSpeaker(as: Choice(uid: "12:34:56:78:9A:BD-tacl", name: "Ceiling")))
    XCTAssertTrue(here.isSameSpeaker(as: Choice(uid: "", name: "Ceiling")))
    XCTAssertFalse(here.isSameSpeaker(as: Choice()))
    XCTAssertFalse(Choice().isSameSpeaker(as: Choice()))
  }

  /// The iPhone is connected to the living room's speaker, and this Mac isn't.
  func testTheiPhoneCarriesTheSound() {
    let t = Speakers(all: [mac, desk], normal: "mac").tiles(main: bedroom, other: living, phone: true, carries: true)
    XCTAssertEqual(t.map(\.name), ["Bedroom", "Living room", "MacBook"], "one place, not two")
    XCTAssertFalse(t[1].away)
  }

  /// Claude would go back to a speaker as soon as it is there again. Not if somebody has clicked in the meantime.
  @MainActor func testAClickMeansStayHere() {
    Settings.areReal = false
    defer { Settings.areReal = true }
    let m = Model(live: false)
    m.speakers = Speakers(all: [mac, desk], normal: "mac")
    m.show(main: bedroom, other: living)
    m.target = Tile.mainRoom
    m.awaited = (ceiling.uid, .infinity)
    m.problem = "Ceiling disconnected."
    m.choose(Tile.mainRoom)
    XCTAssertNil(m.awaited)
    XCTAssertEqual(m.problem, "")
    XCTAssertEqual(m.target, Tile.mainRoom)
  }

  func testReadsBluetoothSignals() {
    let report = """
      {"SPBluetoothDataType": [{"device_connected": [
        {"Ceiling": {"device_address": "12:34:56:78:9A:BC", "device_rssi": "-67"}},
        {"Someone's Apple Watch": {"device_address": "22:34:56:78:9A:BC", "device_rssi": -51}},
        {"A Keyboard": {"device_address": "32:34:56:78:9A:BC"}}]}]}
      """
    let found = Tracker.signals(in: Data(report.utf8)).sorted { $0.signal < $1.signal }
    XCTAssertEqual(found.map(\.address), ["12-34-56-78-9A-BC", "22-34-56-78-9A-BC"])
    XCTAssertEqual(found.map(\.signal), [-67, -51])
    XCTAssertEqual(found.compactMap { Tracker.device(named: $0.name) }, ["Apple Watch"])
  }

  func testRoomsAreRemembered() throws {
    let data = try JSONEncoder().encode(living)
    XCTAssertEqual(try JSONDecoder().decode(Room.self, from: data), living)
  }

  /// The same "random" numbers every time.
  private struct Dice: RandomNumberGenerator {
    var state: UInt64 = 1
    mutating func next() -> UInt64 {
      state &+= 0x9e37_79b9_7f4a_7c15
      var z = state
      z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
      z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
      return z ^ (z >> 31)
    }
  }
  /// Noisy walks: a minute in the main room, a minute in the other one, and back.
  func testDecidesWhichRoom() {
    var dice = Dice()
    func noise() -> Double { (0..<12).map { _ in Double.random(in: 0...1, using: &dice) }.reduce(-6, +) * 5 }
    for every in [0.5, 1.5, 4] {
      var wrong = 0, late = 0.0, right = 0.0
      for _ in 0..<200 {
        var decider = RoomDecider(), next = 0.0
        let spots = ["Apple Watch": Spot(main: -58, mainSpread: 5, other: -76, otherSpread: 5)]
        for t in stride(from: 10.0, to: 190, by: 0.25) {
          let there = t >= 70 && t < 130
          if t >= next {
            decider.add("Apple Watch", (there ? -76 : -58) + noise(), at: t)
            next = t + every
          }
          guard decider.update(spots, at: t, dt: 0.25) else { continue }
          let after = t - (there ? 70 : 130)
          if decider.inOther == there && after >= 0 && after <= 30 {
            late += after
            right += 1
          } else {
            wrong += 1
          }
        }
      }
      XCTAssertLessThanOrEqual(wrong, 6, "a reading every \(every) s")
      XCTAssertGreaterThanOrEqual(right, 395, "of 400 walks, with a reading every \(every) s")
      XCTAssertLessThan(late / right, 15, "a reading every \(every) s")
    }
  }
}
