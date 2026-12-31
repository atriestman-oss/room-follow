import AVKit
import SwiftUI

/// Everything that is set once and then left alone.
struct Controls: View {
  let mac: Mac
  @State private var asksToForget = false
  @State private var asksForName = false
  @State private var friend = ""

  private func toggle(_ key: String, _ value: Bool) -> Binding<Bool> {
    Binding(get: { value }, set: { mac.tell(key, $0) })
  }

  var body: some View {
    NavigationStack {
      Form {
        answers
        calls
        voices
        microphone
        rooms
        Section { Button("Disconnect this iPhone", role: .destructive) { asksToForget = true } }
      }
      .scrollContentBackground(.hidden)
      .background(Color.ground)
      .navigationTitle("Controls")
      .disabled(mac.phase != .connected)
      .confirmationDialog(
        "Disconnect from your Mac? You\u{2019}ll need to scan the code again.", isPresented: $asksToForget,
        titleVisibility: .visible
      ) { Button("Disconnect", role: .destructive) { mac.forget() } }
      .alert("Who is it?", isPresented: $asksForName) {
        TextField("Name", text: $friend)
        Button("Start") { mac.tell(["learnVoice": "1", "name": friend]) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The transcript shows this name. When you tap Start, only your friend should talk for 10 seconds.")
      }
    }
  }

  private var answers: some View {
    Section("Who Claude answers") {
      Picker("Who Claude answers", selection: toggle("onlyMe", mac.state.onlyMe)) {
        Text("Everyone").tag(false)
        Text("Only me").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      Toggle("Only after it hears \u{201C}Claude\u{201D}", isOn: toggle("byName", mac.state.byName))
    }
  }

  private var calls: some View {
    let s = mac.state
    return Section {
      Toggle("Send what I say right away", isOn: toggle("sendNow", s.sendNow))
      Toggle("One call at a time", isOn: toggle("oneCall", s.oneCall))
      if let stays = s.staysUnlocked { Toggle("Stay unlocked during calls", isOn: toggle("staysUnlocked", stays)) }
    } header: {
      Text("Calls")
    } footer: {
      Text(
        s.canPress
          ? "What you say goes in even while Claude is busy, without stopping it. Starting a call in one Claude hangs up the"
            + " other, so they can\u{2019}t hear each other. All this needs an unlocked Mac: while it\u{2019}s locked, macOS lets"
            + " no app press buttons."
          : "To use these, open Room Follow on your Mac and click Allow.")
    }
  }

  private var voices: some View {
    let s = mac.state, isLearning = s.learnVoice >= 0
    return Section {
      if isLearning {
        ProgressView(value: min(1, s.learnVoice)) {
          Text(s.learningFriend ? "Only your friend talks now" : "Keep talking, just you")
        }
      }
      Button(s.knowsMe ? "Learn my voice again" : "Learn my voice") { mac.tell(["learnVoice": "0"]) }
        .disabled(isLearning || !s.on)
      Button("Learn a friend\u{2019}s voice") {
        friend = ""
        asksForName = true
      }
      .disabled(isLearning || !s.on || !s.knowsMe)
      if s.friends > 0 {
        LabeledContent(
          "Knows", value: s.friendNames.isEmpty ? "\(s.friends)" : s.friendNames.formatted(.list(type: .and)))
        Button("Forget friends\u{2019} voices", role: .destructive) { mac.tell(["forgetFriends": "1"]) }
        if let introduces = s.introduces {
          Toggle("Tell Claude when a friend has talked", isOn: toggle("introduces", introduces))
        }
      }
    } header: {
      Text("Voices")
    } footer: {
      Text(
        "It can tell Claude \u{201C}That was Sam\u{201D} after a friend has talked. Nobody in the room hears that.")
    }
  }

  private var microphone: some View {
    let s = mac.state
    return Section {
      Picker("Use", selection: Binding(get: { s.mic }, set: { mac.tell(["mic": $0]) })) {
        ForEach(s.mics) { Text($0.name).tag($0.id) }
      }
      .pickerStyle(.navigationLink)
      if !s.micName.isEmpty { LabeledContent("Listening with", value: s.micName) }
      if !s.micProblem.isEmpty { Text(s.micProblem).foregroundStyle(.orange) }
      if let removes = s.removesEcho {
        Toggle("Keep Claude from hearing itself", isOn: toggle("removesEcho", removes))
      }
    } header: {
      Text("Microphone")
    } footer: {
      Text(
        "This iPhone listens only while this app is open, and during a call until two minutes after it, so it can take over when"
          + " you change rooms. Your Mac only gets sound while it says \u{201C}Listening with iPhone\u{201D}.")
    }
  }

  private var rooms: some View {
    let s = mac.state
    return Section {
      LabeledContent("This iPhone plays through") {
        HStack {
          Text(mac.speaker)
          SpeakerPicker().frame(width: 32, height: 32)
        }
      }
      Toggle("Move all sound, not just Claude", isOn: toggle("allSound", s.allSound))
      Toggle("Switch rooms by itself, from my Watch", isOn: toggle("auto", s.auto)).disabled(!s.taught)
      Button(s.taught ? "Teach the rooms again" : "Teach it my two rooms") { mac.tell(["teach": "1"]) }
        .disabled(!s.on || !s.learnRoom.isEmpty)
      if !s.learnRoom.isEmpty {
        Text("Walk around the \(s.learnRoom) for \(s.countdown) seconds").foregroundStyle(Color.claude)
      }
    } header: {
      Text("Rooms")
    } footer: {
      Text(
        "If a Bluetooth speaker is too far from your Mac, connect this iPhone to it instead. Claude then comes over Wi-Fi, and"
          + " this iPhone passes it on.")
    }
  }
}

/// The system's own list of speakers.
private struct SpeakerPicker: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView()
    view.tintColor = UIColor(.claude)
    view.activeTintColor = UIColor(.claude)
    return view
  }
  func updateUIView(_: AVRoutePickerView, context: Context) {}
}
