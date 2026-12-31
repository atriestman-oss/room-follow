import XCTest

@testable import RoomFollow

/// The microphone is only open while somebody listens.
final class ListeningTests: XCTestCase {
  /// A pretend day: who uses BlackHole when, and when the microphone is open.
  private struct Day {
    typealias Times = [ClosedRange<Double>]
    /// Claude on a call, another app that listens, one that only plays into BlackHole, and this app's window in view.
    var claude: Times = [], others: Times = [], player: Times = [], window: Times = []
    /// How long macOS takes to say who listens.
    var answersAfter = 0.05

    /// When the microphone opened and closed.
    func open(until end: Double) -> Times {
      var demand = Demand(), open: Times = [], since: Double?, closedAt = -10.0, asked: Double?
      var claudeListens = false
      func now(_ t: Double, _ times: Times) -> Bool { times.contains { $0.contains(t) } }
      for tick in 0..<Int(end * 20) {
        let t = Double(tick) / 20
        // The app sees at once when Claude starts to listen, and within a second when it stops.
        if tick % 3 == 0 && now(t, claude) || tick % 20 == 7 { claudeListens = now(t, claude) }
        let isOurs = since != nil || t < closedAt + 1
        let steps = [
          demand.look(
            .init(
              isNeeded: claudeListens, isRunning: isOurs || now(t, claude + others + player), isOurs: isOurs,
              isWatched: now(t, window)), at: t),
          asked.map { t >= $0 + answersAfter } == true ? demand.answer(now(t, claude + others), at: t) : .same,
        ]
        if asked.map({ t >= $0 + answersAfter }) == true { asked = nil }
        if steps.contains(.ask) { asked = t }
        let isOpen = demand.isHeard || demand.isWatched
        XCTAssertEqual(steps.contains(.changed) || isOpen == (since != nil), true, "it says so when it changes")
        if isOpen, since == nil { since = t }
        if !isOpen, let began = since {
          open.append(began...t)
          since = nil
          closedAt = t
        }
      }
      if let since { open.append(since...end) }
      return open
    }
  }
  private func expect(
    _ day: Day, until end: Double = 300, _ open: [ClosedRange<Double>], within: Double = 0.2, late: Double = 7,
    line: UInt = #line
  ) {
    let found = day.open(until: end)
    XCTAssertEqual(found.count, open.count, "\(found)", line: line)
    for (found, open) in zip(found, open) {
      XCTAssertEqual(found.lowerBound, open.lowerBound, accuracy: within, "opens at once", line: line)
      XCTAssertGreaterThanOrEqual(found.upperBound, open.upperBound, "stays open until the end", line: line)
      XCTAssertLessThanOrEqual(found.upperBound, open.upperBound + late, "and not much longer", line: line)
    }
  }

  func testNobodyListens() { expect(Day(), []) }
  func testACall() {
    expect(Day(claude: [20...200]), [20...200])
    expect(Day(claude: [20...60, 62...100]), [20...100], late: 7)  // Claude opens it again in the middle of a call
    expect(Day(claude: [20...60, 90...120]), [20...60, 90...120])
  }
  func testAnyOtherApp() { expect(Day(others: [10...100]), [10...100], late: 11) }
  func testACallRightAfterACall() {
    let day = Day(claude: [20...60, 66.6...100]).open(until: 200)
    XCTAssertEqual(day.last!.upperBound, 100, accuracy: 7)
    XCTAssertLessThan(day.last!.lowerBound, 66.6 + 0.2, "at once, even at the worst moment")
  }
  func testTheWindowShowsTheMeters() {
    expect(Day(window: [5...30]), [5...30], late: 5.2)
    expect(Day(claude: [20...100], window: [5...30]), [5...100])
    expect(Day(others: [20...100], window: [5...30]), [5...100], late: 11)
  }
  /// Somebody plays something into BlackHole, and nobody listens to it. That must never open the microphone.
  func testAnAppThatOnlyPlays() {
    expect(Day(player: [0...300]), [])
    expect(Day(player: [0...20, 30...40, 50...51]), [])
    expect(Day(claude: [100...150], player: [0...300]), [100...150])
    expect(Day(others: [100...150], player: [0...300]), [100...150], within: 10.1, late: 11)
    expect(Day(claude: [100...150], player: [0...50]), [100...150])
    expect(Day(others: [100...150], player: [99.9...120]), [100...150], within: 0.7, late: 11)
  }
  func testAMacThatIsSlowToAnswer() {
    expect(Day(claude: [20...60], answersAfter: 3), [20...60], late: 10)
    let day = Day(claude: [20...60, 67...100], answersAfter: 3).open(until: 200)
    XCTAssertEqual(day.count, 1, "an answer from before the second call doesn't count")
  }

  // MARK: Which Claude has been told to use this app

  func testClaudeIsToldOnce() {
    var who = Regulars()
    let us = 7 as UInt32, mac = 3 as UInt32
    func look(
      _ microphones: [String: Set<UInt32>], calls: [String] = [], added: Double = 0, _ seconds: ClosedRange<Double>
    ) {
      for t in stride(from: seconds.lowerBound, through: seconds.upperBound, by: 1) {
        who.look(microphones, calls: calls, us: us, added: added, at: t)
      }
    }
    look(["Claude 1": [us]], 10...11)
    XCTAssertEqual(who.names, ["Claude 1"], "it has listened to this one, and once is enough")
    look([:], 12...20)
    look(["Claude 1": [mac]], calls: ["Claude 1"], added: 99, 100...200)
    XCTAssertEqual(who.names, ["Claude 1"], "this call began before the microphone was there")
    look(["Claude 1": [mac]], calls: ["Claude 2"], 210...220)
    XCTAssertEqual(who.names, ["Claude 1"], "only calls count")
    look([:], 221...230)
    look(["Claude 1": [mac]], calls: ["Claude 1"], 231...232)
    XCTAssertEqual(who.names, ["Claude 1"], "it may start with another one for a moment")
    look(["Claude 1": [mac]], calls: ["Claude 1"], 233...240)
    XCTAssertEqual(who.names, [], "somebody has chosen another one in Claude")
    who.choose("Claude 1")
    look(["Claude 1": [mac]], calls: ["Claude 1"], added: .infinity, 241...245)
    XCTAssertEqual(who.names, ["Claude 1"], "this app is off, so Claude has to take another one")
    look([:], 246...250)
    look(["Claude 1": [us]], calls: ["Claude 1"], added: 250, 251...260)
    look(["Claude 1": [mac]], calls: ["Claude 1"], added: 280, 281...400)
    XCTAssertEqual(who.names, ["Claude 1"], "it was switched off and on again in the middle of this call")
  }
  /// An audio interface is a speaker and a microphone in one, so macOS names it for everybody who plays into it.
  func testWhichMicrophoneClaudeUses() {
    let desk = 5 as UInt32, mac = 3 as UInt32, us = 7 as UInt32
    func used(_ named: Set<UInt32>, speaker: UInt32?) -> Set<UInt32> {
      ClaudeApps.microphones(among: named, speaker: speaker)
    }
    XCTAssertEqual(used([desk, mac], speaker: desk), [mac])
    XCTAssertEqual(used([desk, us], speaker: desk), [us])
    XCTAssertEqual(used([desk], speaker: desk), [desk], "it listens to what is plugged into the interface")
    XCTAssertEqual(used([mac], speaker: desk), [mac])
    XCTAssertEqual(used([us, mac], speaker: us), [mac], "the Mac plays into BlackHole, and nobody listens to that")
    XCTAssertEqual(used([us], speaker: us), [us])
    XCTAssertEqual(used([mac], speaker: nil), [mac])
    XCTAssertEqual(used([], speaker: desk), [])
  }
}
