import SwiftUI

@main struct RoomFollowPhone: App {
  @State private var mac = Mac()
  @Environment(\.scenePhase) private var scene

  var body: some Scene {
    WindowGroup {
      Root(mac: mac)
        .preferredColorScheme(.dark)
        .tint(.claude)
        .onOpenURL { mac.open($0) }
        .onChange(of: scene) { mac.sceneChanged(to: scene) }
        .task { if let link = Rehearsal.link { mac.open(link) } }
    }
  }
}

/// In the simulator it can start already connected, and on any screen. See docs/development.md.
enum Rehearsal {
  static func value(_ name: String) -> String? {
    #if targetEnvironment(simulator)
      ProcessInfo.processInfo.environment[name]
    #else
      nil
    #endif
  }
  static var link: URL? { value("ROOM_FOLLOW_LINK").flatMap(URL.init) }
  static var screen: Screen? { value("ROOM_FOLLOW_SCREEN").flatMap(Screen.init) }
}

extension Color {
  static let claude = Color(red: 0.96, green: 0.56, blue: 0.36)
  static let you = Color(red: 0.36, green: 0.86, blue: 0.74)
  static let ground = Color(red: 0.055, green: 0.055, blue: 0.06)
  static let card = Color(red: 0.115, green: 0.115, blue: 0.125)

  static func voice(of who: String) -> Color { who == "Claude" ? .claude : who == "You" ? .you : .secondary }
}

enum Screen: String { case talk, transcript, controls }

struct Root: View {
  @Bindable var mac: Mac
  @State private var screen = Rehearsal.screen ?? .talk

  var body: some View {
    Group {
      if mac.phase == .unpaired {
        Welcome()
      } else {
        VStack(spacing: 0) {
          CallBar(mac: mac, screen: $screen)
          TabView(selection: $screen) {
            Tab("Talk", systemImage: "waveform", value: .talk) { Talk(mac: mac, screen: $screen) }
            Tab("Transcript", systemImage: "text.bubble", value: .transcript) { Transcript(mac: mac) }
            Tab("Controls", systemImage: "slider.horizontal.3", value: .controls) { Controls(mac: mac) }
          }
        }
        .background(Color.ground)
      }
    }
    .alert(
      "Connect to a different Mac?",
      isPresented: Binding(get: { mac.newPairing != nil }, set: { if !$0 { mac.newPairing = nil } })
    ) {
      Button("Connect") { if let new = mac.newPairing { mac.pair(new) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This replaces the Mac this iPhone is connected to now.")
    }
  }
}

struct Welcome: View {
  var body: some View {
    VStack(spacing: 18) {
      Image(systemName: "qrcode.viewfinder").font(.system(size: 64, weight: .light)).foregroundStyle(Color.claude)
      Text("Connect to your Mac").font(.title.weight(.bold))
      Text("In Room Follow on your Mac, click Connect iPhone. Then point this iPhone\u{2019}s camera at the code.")
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ground)
  }
}
