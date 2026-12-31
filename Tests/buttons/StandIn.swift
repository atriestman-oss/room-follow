import AVFoundation
import WebKit

// A stand-in for one Claude app, to test the buttons: a long chat with the same call button, the same waiting messages, and
// the same lines in its log. Nobody sees it: the window is see-through and never in front. On a call it opens the default
// microphone and speakers, keeps nothing, and plays silence.
//
//   StandIn --user-data-dir=/x/Stand-1 --page=chat.html        RF_LOG: the folder for its log
//
// Orders come in a file, "<name>.do", one per line. It deletes the file when it has done them:
//
//   hold KIND WORD    something said on a call waits above the message box. KIND is what "Send now" would do to it: "joins"
//                     lets Claude read it, "stops" ends Claude's answer, "starts" begins a new one.
//   old KIND WORD     the same, but typed before the call, so the log says nothing
//   wait KIND WORD    something said on a call waits in the chat. KIND: "steps" stops only what Claude is doing, "ends" ends
//                     its answer.
//   join KIND WORD    the same, but it goes in by itself
//   typed KIND WORD   the same, but typed
//   seen              Claude has read everything in the chat
//   ask, answer       Claude asks something on screen, and gets an answer
//   show CHAT         another chat is showing. "own" is the one it is on a call for.
//   cancel, empty     all that waits is gone, with and without a line in the log
//   off               the call button is grayed out
//   forget            its menu of microphones doesn't have Room Follow any more
//
// Every button that is pressed goes into "<name>.did".

final class StandIn: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
  private let name: String, page: URL, folder: String
  /// The chat it is on a call for.
  private var chat: String { "local_" + String(repeating: name.hasSuffix("2") ? "2" : "1", count: 36) }
  private var window: NSWindow!, web: WKWebView!, sound: AVAudioEngine?
  private var wentInByThemselves = 0, question = ""

  override init() {
    func option(_ option: String) -> String {
      CommandLine.arguments.first { $0.hasPrefix("--\(option)=") }.map { String($0.dropFirst(option.count + 3)) } ?? ""
    }
    name = (option("user-data-dir") as NSString).lastPathComponent
    page = URL(fileURLWithPath: option("page"))
    folder = ProcessInfo.processInfo.environment["RF_LOG"] ?? "/nowhere"
  }

  func applicationDidFinishLaunching(_: Notification) {
    let settings = WKWebViewConfiguration()
    // Otherwise a page that nobody can see goes to sleep after a minute.
    settings.preferences.inactiveSchedulingPolicy = .none
    settings.preferences.setValue(false, forKey: "pageVisibilityBasedProcessSuppressionEnabled")
    settings.userContentController.add(self, name: "standIn")
    let size = CGSize(width: 420, height: 300)
    web = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: settings)
    window = NSWindow(
      contentRect: CGRect(origin: CGPoint(x: name.hasSuffix("2") ? 480 : 40, y: 40), size: size),
      styleMask: .titled, backing: .buffered, defer: false)
    window.title = "Stand-in \(name)"
    window.contentView = web
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.hasShadow = false
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    window.orderBack(nil)
    web.loadFileURL(page, allowingReadAccessTo: page)
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in self.lookForOrders() }
  }

  // MARK: Its log

  private func log(_ line: String) { add("2026-01-01 00:00:00 [info] \(line)", to: "main.log") }
  private func add(_ line: String, to file: String) {
    let path = "\(folder)/\(file)", data = Data((line + "\n").utf8)
    guard let handle = FileHandle(forWritingAtPath: path) else {
      return try! data.write(to: URL(fileURLWithPath: path))
    }
    _ = try? handle.seekToEnd()
    handle.write(data)
    try? handle.close()
  }
  private func logMessage(_ priority: String) {
    log("LocalSessions.sendMessage: sessionId=\(chat), messageLength=9, priority=\(priority)")
  }

  // MARK: Orders from the test

  private func lookForOrders() {
    let path = "\(folder)/\(name).do"
    guard let orders = try? String(contentsOfFile: path, encoding: .utf8) else { return }
    try? FileManager.default.removeItem(atPath: path)
    for line in orders.split(separator: "\n") {
      let words = line.split(separator: " ").map(String.init)
      follow(words[0], words.dropFirst().map { "'\($0)'" }.joined(separator: ","), words.last!)
    }
  }
  private func follow(_ order: String, _ message: String, _ last: String) {
    func run(_ script: String) { web.evaluateJavaScript(script) }
    switch order {
    case "hold":
      run("hold(\(message))")
      logMessage("later")
    case "old": run("hold(\(message))")
    case "wait":
      run("put(\(message))")
      logMessage("later")
    case "join":
      run("put(\(message))")
      logMessage("later")
      let id = UUID().uuidString.lowercased()
      wentInByThemselves += 1
      log("LocalSessions.promoteQueuedMessageUnpressed: sessionId=\(chat), uuid=\(id), turnOf=\(id)")
    case "typed":
      run("put(\(message))")
      logMessage("next")
    case "seen":
      run("read()")
      wentInByThemselves = 0
    case "ask":
      question = UUID().uuidString.lowercased()
      log("Emitted tool permission request \(question) for AskUserQuestion in session \(chat)")
    case "answer": log("Received permission response for \(question): once (tool: AskUserQuestion)")
    case "show": log("[CCD] LocalSessions.setFocusedSession: sessionId=\(last == "own" ? chat : last)")
    case "empty": run("takeBack()")
    case "cancel":
      run("takeBack()")
      log("LocalSessions.cancelQueuedMessage: sessionId=\(chat), uuid=x")
    case "off": run("turnOff(true)")
    case "forget": run("devices.pop(); chosen = 0")
    default: print("\(name) doesn't know \(order)")
    }
  }

  // MARK: A button was pressed

  func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
    let what = message.body as? String ?? ""
    print(name, what)
    fflush(stdout)
    switch what {
    case "start": openSound()
    case "end":
      sound?.inputNode.removeTap(onBus: 0)
      sound?.stop()
      sound = nil
    default:
      if what.hasPrefix("sent ") { logSent(what) }
      add(what, to: "\(name).did")
    }
  }
  private func logSent(_ what: String) {
    let isInChat = what.hasPrefix("sent steps") || what.hasPrefix("sent ends")
    let count = isInChat ? what.split(separator: "+").count : 1
    for _ in 0..<max(0, count - wentInByThemselves) {
      log("LocalSessions.promoteQueuedMessage: sessionId=\(chat), uuid=x")
    }
    wentInByThemselves = 0
    if isInChat { log("LocalSessions.sendSteeredNow: sessionId=\(chat), uuid=x") }
  }
  private func openSound() {
    guard sound == nil else { return }
    let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: nil)
    engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in }
    do {
      try engine.start()
      sound = engine
    } catch { print(name, "no sound:", error.localizedDescription) }
  }
}

let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "test")
let app = NSApplication.shared, standIn = StandIn()
app.delegate = standIn
app.setActivationPolicy(.accessory)
app.run()
