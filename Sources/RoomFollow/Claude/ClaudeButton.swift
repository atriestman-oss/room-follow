import Accessibility
import AppKit
import ApplicationServices

/// Presses three of Claude's own buttons, the way VoiceOver does. When somebody asks for it, it also chooses this app in
/// Claude's menu of microphones. It touches nothing else in Claude's window. macOS asks for permission once.
enum ClaudeButton: String {
  case end, start, send

  /// Exactly as Claude names them, today's name first.
  var names: [String] {
    switch self {
    case .end: ["End call", "End voice mode"]
    case .start: ["Talk to Claude", "Use voice mode"]
    case .send: ["Send"]  // "Send now", or "Send 2 now" for several
    }
  }

  // "Send now" says in a hidden note what it is about to do. With one of these, Claude reads what is waiting and
  // carries on. Any other note would end its whole answer or start a new one.

  /// Above the message box: a button for each message.
  static let next = "Claude reads this message at its next step."
  /// In the chat: one button for all of them. Commands that are running carry on in the background.
  static let step = ["this message", "these messages"].map {
    "Stops Claude\u{2019}s current step so it reads \($0) next."
  }

  enum Outcome: String { case pressed, seen, notFound, noAnswer, notAllowed, locked, off, wouldStop, notWanted }

  static var allowed: Bool { AXIsProcessTrusted() }
  /// Shows macOS's own question. Only the person can turn the switch on.
  static func ask() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
  }

  /// Everything below happens here: a busy window can take seconds to answer.
  static let queue = DispatchQueue(label: "buttons", qos: .userInitiated)
  /// The note seen last, for the log.
  private(set) static var note = ""

  // MARK: Waking a window

  // Claude's window describes itself only when asked, and needs about 2 s for that. Doing so all the time would slow it
  // down, so it is asked for each press, or for as long as a call is on: a window that was in view during the call can
  // then be reached on another desktop too.

  private static var kept = Set<pid_t>()
  private static func wake(_ pid: pid_t, _ on: Bool) {
    AXUIElementSetAttributeValue(
      AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString,
      on ? kCFBooleanTrue : kCFBooleanFalse)
  }
  static func keepAwake(_ pids: [pid_t]) {
    queue.async {
      let new = Set(pids)
      for pid in new.symmetricDifference(kept) { wake(pid, new.contains(pid)) }
      kept = new
    }
  }
  /// Before quitting: leave Claude as it was.
  static func release() {
    let done = DispatchSemaphore(value: 0)
    queue.async {
      for pid in kept { wake(pid, false) }
      kept = []
      done.signal()
    }
    _ = done.wait(timeout: .now() + 2)
  }
  /// A window on another desktop shows what it looked like when it was left. Bringing the call button into view,
  /// where it always is, changes nothing but makes it catch up.
  private static func nudge(_ windows: [AXUIElement]) {
    for page in windows.flatMap(pages) {
      for name in end.names + start.names {
        if let button = search(page, name).first(where: { end.named($0) || start.named($0) }) {
          AXUIElementPerformAction(button, "AXScrollToVisible" as CFString)
          break
        }
      }
    }
  }

  // MARK: Pressing

  /// Not on the main thread.
  /// - Parameters:
  ///   - justLook: find the button, but leave it alone.
  ///   - patience: how many seconds a busy Mac may need until the window is awake. Once it is, a button that doesn't
  ///     show within 3 s isn't there.
  ///   - after: get ready now, but don't press before then.
  ///   - mine: for "Send now": how many messages from the call wait, and how many went in by themselves but may not
  ///     be read yet. Asked all along, because it can change while looking. None at all calls it off.
  func press(
    in pid: pid_t, justLook: Bool = false, patience: Double = 15, after: Double = 0,
    mine: () -> (waiting: Int, went: Int) = { (1, 0) }
  ) -> Outcome {
    Self.note = ""
    var count = (waiting: 1, went: 0)
    let isWanted = {
      count = mine()
      return count != (0, 0)
    }
    return Self.reach(pid, patience: patience, after: after, isWanted: isWanted) { window in
      guard let button = find(window, waiting: count.waiting, mayOpen: !justLook) else { return nil }
      if self == .send {
        // Something may be said, read or taken back this very moment. Then start over.
        usleep(150_000)
        if mine() != count { return .notWanted }
      }
      return push(button, justLook)
    }
  }
  /// Wakes Claude, and tries its windows one after the other until one has an answer.
  private static func reach(
    _ pid: pid_t, patience: Double = 15, after: Double = 0, isWanted: () -> Bool = { true },
    _ attempt: (AXUIElement) -> Outcome?
  ) -> Outcome {
    guard allowed else { return .notAllowed }
    guard !Screen.isLocked else { return .locked }
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 3)
    let app = AXUIElementCreateApplication(pid), isKept = kept.contains(pid)
    if !isKept { wake(pid, true) }
    defer { if !isKept { wake(pid, false) } }
    var windows = windows(app, pid), awake: Double?
    let until = max(uptime(), after) + patience
    while uptime() < min(until, max(awake ?? until, after) + 3) {
      if windows.isEmpty { windows = Self.windows(app, pid) }
      if !isWanted() { return .notWanted }
      if uptime() >= after {
        if isKept {
          nudge(windows)
          usleep(400_000)
        }
        for window in windows { if let outcome = attempt(window) { return outcome } }
      }
      if awake == nil, Self.awake(windows) { awake = uptime() }
      usleep(150_000)
    }
    return Screen.isLocked ? .locked : windows.isEmpty ? .noAnswer : .notFound
  }
  private func push(_ button: AXUIElement, _ justLook: Bool) -> Outcome {
    if self == .send {
      Self.note = Self.note(of: button) ?? "no note"
      guard Self.note == Self.next || Self.step.contains(Self.note) else { return .wouldStop }
    }
    if Self.get(button, kAXEnabledAttribute) as? Bool == false || !Self.canPress(button) { return .off }
    if justLook { return .seen }
    let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
    usleep(150_000)
    // A busy page may press it and answer too late.
    return result == .success || result == .cannotComplete ? .pressed : .noAnswer
  }

  /// A window that is only half awake shows its buttons and says yes to a press, but does nothing. Then the button
  /// doesn't offer to be pressed.
  private static func canPress(_ element: AXUIElement) -> Bool {
    var actions: CFArray?
    return AXUIElementCopyActionNames(element, &actions) == .success
      && (actions as? [String])?.contains(kAXPressAction) == true
  }
  private static func awake(_ windows: [AXUIElement]) -> Bool {
    let all = windows.flatMap(pages)
    return !all.isEmpty && all.allSatisfy { search($0, "").contains(where: canPress) }
  }

  // MARK: Choosing the microphone

  /// The button next to the message box. A right click on it opens Claude's menu of microphones.
  private static let microphone = ["Dictate", "Turn on microphone", "Press and hold to record", "Voice mode"]

  /// Brings an app to the front. A window that nobody can see doesn't open menus.
  static func show(_ pid: pid_t) {
    guard Hooks.program == nil else { return }
    AXUIElementSetAttributeValue(
      AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
  }
  /// Chooses `name` in that menu. Not on the main thread. The menu is still open afterwards if `note` says so.
  static func choose(microphone name: String, in pid: pid_t) -> Outcome {
    note = ""
    return reach(pid) { window in
      for page in pages(window) {
        let all = microphone.lazy.compactMap { wish in
          search(page, wish).last { isButton($0) && labels($0).contains(wish) }
        }
        guard let button = all.first else { continue }
        // During a call it is switched off.
        if get(button, kAXEnabledAttribute) as? Bool == false { return .off }
        let messageBox = search(page, "", for: "AXTextFieldSearchKey").last
        AXUIElementPerformAction(button, kAXShowMenuAction as CFString)
        var entry: AXUIElement?
        let isThere = wait(3) {
          entry = walk(page) {
            role($0) == kAXMenuItemRole && canPress($0) && labels($0).contains { $0.hasPrefix(name) }
          }
          return entry != nil
        }
        if let entry { AXUIElementPerformAction(entry, kAXPressAction as CFString) }
        // Then it has the check mark, or the menu closes by itself.
        let isDone = isThere && wait(4) { entry.map { isChecked($0) || role($0).isEmpty } == true }
        // It usually stays open until somebody clicks somewhere else.
        if let messageBox { AXUIElementPerformAction(messageBox, kAXPressAction as CFString) }
        if let entry, !wait(1, until: { role(entry).isEmpty }) { note = "open" }
        return isDone ? .pressed : .noAnswer
      }
      return nil
    }
  }
  private static func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
    let end = uptime() + seconds
    while uptime() < end {
      usleep(100_000)
      if done() { return true }
    }
    return false
  }

  // MARK: Finding the button

  private func find(_ window: AXUIElement, waiting: Int, mayOpen: Bool) -> AXUIElement? {
    for page in Self.pages(window) {
      if self != .send {
        for name in names { if let button = Self.search(page, name).first(where: fits) { return button } }
        if let button = Self.walk(page, to: fits) { return button }
        continue
      }
      let all = Self.search(page, names[0], most: 200).filter(fits)
      if let one = all.last(where: { Self.step.contains(Self.note(of: $0) ?? "") }) { return one }
      // What went in by itself has no button of its own above the message box.
      guard waiting > 0 else { continue }
      // The call's own messages are the last ones, and the oldest of them goes first.
      if !all.isEmpty { return all[max(0, all.count - waiting)] }
      if mayOpen, let row = Self.search(page, "messages queued").first(where: Self.isFolded) {
        AXUIElementPerformAction(row, kAXPressAction as CFString)  // the next look finds them
      }
    }
    return nil
  }
  private func fits(_ element: AXUIElement) -> Bool {
    let isOff = self == .start && Self.get(element, kAXEnabledAttribute) as? Bool == false
    return named(element) && (Self.canPress(element) || isOff)
  }
  private func named(_ element: AXUIElement) -> Bool {
    Self.isButton(element)
      && Self.labels(element).contains { label in
        self == .send
          ? label.range(of: #"^Send( \d+)? now\b"#, options: .regularExpression) != nil : names.contains(label)
      }
  }
  /// Two or more waiting messages are folded into one row, "3 messages queued". Opening it shows a button for each.
  private static func isFolded(_ element: AXUIElement) -> Bool {
    labels(element).contains { $0.range(of: #"^\d+ messages queued"#, options: .regularExpression) != nil }
      && get(element, "AXExpanded") as? Bool == false && canPress(element)
  }
  /// The hidden note on a button. Chrome hands it over packed.
  private static func note(of element: AXUIElement) -> String? {
    if let data = get(element, "AXCustomContent") as? Data,
      let all = try? NSKeyedUnarchiver.unarchivedObject(
        ofClasses: [NSArray.self, AXCustomContent.self], from: data) as? [AXCustomContent],
      let note = all.first(where: { $0.label == "description" })
    {
      return note.value
    }
    return get(element, kAXHelpAttribute) as? String
  }

  // MARK: Asking macOS

  private static func get(_ element: AXUIElement, _ what: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, what as CFString, &value) == .success ? value : nil
  }
  private static func children(_ element: AXUIElement) -> [AXUIElement] {
    get(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  }
  private static func role(_ element: AXUIElement) -> String { get(element, kAXRoleAttribute) as? String ?? "" }
  private static func isChecked(_ entry: AXUIElement) -> Bool {
    (get(entry, kAXMenuItemMarkCharAttribute) as? String)?.isEmpty == false
  }
  private static func isButton(_ element: AXUIElement) -> Bool {
    [kAXButtonRole, kAXPopUpButtonRole, kAXCheckBoxRole].contains(role(element))
  }
  private static func labels(_ element: AXUIElement) -> [String] {
    [kAXDescriptionAttribute, kAXTitleAttribute].compactMap { get(element, $0) as? String }
  }

  /// The window in front first, so that a call starts where the person is looking.
  private static func windows(_ app: AXUIElement, _ pid: pid_t) -> [AXUIElement] {
    let front = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].compactMap { get(app, $0) }
    let all =
      front.map { $0 as! AXUIElement } + (get(app, kAXWindowsAttribute) as? [AXUIElement] ?? []) + elsewhere(pid)
    return all.reduce(into: []) { seen, window in
      if !seen.contains(where: { CFEqual($0, window) }) { seen.append(window) }
    }
  }
  /// An app leaves windows on other desktops out of its own list. They still answer when asked by number.
  private static func elsewhere(_ pid: pid_t) -> [AXUIElement] {
    typealias Make = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementCreateWithRemoteToken") else {
      return []
    }
    let make = unsafeBitCast(symbol, to: Make.self), until = uptime() + 1.5
    var token = Data(count: 20), found = [AXUIElement]()
    token.withUnsafeMutableBytes {
      $0.storeBytes(of: pid, toByteOffset: 0, as: Int32.self)
      $0.storeBytes(of: 0x636f_636f, toByteOffset: 8, as: Int32.self)
    }
    for id in UInt64(0)..<4000 where uptime() < until {
      token.withUnsafeMutableBytes { $0.storeBytes(of: id, toByteOffset: 12, as: UInt64.self) }
      if let element = make(token as CFData)?.takeRetainedValue(), role(element) == kAXWindowRole {
        found.append(element)
      }
    }
    return found
  }

  /// Claude's own pages. The same window can also show other websites, and their buttons are none of our business.
  private static func pages(_ window: AXUIElement) -> [AXUIElement] {
    var found = [AXUIElement](), look = [window], seen = 0
    while !look.isEmpty, seen < 400 {
      let element = look.removeFirst()
      seen += 1
      if role(element) != "AXWebArea" { look += children(element) } else if isClaude(element) { found.append(element) }
    }
    return found
  }
  private static func isClaude(_ page: AXUIElement) -> Bool {
    guard Hooks.program == nil, let url = get(page, kAXURLAttribute) as? URL else { return true }
    return ["app", "file"].contains(url.scheme)
      || ["claude.ai", "claude.com"].contains { url.host() == $0 || url.host()?.hasSuffix("." + $0) == true }
  }
  /// One question the page answers itself, however long the chat is.
  private static func search(
    _ page: AXUIElement, _ name: String, for kind: String = "AXButtonSearchKey", most: Int = 40
  ) -> [AXUIElement] {
    let question: [String: Any] = [
      "AXSearchKey": kind, "AXSearchText": name, "AXDirection": "AXDirectionNext",
      "AXResultsLimit": most, "AXImmediateDescendantsOnly": false, "AXVisibleOnly": false,
    ]
    var answer: AnyObject?
    AXUIElementCopyParameterizedAttributeValue(
      page, "AXUIElementsForSearchPredicate" as CFString, question as CFDictionary, &answer)
    return answer as? [AXUIElement] ?? []
  }
  /// For a page that can't search itself. The newest things are at the end, so start there.
  private static func walk(_ page: AXUIElement, to fits: (AXUIElement) -> Bool) -> AXUIElement? {
    var look = [page], seen = 0
    let until = uptime() + 2
    while let element = look.popLast(), seen < 6000, uptime() < until {
      seen += 1
      if fits(element) { return element }
      look += children(element)
    }
    return nil
  }
}
