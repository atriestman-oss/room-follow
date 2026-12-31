import SwiftUI

/// Everything you and Claude say. It stays on the Mac, and is gone when Room Follow quits.
struct Transcript: View {
  let mac: Mac
  @State private var asksToClear = false

  var body: some View {
    let s = mac.state
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(s.lines) { line in
            VStack(alignment: .leading, spacing: 3) {
              Text(line.who).font(.footnote.weight(.semibold)).foregroundStyle(Color.voice(of: line.who))
              Text(line.text).font(.body).opacity(line.final ? 1 : 0.65).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .padding(18)
      }
      .defaultScrollAnchor(.bottom)
      .background(Color.ground)
      .overlay {
        if s.lines.isEmpty {
          ContentUnavailableView(
            "Nothing said yet", systemImage: "text.bubble",
            description: Text(
              "What you and Claude say shows up here. It stays on your Mac and clears when Room Follow quits."))
        }
      }
      .navigationTitle(s.reading.map { "\($0.name), \($0.time)" } ?? "Transcript")
      .navigationBarTitleDisplayMode(.inline)
      .toolbarTitleMenu {
        Picker("Call", selection: Binding(get: { s.shown }, set: { mac.tell(["view": "\($0)"]) })) {
          ForEach(s.calls.reversed()) { call in
            Text(call.live ? "\(call.name), \(call.time) (now)" : "\(call.name), \(call.time)").tag(call.id)
          }
        }
      }
      .safeAreaInset(edge: .top) {
        if let call = s.call, call.id != s.shown, s.shown != 0 {
          Button("Go to the call happening now") { mac.tell(["view": "\(call.id)"]) }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .padding(.top, 6)
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Clear", role: .destructive) { asksToClear = true }.disabled(s.lines.isEmpty)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          ShareLink(item: s.lines.map { "\($0.who): \($0.text)" }.joined(separator: "\n\n"))
            .disabled(s.lines.isEmpty)
          Button {
            mac.tell("pause", !s.paused)
          } label: {
            Label(s.paused ? "Resume" : "Pause", systemImage: s.paused ? "play.fill" : "pause.fill")
          }
          .disabled(!s.on)
        }
      }
      .confirmationDialog("Clear this call\u{2019}s transcript?", isPresented: $asksToClear, titleVisibility: .visible)
      {
        Button("Clear", role: .destructive) { mac.tell(["clear": "1"]) }
      }
    }
  }
}
