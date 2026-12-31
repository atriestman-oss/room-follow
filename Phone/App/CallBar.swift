import SwiftUI

/// On every screen: whether a Claude call is on, in which app, and for how long. A tap opens the transcript, and the
/// button starts a call or hangs up.
struct CallBar: View {
  let mac: Mac
  @Binding var screen: Screen
  /// The Claude that was asked to start a call, until it has.
  @State private var asked = ""

  private enum Now: Equatable {
    case looking, idle, calling(String), on(Call)
    /// Two calls would hear each other. The Mac hangs up the older one, or somebody here has to.
    case switching(Call), two(Call)
  }
  private var now: Now {
    guard mac.phase == .connected else { return .looking }
    let state = mac.state, live = state.calls.filter(\.live)
    guard let first = live.first, let last = live.last else { return asked.isEmpty ? .idle : .calling(asked) }
    if live.count == 1 { return .on(last) }
    return state.canPress && state.oneCall && state.callNote.isEmpty ? .switching(last) : .two(first)
  }
  private var look: (words: String, icon: String, color: Color, ink: Color) {
    let quiet = Color.white.opacity(0.7)
    return switch now {
    case .looking: ("Looking for your Mac\u{2026}", "questionmark.circle", .card, quiet)
    case .idle: ("Not on a call", "phone.down.fill", .card, quiet)
    case .calling(let name): ("Calling \(name)\u{2026}", "phone.fill", .card, quiet)
    case .on(let call): ("On a call with \(call.name)", "phone.fill", .green, .black)
    case .switching(let call): ("Switching to \(call.name)\u{2026}", "phone.fill", .green, .black)
    case .two: ("Two calls are on", "exclamationmark.triangle.fill", .orange, .black)
    }
  }

  var body: some View {
    let look = look, note = mac.phase == .connected ? mac.state.callNote : ""
    VStack(spacing: 4) {
      HStack(spacing: 10) {
        Button(action: read) {
          HStack(spacing: 10) {
            Image(systemName: look.icon).contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 0) {
              Text(look.words).lineLimit(1).minimumScaleFactor(0.8)
              if case .on(let call) = now {
                Text(min(call.began, .now), style: .timer).font(.caption.weight(.medium).monospacedDigit())
              }
            }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(mac.state.call != nil)
        .accessibilityHint(mac.state.call != nil ? "Opens the transcript" : "")
        if mac.state.canPress { button }
      }
      .font(.subheadline.weight(.semibold))
      .padding(.leading, 16)
      .padding(.trailing, 6)
      .frame(maxWidth: .infinity, minHeight: 48)
      .foregroundStyle(look.ink)
      .background(look.color, in: Capsule())
      if !note.isEmpty {
        Text(note)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 16)
      }
    }
    .animation(.easeInOut(duration: 0.25), value: now)
    .animation(.easeInOut(duration: 0.25), value: note)
    .padding(.horizontal, 18)
    .padding(.vertical, 6)
    .sensoryFeedback(trigger: mac.state.calls.filter(\.live).count) { $1 > $0 ? .success : .warning }
    .onChange(of: mac.state.call?.id) { if mac.state.call != nil { asked = "" } }
    .onChange(of: note) { if !note.isEmpty { asked = "" } }
  }

  @ViewBuilder private var button: some View {
    let claudes = mac.state.claudes
    switch now {
    case .looking: EmptyView()
    case .calling: ProgressView().tint(.white).padding(.trailing, 10)
    case .switching: ProgressView().tint(.black).padding(.trailing, 10)
    case .on(let call): pill("Hang up", .red, .white) { mac.tell(["endCall": call.name]) }
    case .two(let call): pill("Hang up \(call.name)", .red, .white) { mac.tell(["endCall": call.name]) }
    case .idle:
      if claudes.count > 1 {
        Menu {
          ForEach(claudes, id: \.self) { name in Button("Call \(name)") { start(name) } }
        } label: {
          label("Call", .green, .black)
        }
      } else if let name = claudes.first {
        pill("Call", .green, .black) { start(name) }
      }
    }
  }
  private func pill(_ text: String, _ color: Color, _ ink: Color, _ go: @escaping () -> Void) -> some View {
    Button(action: go) { label(text, color, ink) }.buttonStyle(.plain).sensoryFeedback(.impact, trigger: text)
  }
  private func label(_ text: String, _ color: Color, _ ink: Color) -> some View {
    Text(text)
      .font(.subheadline.weight(.bold))
      .lineLimit(1)
      .padding(.horizontal, 16)
      .frame(minHeight: 36)
      .foregroundStyle(ink)
      .background(color, in: Capsule())
      .contentShape(Capsule())
  }

  private func read() {
    guard let call = mac.state.call else { return }
    if call.id != mac.state.shown { mac.tell(["view": "\(call.id)"]) }
    screen = .transcript
  }
  private func start(_ name: String) {
    asked = name
    mac.tell(["startCall": name])
    Task {
      try? await Task.sleep(for: .seconds(15))
      if asked == name { asked = "" }
    }
  }
}
