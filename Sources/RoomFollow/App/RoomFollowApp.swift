import SwiftUI

struct RoomFollowApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @StateObject private var m: Model
  @State private var isInMenuBar = true

  init() {
    LogFile.isOn = true
    LogFile.add("opened")
    let model = Model()
    _m = StateObject(wrappedValue: model)
    AppDelegate.model = model
  }
  var body: some Scene {
    Window("Room Follow", id: "main") { Panel(m: m) }.windowResizability(.contentSize)
    MenuBarExtra(
      "Room Follow", systemImage: m.on ? Self.filled(m.here?.icon) : "hifispeaker",
      isInserted: Binding(get: { isInMenuBar }, set: { if !$0 { wasTakenOut() } })
    ) { Panel(m: m) }.menuBarExtraStyle(.window)
  }
  /// macOS reports this whenever the picture goes, but only somebody who drags it out holds \u{2318}.
  private func wasTakenOut() {
    if NSEvent.modifierFlags.contains(.command) { isInMenuBar = false }
  }
  /// Menu bar pictures read best filled in, and most have such a version.
  private static func filled(_ icon: String?) -> String {
    let icon = icon ?? "hifispeaker"
    return NSImage(systemSymbolName: icon + ".fill", accessibilityDescription: nil) == nil ? icon : icon + ".fill"
  }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
  @MainActor static var model: Model?

  /// Two at once would take the microphone away from each other, also if somebody has built one of them with another ID.
  /// With an option, it isn't the app but one of its tools.
  nonisolated static func otherCopy(of name: String = "RoomFollow", not old: pid_t = 0) -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first {
      $0.executableURL?.lastPathComponent == name && ![getpid(), old].contains($0.processIdentifier)
        && !ClaudeApps.arguments($0.processIdentifier).contains { $0.hasPrefix("--") }
    }
  }

  /// macOS opens everything again after a restart that was open before. This app only opens when somebody opens it.
  func applicationDidFinishLaunching(_ notification: Notification) { NSApp.disableRelaunchOnLogin() }

  func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

  func applicationWillTerminate(_ notification: Notification) {
    LogFile.add("quit")
    Self.model?.shutdown()
  }
}
