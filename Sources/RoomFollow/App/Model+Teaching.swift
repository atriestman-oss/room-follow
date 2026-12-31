import Foundation

// Claude can move by itself, with whoever wears an Apple Watch or carries an iPhone. It first has to learn how strong
// their signals are in each of the two rooms.

extension Model {
  var taught: Bool { spots.values.contains { $0.quality > 1 } }

  func heardSignal(_ device: String, _ signal: Double) {
    decider.add(device, signal, at: uptime())
    if !teaching.isEmpty && countdown <= 10 { readings[device, default: []].append(signal) }
  }

  /// 4 times a second.
  func followSignals(at t: Double) {
    guard follow, !staysPut, taught, teaching.isEmpty, decider.update(spots, at: t, dt: 0.25) else { return }
    go(decider.inOther ? otherSpeaker : Tile.mainRoom, isNewRoom: true)
  }

  private var mainName: String { tiles.first { $0.id == Tile.mainRoom }?.name ?? "main room" }
  private var otherName: String { tiles.first { $0.id == otherSpeaker }?.name ?? "other room" }

  /// Walks somebody through both rooms, speaking from the speakers in each. Only the last 10 seconds in a room count.
  func teach() {
    guard teaching.isEmpty else { return }
    guard on, !otherSpeaker.isEmpty else {
      problem = on ? "Connect the speaker in your other room first" : "Turn it on first, then it can learn your rooms"
      return
    }
    tracker.start()
    teaching = mainName
    countdown = 16
    readings = [:]
    say("Walk around the \(mainName).", on: mainSpeaker)
  }

  /// Once a second.
  func teachSecond() {
    if follow && !staysPut || !teaching.isEmpty { tracker.askIfNeeded() }
    guard !teaching.isEmpty, countdown > 0 else { return }
    countdown -= 1
    let inOther = teaching == otherName
    if inOther && countdown == 14 {
      say("Now walk around the \(otherName), until I say done.", on: Device.uid(otherSpeaker))
    }
    guard countdown == 0 else { return }
    if !inOther {
      mainReadings = readings
      readings = [:]
      teaching = otherName
      countdown = 35
      say("\(mainName) done. Now go to the \(otherName). I'll talk to you there.", on: mainSpeaker)
      return
    }
    spots = [:]
    for (device, main) in mainReadings {
      guard let other = readings[device], main.count > 2, other.count > 2 else { continue }
      let (a, b) = (Self.middle(main), Self.middle(other))
      spots[device] = Spot(main: a.value, mainSpread: a.spread, other: b.value, otherSpread: b.spread)
    }
    keep(json: "signals", spots)
    teaching = ""
    tracker.stop()
    say(
      taught ? "Done. I know both rooms now." : "Those two rooms looked the same to me. Please try again.",
      on: Device.uid(otherSpeaker))
  }
  private static func middle(_ values: [Double]) -> (value: Double, spread: Double) {
    let middle = values.sorted()[values.count / 2]
    return (middle, sqrt(values.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Double(values.count)))
  }

  private func say(_ text: String, on speaker: Device?) {
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    tool.arguments = (speaker.map { ["-a", "\($0.id)"] } ?? []) + [text]
    try? tool.run()
  }
}
