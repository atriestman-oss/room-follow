import AppKit

/// The buttons from start to finish, on two stand-ins for Claude: real windows nobody sees, real sound nobody hears,
/// and a log like Claude's. Tests/buttons/run.sh starts it, and says in RF_ONLY which part to run.
@MainActor final class ButtonTest {
  private let folder = Hooks.logFolder ?? "", began = uptime()
  private var failed = 0

  func run() {
    guard Hooks.program != nil, Hooks.port != nil else {
      print("Run Tests/buttons/run.sh")
      exit(2)
    }
    guard !Screen.isLocked else {
      print("Unlock this Mac first. While it is locked, macOS hides every window from other apps.")
      exit(2)
    }
    LogFile.isOn = true
    _ = NSApplication.shared
    let m = Model()
    m.target = Tile.elsewhere  // this is about the buttons, so all sound stays where it is
    m.on = true
    m.oneCall = true
    print("may press buttons: \(m.canPress)")
    expect("both stand-ins found", m, within: 10) { m.claudes.count == 2 }
    guard m.claudes.count == 2 else { exit(1) }
    switch Hooks.part {
    case "chat": chat(m, m.claudes[0], m.claudes[1])
    case "send": send(m, m.claudes[0], m.claudes[1])
    case "microphone": microphone(m, m.claudes[0], m.claudes[1])
    default: calls(m, m.claudes[0], m.claudes[1])
    }
    print("\(failed == 0 ? "ALL PASSED" : "\(failed) FAILED") in \(Int(uptime() - began)) s")
    exit(failed == 0 ? 0 : 1)
  }

  // MARK: Helpers

  @discardableResult private func wait(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
    let end = uptime() + seconds
    while uptime() < end {
      RunLoop.main.run(until: Date() + 0.05)
      if done() { return true }
    }
    return false
  }
  private func result(_ ok: Bool, _ what: String, _ m: Model) {
    print(ok ? "PASS  \(what)" : "FAIL  \(what); on a call: \(m.onCall), note: \(m.callNote)")
    fflush(stdout)
    if !ok { failed += 1 }
  }
  private func expect(_ what: String, _ m: Model, within seconds: Double, _ done: () -> Bool) {
    let t = uptime()
    let ok = wait(seconds, until: done)
    result(ok, "\(what) (\(Model.short(uptime() - t)) s)", m)
  }
  /// Nothing of the kind may happen for this long.
  private func never(_ what: String, _ m: Model, for seconds: Double, _ happened: () -> Bool) {
    result(!wait(seconds, until: happened), what, m)
  }
  /// Tells a stand-in what to show or say. It deletes the file once it has done so.
  private func tell(_ name: String, _ orders: String) {
    let file = "\(folder)/\(name).do"
    try? orders.write(toFile: file, atomically: true, encoding: .utf8)
    wait(12) { !FileManager.default.fileExists(atPath: file) }
  }
  /// Every button that was pressed in a stand-in.
  private func did(_ name: String) -> [String] {
    ((try? String(contentsOfFile: "\(folder)/\(name).did", encoding: .utf8)) ?? "").split(separator: "\n")
      .map(String.init)
  }
  private func nothingElse(_ m: Model, _ a: String, _ b: String, count: Int) {
    let all = did(a) + did(b)
    result(
      did(b).count == count && !all.contains { $0.hasPrefix("WRONG") },
      "every message went in exactly once, and no other button was touched: \(did(b))", m)
  }

  // MARK: Choosing Room Follow as Claude's microphone

  private func microphone(_ m: Model, _ a: String, _ b: String) {
    let done = ["chose \(OwnMicrophone.name) (Aggregate)", "menu closed"]
    result(m.strangers == [a, b], "nobody uses it yet: \(m.strangers)", m)
    m.press(.start, b)
    expect("on a call", m, within: 45) { m.onCall == [b] }
    m.act(on: "setup")
    expect("chosen in \(a) with one click", m, within: 40) { m.strangers == [b] }
    expect("and its menu is closed again", m, within: 10) { m.settingUp.isEmpty && did(a) == done }
    result(did(b).isEmpty && m.setUpProblem.isEmpty, "a call is left alone: \(did(b))", m)
    m.press(.end, b)
    expect("the call is over", m, within: 40) { m.onCall == [] }
    m.act(on: "setup")
    expect("now \(b), too", m, within: 40) { m.strangers.isEmpty && m.settingUp.isEmpty }
    result(did(b) == done, "and nothing else was touched: \(did(b))", m)
    m.regulars = Regulars([b])
    tell(a, "forget")
    m.act(on: "setup")
    expect("if it isn't in the menu, it says so", m, within: 40) { m.settingUp.isEmpty && !m.setUpProblem.isEmpty }
    expect("and closes the menu. Shown: \(m.setUpProblem)", m, within: 5) { did(a) == done + ["menu closed"] }
  }

  // MARK: Starting and ending calls

  private func calls(_ m: Model, _ a: String, _ b: String) {
    m.press(.start, a)
    expect("a call starts in \(a) from here", m, within: 45) { m.onCall == [a] }
    m.press(.start, b)
    expect("a call starts in \(b)", m, within: 45) { m.onCall.contains(b) }
    expect("\(a) is hung up by itself", m, within: 45) { m.onCall == [b] }
    never("\(b) stays on. Shown: \(m.callNote)", m, for: 6) { m.onCall != [b] }
    m.press(.start, a)
    expect("back to \(a): \(b) is hung up", m, within: 50) { m.onCall == [a] }
    m.press(.end, a)
    expect("hang up from here", m, within: 40) { m.onCall == [] }
    m.oneCall = false
    m.press(.start, a)
    wait(40) { m.onCall == [a] }
    m.press(.start, b)
    expect("switched off: both can be on", m, within: 40) { m.onCall.count == 2 }
    never("and both stay on", m, for: 5) { m.onCall.count != 2 }
    result(m.callNote.contains("hear each other"), "with a warning: \(m.callNote)", m)
    m.oneCall = true
    expect("switched back on: the older one hangs up", m, within: 45) { m.onCall == [b] }
    m.press(.end, b)
    expect("all calls over", m, within: 40) { m.onCall == [] }
  }

  // MARK: "Send now" in the chat, one button for all that waits

  private func chat(_ m: Model, _ a: String, _ b: String) {
    m.sendNow = true
    tell(b, "show own")
    m.press(.start, b)
    expect("on a call", m, within: 45) { m.onCall == [b] }
    // The first is read just before the look, and the next one comes in the middle of it.
    tell(b, "join steps zero")
    wait(4)
    tell(b, "seen")
    wait(2)
    tell(b, "join steps one")
    never("one that went in by itself is left alone at first, even one that comes during a look", m, for: 4.5) {
      !did(b).isEmpty
    }
    expect("and is sent on when Claude still hasn't read it", m, within: 30) { did(b) == ["sent steps one"] }
    tell(b, "wait steps two")
    expect("one that waits is sent on", m, within: 30) { did(b).last == "sent steps two" }
    expect("and is known to have gone in", m, within: 3) { m.heldBack == 0 }
    tell(b, "typed steps three\nwait steps four\nwait steps five")
    expect("several go in with one press, in order", m, within: 30) { did(b).last == "sent steps three+four+five" }
    tell(b, "ask\nwait steps six")
    var before = did(b).count
    never("nothing is pressed while Claude waits for an answer", m, for: 8) { did(b).count > before }
    result(m.callNote.contains("asked you something"), "and it says so: \(m.callNote)", m)
    tell(b, "answer")
    expect("after the answer it goes in", m, within: 30) { did(b).last == "sent steps six" }
    tell(b, "wait ends seven")
    before = did(b).count
    never("one that would end Claude's answer is never pressed", m, for: 12) { did(b).count > before }
    result(m.callNote.contains("done with this"), "and it says so: \(m.callNote)", m)
    tell(b, "cancel")
    tell(b, "join steps eight")
    wait(1.5)
    tell(b, "seen")
    expect("one that Claude has read is known to be read", m, within: 45) { m.heldBack == 0 }
    tell(b, "wait steps nine")
    m.press(.end, b)
    expect("the call is over", m, within: 40) { m.onCall == [] }
    expect("what you say right before hanging up still goes in", m, within: 30) { did(b).last == "sent steps nine" }
    nothingElse(m, a, b, count: 5)
  }

  // MARK: "Send now" above the message box, one button for each message

  private func send(_ m: Model, _ a: String, _ b: String) {
    Model.grace = 3
    m.sendNow = true
    tell(b, "show own")
    m.press(.start, b)
    expect("on a call", m, within: 45) { m.onCall == [b] }
    tell(b, "hold joins one")
    expect("a spoken message that waits is sent on", m, within: 40) { did(b) == ["sent joins one"] }
    expect("and is known to have gone in", m, within: 3) { m.heldBack == 0 }
    tell(b, "old joins five\nhold joins six")
    expect("one you had queued yourself before the call stays where it is", m, within: 40) {
      did(b).last == "sent joins six"
    }
    tell(b, "empty")
    tell(b, "hold joins three\nhold joins four")
    expect("two folded together both go in, in order", m, within: 50) {
      did(b).suffix(2) == ["sent joins three", "sent joins four"]
    }
    tell(b, "hold stops two")
    var before = did(b).count
    never("one that would stop Claude is never pressed", m, for: 12) { did(b).count > before }
    tell(b, "cancel")
    tell(b, "show local_333333333333333333333333333333333333\nhold joins seven")
    before = did(b).count
    never("nothing is pressed while another chat is showing", m, for: 5) { did(b).count > before }
    expect("it says which window to open", m, within: 15) { m.callNote.contains("another chat") }
    tell(b, "show own")
    expect("it goes in once its chat is opened", m, within: 35) { did(b).last == "sent joins seven" }
    m.sendNow = false
    tell(b, "hold joins eight")
    before = did(b).count
    never("switched off: nothing is pressed", m, for: 5) { did(b).count > before }
    tell(b, "cancel")
    m.sendNow = true
    tell(b, "hold joins nine")
    expect("switched on again: the next one goes in", m, within: 35) { did(b).last == "sent joins nine" }
    m.press(.end, b)
    expect("the call is over", m, within: 40) { m.onCall == [] }
    wait(4)
    tell(b, "hold joins ten")
    before = did(b).count
    never("without a call nothing is pressed", m, for: 5) { did(b).count > before }
    tell(a, "off")
    m.press(.start, a)
    expect("a call button that is switched off says so", m, within: 35) { m.callNote.contains("can\u{2019}t start") }
    nothingElse(m, a, b, count: 6)
  }
}
