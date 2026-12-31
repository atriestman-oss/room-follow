import Foundation

/// What is said on a call while Claude is busy shows twice until Claude reads it. If the call started the work, it
/// goes in by itself and is read when Claude finishes its thought. Otherwise it waits until all the work is done.
///
/// Claude's own log tells which of the two, and in which chat, never the words. This says when to press "Send now",
/// and in which app.
struct WaitingMessages {
  struct Due: Equatable { let chat: String, app: String, tries: Int, after: Double }
  private struct Chat {
    /// How many wait.
    var count = 0
    /// Which ones went in by themselves, and may not be read yet.
    var went = Set<String>()
    var tries = 0, nextTry = 0.0, after = 0.0
  }

  /// How long Claude gets to finish its thought.
  static let thought = 5.0
  /// How long it is left in peace after one was cut short, so that a lively talk can't keep it from working.
  static let rest = 30.0

  private var chats: [String: Chat] = [:]
  /// Questions and permissions Claude waits for, and their chat.
  private var questions: [String: String] = [:]
  /// Which chat each app shows.
  private(set) var showing: [String: String] = [:]
  /// When "Send now" last stopped a step in a chat.
  private var cut: [String: Double] = [:]
  private let app: (String) -> String?

  /// `app` says which Claude app a chat belongs to.
  init(app: @escaping (String) -> String?) { self.app = app }

  // MARK: Reading the log

  /// `calls`: the apps that are on a call, or were a moment ago. nil for lines from before the start, when nobody can
  /// tell.
  mutating func read(_ line: some StringProtocol, calls: [String]?, at t: Double) {
    func says(_ text: String) -> Bool { line.contains(text) }
    func id(after text: String) -> String? {
      line.range(of: text).map { String(line[$0.upperBound...].prefix(36)) }
    }
    // A question was answered, or withdrawn.
    if says("Received permission response") || says("Permission request"),
      let question = id(after: "response for ") ?? id(after: "request ")
    {
      questions[question] = nil
      return
    }
    guard let start = line.range(of: "local_") else { return }
    let chat = String(line[start.lowerBound...].prefix(42))
    let message = id(after: "uuid=") ?? ""

    if says("LocalSessions.sendMessage:") {
      // "later" is what a call sends. Typing sends "next", and never waits.
      guard says("priority=later"), let app = app(chat), calls?.contains(app) ?? true else { return }
      chats[chat, default: Chat()].count += 1
      chats[chat]!.tries = 0
      chats[chat]!.nextTry = t
      chats[chat]!.after = t + 2  // if Claude was free after all, it says so within 2 s
    } else if says("setFocusedSession:") {
      guard let app = app(chat) else { return }
      showing[app] = chat
      hurry(at: t)
    } else if says("Emitted tool permission request"), let question = id(after: "request ") {
      questions[question] = chat
    } else if says("Mapping internal session") {  // Claude was free after all, and started on it
      chats[chat] = nil
      questions = questions.filter { $0.value != chat }
    } else if says("LocalSessions.sendSteeredNow:") {  // "Send now" was pressed: all of it goes in
      chats[chat] = nil
      cut[chat] = t
    } else if says("LocalSessions.promoteQueuedMessageUnpressed:") {  // one went in by itself
      guard var c = chats[chat], c.count > 0 else { return }
      c.count -= 1
      c.went.insert(message)
      if c.count == 0 {
        c.tries = 0
        c.after = max(t + Self.thought, (cut[chat] ?? -100) + Self.rest)
        c.nextTry = c.after
      }
      chats[chat] = c
    } else if says("LocalSessions.promoteQueuedMessage:") {
      change(chat, t) { $0.count -= 1 }
    } else if says("LocalSessions.cancelQueuedMessage:") {  // taken back
      change(chat, t) { if $0.went.remove(message) == nil { $0.count -= 1 } }
    } else if says("deferred send"), let match = line.range(of: #"drained \d+"#, options: .regularExpression) {
      let count = Int(line[match].dropFirst(8)) ?? 1
      change(chat, t) {
        $0.count -= count
        $0.went = []
      }
    } else if says("CycleHealth]") {  // the work is done, so those were read
      change(chat, t) { $0.went = [] }
    }
  }
  private mutating func change(_ chat: String, _ t: Double, _ how: (inout Chat) -> Void) {
    guard var c = chats[chat] else { return }
    how(&c)
    c.count = max(0, c.count)
    c.tries = 0
    c.nextTry = t + 0.6
    c.after = t
    chats[chat] = c.count + c.went.count > 0 ? c : nil
  }

  /// What was already waiting at the start may long have been read. One look at the button will tell, once its chat is
  /// opened during a call.
  mutating func settle() {
    for chat in chats.keys {
      for i in 0..<chats[chat]!.count { chats[chat]!.went.insert("earlier \(i)") }
      chats[chat]!.count = 0
    }
  }

  // MARK: Pressing "Send now"

  /// The one to send on: get ready now, press from `after` on. Only in the chat that is showing, in an app that is on a
  /// call, and never while Claude waits for an answer: that would look like a no. Each try waits longer for the next.
  mutating func due(calls: [String], at t: Double) -> Due? {
    for (chat, c) in chats where t >= c.nextTry && !questions.values.contains(chat) {
      guard let app = app(chat), calls.contains(app), showing[app] == chat else { continue }
      chats[chat]!.tries += 1
      chats[chat]!.nextTry = max(t, c.after) + [6, 10, 15, 30, 60][min(c.tries, 4)]
      return Due(chat: chat, app: app, tries: c.tries + 1, after: c.after)
    }
    return nil
  }
  /// What there is to send on in a chat right now: how many wait, and how many went in but may not be read yet. Nothing
  /// calls a press off.
  func now(_ chat: String, at t: Double) -> (waiting: Int, went: Int) {
    guard let c = chats[chat], let app = app(chat), showing[app] == chat, !questions.values.contains(chat),
      c.count > 0 || t >= c.after
    else { return (0, 0) }
    return (c.count, c.went.count)
  }
  func count(_ chat: String) -> Int { chats[chat]?.count ?? 0 }
  var total: Int { chats.values.reduce(0) { $0 + $1.count + $1.went.count } }

  /// There is no button for them any more, so Claude has read those that went in by themselves.
  mutating func wereRead(_ chat: String) {
    chats[chat]?.went = []
    if chats[chat]?.count == 0 { chats[chat] = nil }
  }
  /// A window just came into view: try again right away instead of waiting out the pause.
  mutating func hurry(at t: Double) {
    for (chat, c) in chats { chats[chat]!.nextTry = max(min(c.nextTry, t + 0.8), c.count > 0 ? 0 : c.after) }
  }

  /// Something waits that only the person can let in: the app, and what to do there.
  func hint(calls: [String], isLocked: Bool = false, at t: Double) -> (app: String, text: String)? {
    for (chat, c) in chats where c.count > 0 && t > c.after {
      guard let app = app(chat), calls.contains(app) else { continue }
      if questions.values.contains(chat) {
        return (app, "asked you something on screen. Once you answer there, what you said goes in.")
      }
      if isLocked { return (app, "reads what you said when it\u{2019}s done with this, because your Mac is locked.") }
      if showing[app] != chat, t > c.after + 8 {
        return (app, "is showing another chat. Open the one you're talking to and what you said goes in.")
      }
    }
    return nil
  }
}
