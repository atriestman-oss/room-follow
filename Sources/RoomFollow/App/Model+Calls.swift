import AppKit

extension Model {
  // MARK: One call at a time

  /// Once a second, also while this app is switched off.
  func watchCalls(at t: Double) {
    apps.refresh()
    let calls = apps.onCall()
    transcript.follow(calls)
    if calls.count > 1, onCall.count < 2 { callNote = "" }
    if onCall != calls { onCall = calls }
    for name in calls { lately[name] = t }

    let open = apps.open()
    if claudes != open.keys.sorted() { claudes = open.keys.sorted() }
    if !names.seen.isSuperset(of: open.keys) { names.saw(open.keys) }
    let allowed = ClaudeButton.allowed
    if allowed != canPress {
      canPress = allowed
      if allowed, on { look() }
    }
    if isLocked != Screen.isLocked {
      isLocked.toggle()
      LogFile.add(isLocked ? "the Mac is locked" : "the Mac is unlocked")
      if !isLocked { waiting.hurry(at: t) }
    }
    if !callNote.isEmpty, t > noteUntil { callNote = "" }
  }

  /// What this app does by itself, right after that.
  func actOnCalls(at t: Double) {
    let calls = onCall, allowed = canPress, open = apps.open()
    Screen.stayOn(staysUnlocked && !calls.isEmpty)
    let awake = allowed && (sendNow || oneCall) ? calls.compactMap { open[$0] } : []
    if awake != keptAwake {
      keptAwake = awake
      ClaudeButton.keepAwake(awake)
    }

    let older = rule.hangUp(calls, at: t)
    if oneCall && allowed { for name in older { press(.end, name, for: calls.last) } }
    if calls.count > 1, !(oneCall && allowed) || rule.stuck(at: t) {
      callNote = "Two calls are on and hear each other. Hang up \(names.title(calls[0]))."
      noteUntil = t + 2
    }
    if callNote.isEmpty, sendNow, allowed, let hint = waiting.hint(calls: calls, isLocked: isLocked, at: t) {
      callNote = "\(names.title(hint.app)) \(hint.text)"
      noteUntil = t + 2
    }
  }

  /// Switched off.
  func leaveCallsAlone() {
    Screen.stayOn(false)
    keptAwake = []
    ClaudeButton.keepAwake([])
    rule = OneCall()
    callNote = ""
    readFromStart()
  }

  func note(_ text: String) {
    callNote = text
    noteUntil = uptime() + 8
  }

  // MARK: The buttons

  /// Presses Claude's own button to start or end a call. `new` is the call that takes over, if any.
  func press(_ button: ClaudeButton, _ name: String, for new: String? = nil) {
    let title = names.title(name)
    guard let pid = apps.open()[name] else { return note("\(title) isn\u{2019}t open") }
    guard ClaudeButton.allowed else {
      return note("First allow Room Follow to press Claude\u{2019}s call button, on your Mac")
    }
    if button == .start, onCall.contains(name) { return }
    pressing += 1  // a waiting message steps aside for it
    ClaudeButton.queue.async {
      let outcome = button.press(in: pid)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self.pressing -= 1
          LogFile.add("\(button.rawValue) \(name): \(outcome.rawValue)\(new.map { " for \($0)" } ?? "")")
          self.explain(outcome, of: button, name, for: new)
        }
      }
    }
  }
  private func explain(_ outcome: ClaudeButton.Outcome, of button: ClaudeButton, _ name: String, for new: String?) {
    let title = names.title(name)
    switch outcome {
    case .pressed:
      if let new { note("Hung up \(title), so it can\u{2019}t hear \(names.title(new))") }
    case .notFound:
      if button == .start {
        note("Open a chat in \(title) first, then try again")
      } else if onCall.contains(name) {
        note("Couldn\u{2019}t reach \(title)\u{2019}s End call button. Hang up there.")
      }
    case .off: note("\(title) can\u{2019}t start a call right now")
    case .locked:
      note(
        "Your Mac is locked, so this app can\u{2019}t \(button == .start ? "start a call" : "hang up"). Unlock it first,"
          + " or switch on \u{201C}Stay unlocked during calls\u{201D} for next time.")
    default: note("\(title) didn\u{2019}t answer. Try again.")
    }
  }
  /// The moment macOS allows it: are Claude's buttons where this expects them? Only looks, leaves a call that is on
  /// alone, and notes the answer in the log.
  private func look() {
    for (name, pid) in apps.open() where !onCall.contains(name) {
      ClaudeButton.queue.async {
        let began = uptime()
        let outcome = ClaudeButton.start.press(in: pid, justLook: true)
        LogFile.add("look \(name): \(outcome.rawValue) in \(Model.short(uptime() - began)) s")
      }
    }
  }

  // MARK: Sending on what waits

  /// What you say right before hanging up goes in too.
  static var grace = 60.0
  /// On a call now, or a moment ago.
  private func talking(at t: Double) -> [String] { lately.filter { t - $0.value < Self.grace }.map(\.key) }
  /// How many things said on a call Claude hasn't read yet.
  var heldBack: Int { waiting.total }

  /// Claude's log is only read while this is switched on.
  func readFromStart() {
    waiting = WaitingMessages(app: ClaudeLog.owner)
    guard live, on, sendNow else { return }
    for line in claudeLog.start() { waiting.read(line, calls: nil, at: 0) }
    waiting.settle()
  }
  private func readNews() {
    let t = uptime()
    for line in claudeLog.news() { waiting.read(line, calls: talking(at: t), at: t) }
  }

  /// A spoken message that waits: press "Send now" on it, once. Claude's log says when it went in. Twice a second.
  func sendWaiting(at t: Double) {
    guard sendNow else { return }
    readNews()
    guard canPress, !isLocked, !sending, pressing == 0, let due = waiting.due(calls: talking(at: t), at: t),
      let pid = apps.open()[due.app]
    else { return }
    sending = true
    let mine = {
      DispatchQueue.main.sync {
        MainActor.assumeIsolated { () -> (waiting: Int, went: Int) in
          self.readNews()
          let t = uptime()
          let wanted = self.on && self.sendNow && self.pressing == 0 && self.talking(at: t).contains(due.app)
          return wanted ? self.waiting.now(due.chat, at: t) : (0, 0)
        }
      }
    }
    ClaudeButton.queue.async {
      let outcome = ClaudeButton.send.press(in: pid, after: due.after, mine: mine)
      let note = ClaudeButton.note, took = uptime() - t
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.sent(due, outcome, note, took) }
      }
    }
  }
  private func sent(_ due: WaitingMessages.Due, _ outcome: ClaudeButton.Outcome, _ note: String, _ took: Double) {
    sending = false
    // It went in by itself, or a call button goes first.
    if outcome == .notWanted || outcome == .locked { return waiting.hurry(at: uptime()) }
    let wentIn = waiting.count(due.chat) == 0
    LogFile.add(
      "send \(due.app): \(outcome.rawValue) in \(Self.short(took)) s, try \(due.tries)"
        + (wentIn ? ", went in by itself" : "") + (outcome == .wouldStop ? ", note: \(note.prefix(90))" : ""))
    if wentIn, outcome != .pressed { waiting.wereRead(due.chat) }  // no button: Claude has it
    guard outcome != .pressed, due.tries > 1, waiting.count(due.chat) > 0 else { return }
    // No button at all: the window isn't in view, or Claude had just started on something by itself. Then it offers none.
    self.note(
      "Claude reads the last thing you said when it\u{2019}s done with this"
        + (outcome == .wouldStop
          ? "" : ". If \(names.title(due.app))\u{2019}s window is hidden, open it and it goes in now."))
  }
}
