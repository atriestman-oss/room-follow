import SwiftUI

/// Where Claude talks, how loud, and how well it hears. The big button pauses it.
struct Talk: View {
  let mac: Mac
  @Binding var screen: Screen

  /// The most important thing right now, in one line.
  private var status: String {
    let s = mac.state
    if mac.phase != .connected { return "Looking for your Mac\u{2026}" }
    if !s.on { return "Off" }
    if let problem = [mac.soundProblem, s.problem, s.micProblem].first(where: { !$0.isEmpty }) { return problem }
    return s.call == nil && !s.paused ? "Ready for your next call" : s.status
  }

  var body: some View {
    let s = mac.state
    ScrollView {
      VStack(spacing: 18) {
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 3) {
            Text(s.on ? s.here?.name ?? "Room Follow" : "Room Follow")
              .font(.largeTitle.weight(.bold))
              .lineLimit(1)
              .minimumScaleFactor(0.6)
            Text(status).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          Toggle("Room Follow", isOn: Binding(get: { s.on }, set: { mac.tell("on", $0) })).labelsHidden()
        }
        if mac.needsHelp { NotFound() }
        ForEach(s.notices) { notice in Note(notice: notice) { mac.tell(["notice": notice.id]) } }
        PauseButton(mac: mac)
        if s.last.id > 0 { lastLine(s.last) }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
          ForEach(s.outputs) { place in
            RoomTile(
              place: place, isOn: s.on, isHere: place.id == s.target, isConnecting: place.id == s.connecting
            ) { mac.tell(["out": place.id]) }
          }
        }
        .sensoryFeedback(.selection, trigger: s.target)
        sliders
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 10)
      .disabled(mac.phase != .connected)
    }
    .scrollIndicators(.hidden)
    .background(Color.ground)
  }

  private func lastLine(_ line: Line) -> some View {
    Button {
      screen = .transcript
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(line.who).font(.footnote.weight(.semibold)).foregroundStyle(Color.voice(of: line.who))
        Text(line.text)
          .font(.callout)
          .lineLimit(2, reservesSpace: true)
          .truncationMode(.head)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Opens the transcript")
  }

  private var sliders: some View {
    let s = mac.state
    return VStack(spacing: 14) {
      if s.hasVolume {
        Dial(name: "Volume", value: s.volume, range: 0...100, low: "speaker.fill", high: "speaker.wave.3.fill") {
          mac.slide("volume", to: $0)
        }
      }
      Dial(
        name: "Mic sensitivity", value: s.gain, range: -12...24, low: "mic", high: "mic.and.signal.meter.fill",
        signed: true
      ) { mac.slide("gain", to: $0) }
      Gate(mac: mac)
      if !s.micName.isEmpty {
        Label("Listening with \(s.micName)", systemImage: "mic.fill")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(16)
    .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }
}

/// Something to tell, and a button to do something about it.
private struct Note: View {
  let notice: Notice
  let act: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(notice.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
      if !notice.button.isEmpty {
        Button(action: act) { Text(notice.button).font(.headline).frame(maxWidth: .infinity) }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .foregroundStyle(.black)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }
}

/// What to check when the Mac doesn't answer.
private struct NotFound: View {
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Can\u{2019}t find your Mac").font(.headline)
      question("macbook", "Is Room Follow open on your Mac?")
      question("wifi", "Are both on the same Wi-Fi?")
      question("lock.shield", "Is a VPN on? It can keep them apart.")
      question("network", "Is Local Network on for this app?")
      Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(.bordered)
    }
    .font(.subheadline)
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .environment(\.isEnabled, true)  // everything around it waits for the Mac
  }
  private func question(_ icon: String, _ text: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 28)
      Text(text)
    }
  }
}

private struct RoomTile: View {
  let place: Place, isOn: Bool, isHere: Bool, isConnecting: Bool
  let choose: () -> Void

  private var note: String? {
    isConnecting ? "Connecting\u{2026}" : place.away == true ? "Tap to connect" : nil
  }

  var body: some View {
    Button(action: choose) {
      HStack(spacing: 10) {
        Image(systemName: place.icon).font(.title3).frame(width: 30)
        VStack(alignment: .leading, spacing: 1) {
          Text(place.name)
            .font(.callout.weight(.semibold))
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .multilineTextAlignment(.leading)
          if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        Spacer(minLength: 0)
        if isConnecting { ProgressView() }
      }
      .padding(.horizontal, 14)
      .frame(maxWidth: .infinity, minHeight: 58)
      .foregroundStyle(isHere && isOn ? Color.black : .white)
      .background(
        isHere ? isOn ? Color.claude : .gray.opacity(0.45) : .card,
        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isHere ? .isSelected : [])
  }
}

/// Your voice is the spokes, Claude's is the glow. A tap pauses Claude.
private struct PauseButton: View {
  let mac: Mac
  @Environment(\.accessibilityReduceMotion) private var isStill

  var body: some View {
    let s = mac.state, claude = mac.meter.claude, canPause = s.on && mac.phase == .connected
    let isLive = canPause && !s.paused
    Button {
      mac.tell("pause", !s.paused)
    } label: {
      ZStack {
        Circle()
          .fill(
            RadialGradient(
              colors: [.claude.opacity(isLive ? 0.1 + Double(claude) * 0.7 : 0.04), .clear], center: .center,
              startRadius: 60, endRadius: 165)
          )
          .scaleEffect(isStill ? 1 : 0.92 + CGFloat(claude) * 0.16)
        Spokes(bands: mac.meter.bands, isLive: isLive, isHeard: s.hearing)
        Circle()
          .fill(s.paused ? Color.claude : .card)
          .overlay(Circle().stroke(Color.claude.opacity(isLive ? 0.25 + Double(claude) : 0), lineWidth: 2))
          .frame(width: 156, height: 156)
        VStack(spacing: 8) {
          Image(systemName: s.paused ? "play.fill" : "pause.fill")
            .font(.system(size: 40))
            .contentTransition(.symbolEffect(.replace))
          Text(s.paused ? "Resume" : "Pause").font(.headline)
        }
        .foregroundStyle(s.paused ? Color.black : .white)
      }
      .frame(height: 290)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .disabled(!canPause)
    .opacity(canPause ? 1 : 0.4)
    .sensoryFeedback(.impact(weight: .heavy), trigger: s.paused)
    .accessibilityLabel(s.paused ? "Resume Claude" : "Pause Claude")
  }
}

/// Low notes meet at the bottom, high ones at the top.
private struct Spokes: View {
  let bands: [Float], isLive: Bool, isHeard: Bool

  var body: some View {
    Canvas { canvas, size in
      let half = min(size.width, size.height) / 2, inner = half * 0.62, longest = half * 0.34
      let count = bands.count
      for i in 0..<(count * 2) {
        let loud = CGFloat(bands[i < count ? i : 2 * count - 1 - i])
        let angle = (Double(i) / Double(count * 2) * 2 + 0.5) * .pi
        let length = isLive ? max(3, loud * longest) : 3
        func point(_ r: CGFloat) -> CGPoint {
          CGPoint(x: size.width / 2 + cos(angle) * r, y: size.height / 2 + sin(angle) * r)
        }
        var spoke = Path()
        spoke.move(to: point(inner))
        spoke.addLine(to: point(inner + length))
        canvas.stroke(
          spoke, with: .color(isLive && isHeard ? .you.opacity(0.45 + 0.55 * loud) : .white.opacity(0.22)),
          style: StrokeStyle(lineWidth: 3, lineCap: .round))
      }
    }
  }
}

private struct Dial: View {
  let name: String, value: Int, range: ClosedRange<Double>
  let low: String, high: String
  var signed = false
  let change: (Int) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(name).font(.subheadline.weight(.medium))
        Spacer()
        Text(signed && value > 0 ? "+\(value)" : "\(value)")
          .font(.subheadline.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Slider(value: whole(value, change), in: range) {
        Text(name)
      } minimumValueLabel: {
        Image(systemName: low).foregroundStyle(.secondary)
      } maximumValueLabel: {
        Image(systemName: high).foregroundStyle(.secondary)
      }
    }
  }
}

/// The line slides along until the room stays gray and only your voice turns it green.
private struct Gate: View {
  let mac: Mac

  var body: some View {
    let gate = mac.state.gate, isOff = gate <= -70
    let isOpen = !isOff && CGFloat(mac.meter.me) >= CGFloat(gate + 70) / 60
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Noise gate").font(.subheadline.weight(.medium))
        Spacer()
        Text(isOff ? "Off" : "\(gate) dB").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
      }
      GeometryReader { area in
        ZStack(alignment: .leading) {
          Capsule().fill(.white.opacity(0.12))
          Capsule()
            .fill(isOpen ? Color.you : .white.opacity(0.45))
            .frame(width: max(8, CGFloat(mac.meter.me) * area.size.width))
        }
      }
      .frame(height: 8)
      .padding(.horizontal, 12)
      .accessibilityHidden(true)
      Slider(value: whole(gate) { mac.slide("gate", to: $0) }, in: -70 ... -10) { Text("Noise gate") }
      Text(isOff ? "Claude hears everything." : "Set it so the bar only turns green when you talk.")
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
  }
}

/// A slider in whole steps.
private func whole(_ value: Int, _ change: @escaping (Int) -> Void) -> Binding<Double> {
  Binding(
    get: { Double(value) },
    set: {
      let new = Int($0.rounded())
      if new != value { change(new) }
    })
}
