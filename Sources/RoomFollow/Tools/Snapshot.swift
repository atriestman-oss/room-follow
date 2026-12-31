import SwiftUI

/// Draws the window with a made-up conversation into a picture, without showing it.
@MainActor func snapshot(to file: String, showing what: String?) {
  Settings.areReal = false
  _ = NSApplication.shared
  NSApp.appearance = NSAppearance(named: .darkAqua)
  let m = Model(live: false)
  sample(m, what)
  let view: NSView =
    what == "rooms" ? host(RoomsForm(m: m)) : host(Panel(m: m))
  let window = InFront(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
  window.contentView = view
  window.setContentSize(view.fittingSize)
  view.layoutSubtreeIfNeeded()
  RunLoop.main.run(until: Date() + 0.03)
  // Sharp enough for any screen
  let size = view.bounds.size
  let picture = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  picture.size = size
  view.cacheDisplay(in: view.bounds, to: picture)
  do {
    try picture.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
  } catch {
    print(error.localizedDescription)
    exit(1)
  }
}
/// Switches and sliders only have their colour in the window in front.
private final class InFront: NSWindow {
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
  @objc var hasKeyAppearance: Bool { true }
  @objc var hasMainAppearance: Bool { true }
}
@MainActor private func host(_ view: some View) -> NSView {
  NSHostingView(
    rootView: view.background(Color(nsColor: .windowBackgroundColor)).environment(\.controlActiveState, .key))
}

@MainActor private func sample(_ m: Model, _ what: String?) {
  m.on = true
  let away = what == "away"
  let ceiling = Speakers.Speaker(uid: "ceiling", name: "Ceiling Speakers", kind: .bluetooth)
  m.speakers = Speakers(
    all: [
      .init(uid: "mac", name: "MacBook Pro Speakers", kind: .builtIn), .init(uid: "desk", name: "Desk Speakers"),
      .init(uid: "pods", name: "AirPods Pro", kind: .bluetooth),
    ] + (away ? [] : [ceiling]), normal: "desk")
  m.target = away ? Tile.mainRoom : "ceiling"
  m.microphones = [.init(id: "mac", name: "MacBook Pro Microphone"), .init(id: "phone-mic", name: "iPhone Microphone")]
  m.show(
    main: Room(name: "Bedroom", speaker: Choice(uid: "desk", name: "Desk Speakers")),
    other: Room(name: "Living room", speaker: Choice(uid: "ceiling", name: "Ceiling Speakers")))
  m.volume = 0.62
  m.gate = -46
  m.gain = 4
  m.onlyMe = false
  m.claudeListens = ["call", "two", "picked"].contains(what)
  m.hearing = m.claudeListens
  m.knowsMe = true
  m.who = "You"
  m.micName = away ? "MacBook Pro Microphone" : "iPhone"
  if what == "picked" {
    m.picked = Choice(uid: "mac", name: "MacBook Pro Microphone")
    m.micName = m.picked.name
  }
  m.levels.claude = 0.2
  m.levels.mic = 0.62
  m.levels.pitch = 118
  for i in m.levels.bands.indices {
    let x = Double(i)
    m.levels.bands[i] = Float(max(0.05, 0.9 * exp(-x / 26) * (0.55 + 0.45 * abs(sin(x * 0.9)))))
  }
  let two = what == "two"
  m.canPress = true
  m.claudes = two ? ["Claude 1", "Claude 2"] : ["Claude 1"]
  m.names.saw(m.claudes)
  m.regulars = Regulars(what == "new" ? [] : Set(m.claudes))
  m.onCall = two ? m.claudes : ["call", "picked"].contains(what) ? ["Claude 1"] : []
  m.callNote = two ? "Two calls are on and hear each other. Hang up Claude 1." : ""
  guard what == "off" else { return }
  m.on = false
  m.who = ""
  m.levels.claude = 0
  m.levels.clearMicrophone()
}
