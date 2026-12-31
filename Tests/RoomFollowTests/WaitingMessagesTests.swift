import XCTest

@testable import RoomFollow

/// What is said on a call while Claude is busy: when is "Send now" pressed, and when not?
final class WaitingMessagesTests: XCTestCase {
  private static func chat(_ letter: String) -> String { "local_" + String(repeating: letter, count: 36) }
  private let a = chat("a"), b = chat("b"), c = chat("c")

  // Lines like the ones in Claude's log.
  private func said(_ chat: String, _ priority: String = "later") -> String {
    "LocalSessions.sendMessage: sessionId=\(chat), messageLength=9, priority=\(priority)"
  }
  private func opened(_ chat: String) -> String { "x [CCD] LocalSessions.setFocusedSession: sessionId=\(chat)" }
  private func id(_ n: Int) -> String { "0000000\(n)-0000-0000-0000-000000000000" }
  private var wentIn: String { "LocalSessions.promoteQueuedMessageUnpressed: sessionId=\(a), uuid=\(id(1)), turnOf=y" }
  private var sent: String { "LocalSessions.promoteQueuedMessage: sessionId=\(a), uuid=\(id(1))" }
  private var stopped: String { "LocalSessions.sendSteeredNow: sessionId=\(a), uuid=\(id(1))" }
  private var takenBack: String { "LocalSessions.cancelQueuedMessage: sessionId=\(a), uuid=\(id(1))" }
  private var asks: String { "Emitted tool permission request \(id(7)) for AskUserQuestion in session \(a)" }
  private func done(_ chat: String) -> String {
    "[CCD CycleHealth] healthy cycle for \(chat) (21s, hadFirstResponse=true)"
  }
  private func drained(_ chat: String) -> String {
    "[LocalSessionManager] drained 1 deferred send(s) as 1 message(s) for \(chat)"
  }

  /// At each press: how many waited, and how many had gone in by themselves.
  private var held: [[Int]] = []

  /// Reads these lines at these times and returns when it presses, one press at a time like the app.
  private func presses(_ lines: [(Double, String)], calls: [String] = ["Claude 1"], until end: Double = 10) -> [Double]
  {
    let owners = [a: "Claude 1", c: "Claude 1", b: "Claude 2"]
    var waiting = WaitingMessages { owners[$0] }, times: [Double] = [], due: WaitingMessages.Due?
    held = []
    waiting.read(opened(a), calls: calls, at: 0)
    for i in 0...Int(end * 10) {
      let t = Double(i) / 10
      for (at, line) in lines where abs(at - t) < 0.01 { waiting.read(line, calls: calls, at: t) }
      if due == nil { due = waiting.due(calls: calls, at: t) }
      guard let d = due, t >= d.after - 0.01 else { continue }
      due = nil
      let now = waiting.now(d.chat, at: t + 0.01)
      if now == (0, 0) {
        waiting.hurry(at: t)
      } else {
        times.append((t * 10).rounded() / 10)
        held.append([now.waiting, now.went])
      }
    }
    return times
  }

  func testOneThatWaitsIsSentOnOnce() {
    XCTAssertEqual(presses([(1, said(a)), (3.5, sent)]), [3], "after 2 s")
    XCTAssertEqual(presses([(1, said(a))], until: 20), [3, 9, 19], "and again only while it still waits")
  }
  func testNothingIsPressedWhenThereIsNothingToSend() {
    let ends = [
      "Mapping internal session \(a) to CLI session x": "Claude was free", takenBack: "you took it back",
      drained(a): "the work ended", opened(c): "you went to another chat",
    ]
    for (line, why) in ends { XCTAssertEqual(presses([(1, said(a)), (2, line)]), [], why) }
  }
  func testOneThatWentInByItselfGetsTimeToBeRead() {
    XCTAssertEqual(presses([(1, said(a)), (2, wentIn)]), [7], "5 s")
    XCTAssertEqual(held, [[0, 1]])
    XCTAssertEqual(presses([(1, said(a)), (2, wentIn), (4, done(a))]), [])
    XCTAssertEqual(presses([(1, said(a)), (2, wentIn), (4, takenBack)]), [])
  }
  func testClaudeIsLeftInPeaceAfterAPress() {
    XCTAssertEqual(presses([(1, said(a)), (3.1, stopped), (10, said(a)), (11, wentIn)], until: 36), [3, 33.1])
    XCTAssertEqual(
      presses([(1, said(a)), (3.1, stopped), (10, said(a))], until: 12), [3, 12],
      "unless something would wait until all the work is done")
  }
  func testNeverWhileClaudeWaitsForAnAnswer() {
    let answered = "Received permission response for \(id(7)): once (tool: AskUserQuestion)"
    let withdrawn = "Permission request \(id(7)) for AskUserQuestion aborted"
    for end in [answered, withdrawn] { XCTAssertEqual(presses([(1, said(a)), (1.5, asks), (8, end)]), [8]) }
  }
  func testNeverForAnythingElse() {
    XCTAssertEqual(presses([(1, said(a, "next"))]), [], "typed")
    XCTAssertEqual(presses([(1, said(a))], calls: []), [], "not on a call")
    XCTAssertEqual(presses([(1, said(b))]), [], "another app")
    XCTAssertEqual(presses([(1, said(c))]), [], "a chat that isn't showing")
    XCTAssertEqual(presses([(1, said(c)), (6, opened(c))], until: 9), [6], "until you open it")
  }
  func testTheOlderOfTwoGoesFirst() {
    XCTAssertEqual(presses([(1, said(a)), (1.2, said(a)), (3.1, sent), (4.2, sent)]), [3, 3.7])
    XCTAssertEqual(held, [[2, 0], [1, 0]])
  }
  func testWhatWaitedAtTheStartGetsOneLook() {
    var waiting = WaitingMessages { _ in "Claude 1" }
    for line in [opened(a), said(a), said(a), said(b), done(b), drained(b)] { waiting.read(line, calls: nil, at: 0) }
    waiting.settle()
    XCTAssertTrue(waiting.now(a, at: 900) == (0, 2))
    XCTAssertEqual(waiting.total, 2)
    XCTAssertNil(waiting.hint(calls: ["Claude 1"], at: 900))
    XCTAssertNil(waiting.due(calls: [], at: 900), "but only during a call")
    XCTAssertEqual(waiting.due(calls: ["Claude 1"], at: 900)?.chat, a)
    waiting.wereRead(a)
    XCTAssertNil(waiting.due(calls: ["Claude 1"], at: 2000))
    XCTAssertEqual(waiting.total, 0)
  }
  func testSaysWhatOnlyYouCanDo() {
    var waiting = WaitingMessages { _ in "Claude 1" }
    for line in [opened(a), said(a), asks] { waiting.read(line, calls: ["Claude 1"], at: 0) }
    XCTAssertTrue(waiting.hint(calls: ["Claude 1"], at: 5)!.text.contains("asked you something"))
    waiting = WaitingMessages { _ in "Claude 1" }
    for line in [opened(a), said(a)] { waiting.read(line, calls: ["Claude 1"], at: 0) }
    XCTAssertNil(waiting.hint(calls: ["Claude 1"], at: 5))
    XCTAssertTrue(waiting.hint(calls: ["Claude 1"], isLocked: true, at: 5)!.text.contains("locked"))
    waiting = WaitingMessages { _ in "Claude 1" }
    for line in [opened(c), said(a)] { waiting.read(line, calls: ["Claude 1"], at: 0) }
    XCTAssertNil(waiting.hint(calls: ["Claude 1"], at: 5))
    XCTAssertTrue(waiting.hint(calls: ["Claude 1"], at: 11)!.text.contains("another chat"))
  }

  func testFollowsTheLog() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("main.log")
    func add(_ text: String) throws {
      let f = try FileHandle(forWritingTo: file)
      try f.seekToEnd()
      f.write(Data(text.utf8))
      try f.close()
    }
    try Data("old local_1\n".utf8).write(to: file)
    let log = ClaudeLog(folder.path)
    XCTAssertEqual(log.start(), ["old local_1"])
    try add("one local_2\nhalf loc")
    XCTAssertEqual(log.news(), ["one local_2"])
    try add("al_3\nother\n")
    XCTAssertEqual(log.news(), ["half local_3"], "a line that was only half written, and only lines that matter")
    XCTAssertEqual(log.news(), [])
    try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("main1.log"))
    try Data("new local_4\n".utf8).write(to: file)
    XCTAssertEqual(log.news(), ["new local_4"], "a fresh file")
    XCTAssertEqual(log.start(), ["old local_1", "one local_2", "half local_3", "new local_4"], "from the start again")
  }
}
