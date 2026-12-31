import AVFoundation
import Speech

/// What the app finds on this Mac. Meant for bug reports, so it says what things are, and never what they are called.
@MainActor func check() {
  func say(_ what: String, _ found: String) {
    print(what.padding(toLength: 24, withPad: " ", startingAt: 0) + found)
  }
  func kind(_ d: Device) -> String {
    if d == Device.iPhoneMicrophone { return "iPhone" }
    return d.isBuiltIn ? "built in" : d.isBluetooth ? "Bluetooth" : d.isScreen ? "screen" : "wired"
  }
  func permission(_ s: AVAuthorizationStatus) -> String {
    s == .authorized ? "allowed" : s == .notDetermined ? "not asked yet" : "not allowed"
  }
  let system = ProcessInfo.processInfo.operatingSystemVersion
  say("macOS", "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
  for s in Device.speakers {
    let isNormal = s == Device.normalOutput ? ", the normal one" : ""
    say("Speaker", "\(kind(s)), \(Int(s.rate)) Hz, \(Int(s.delay * 1000)) ms late\(isNormal)")
  }
  for m in Device.microphones { say("Microphone", "\(kind(m)), \(Int(m.rate)) Hz") }
  say("BlackHole 2ch", Device.blackHole.map { "installed, \(Int($0.rate)) Hz" } ?? "not installed")
  let isThere = Device.all.contains { $0.name == OwnMicrophone.name }
  say("Microphone for Claude", isThere ? "there" : "not there, as always while the app is off")
  say("Claude", "\(ClaudeApps().open().count) open, \(Router.sources(everything: false).count) audio programs")
  say("Voice model", VoiceID.available ? "included" : "not included, so it can't tell people apart")
  say("Press Claude's buttons", ClaudeButton.allowed ? "allowed" : "not allowed")
  say("Microphone use", permission(AVCaptureDevice.authorizationStatus(for: .audio)))
  let speech = SFSpeechRecognizer.authorizationStatus()
  say(
    "Speech recognition", speech == .authorized ? "allowed" : speech == .notDetermined ? "not asked yet" : "not allowed"
  )
}
