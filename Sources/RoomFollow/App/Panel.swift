import SwiftUI

/// The whole app in one panel. The window and the menu bar show the same one.
struct Panel: View {
  @ObservedObject var m: Model
  @State private var showsCode = false
  @State private var showsRooms = false
  @State private var asksName = false
  @State private var friend = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      rooms
      calls
      if !m.problem.isEmpty { Warning(text: m.problem) }
      Divider()
      voice
      Divider()
      footer
    }.padding(20).frame(width: 460)
  }

  // MARK: Rooms

  @ViewBuilder private var rooms: some View {
    Toggle(isOn: $m.on) {
      Text(m.on ? "Claude talks here" : "Room Follow is off")
        .font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
    }.toggleStyle(.switch).accessibilityLabel("Room Follow")
    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
      ForEach(m.tiles) { TileButton(m: m, tile: $0) }
    }
    if !m.remark.isEmpty {
      Text(m.remark).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    if let notice = m.roomNotice { Note(m: m, notice: notice) }
    Button {
      m.paused.toggle()
    } label: {
      Label(m.paused ? "Resume Claude" : "Pause Claude", systemImage: m.paused ? "play.fill" : "pause.fill")
        .frame(maxWidth: .infinity).padding(.vertical, 4)
    }.disabled(!m.on).tint(m.paused ? .orange : nil).buttonStyle(.bordered).controlSize(.large)
    if let volume = m.volume {
      Row(name: "Volume") {
        Slider(value: Binding(get: { volume }, set: { m.setVolume($0) }), in: 0...1) { Text("Volume") }
          .labelsHidden()
        Reading(text: "\(Int(volume * 100))")
      }
    }
    if !m.teaching.isEmpty {
      Text(
        m.countdown > 10
          ? "Go to the \(m.teaching) now. Measuring starts in \(m.countdown - 10) seconds."
          : "Walk around the \(m.teaching) for \(m.countdown) seconds"
      ).font(.callout.weight(.medium))
    }
  }

  // MARK: Calls

  @ViewBuilder private var calls: some View {
    if !m.callNote.isEmpty { Warning(text: m.callNote) }
    if !m.canPress {
      if !m.claudes.isEmpty {
        Button("Start and hang up calls from here\u{2026}") { ClaudeButton.ask() }
          .buttonStyle(.link)
          .help(
            "macOS asks for your OK once. Room Follow then uses Claude\u{2019}s own buttons for you, for calls, sending and choosing the microphone."
          )
      }
    } else if m.onCall.isEmpty {
      HStack {
        ForEach(m.claudes, id: \.self) { name in
          Button {
            m.press(.start, name)
          } label: {
            Label("Call \(m.names.title(name))", systemImage: "phone.fill").frame(maxWidth: .infinity)
          }
        }
      }.controlSize(.large)
    } else {
      ForEach(m.onCall, id: \.self) { name in
        Button {
          m.press(.end, name)
        } label: {
          Label("Hang up \(m.names.title(name))", systemImage: "phone.down.fill").frame(maxWidth: .infinity)
        }.tint(.red).controlSize(.large)
      }
    }
  }

  // MARK: Your voice

  @ViewBuilder private var voice: some View {
    HStack {
      Text("Your voice").font(.headline)
      Spacer()
      Text(m.who).font(.callout.weight(.semibold)).foregroundStyle(m.who == "You" ? Color.green : .orange)
      PitchText(levels: m.levels)
    }
    ForEach(m.voiceNotices) { Note(m: m, notice: $0) }
    Spectrum(levels: m.levels, live: m.hearing)
    if m.needsBlackHole {
      HStack(alignment: .firstTextBaseline) {
        Text(
          "To pass your voice on to Claude, Room Follow needs BlackHole 2ch, a free virtual cable. Moving Claude\u{2019}s voice works without it."
        ).font(.callout).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Link("Get BlackHole\u{2026}", destination: URL(string: "https://existential.audio/blackhole/")!)
      }
    } else if !m.micProblem.isEmpty {
      Warning(text: m.micProblem)
    } else {
      Text(m.on ? m.status : "Turn it on to see your voice").font(.callout).foregroundStyle(.secondary)
    }
    Row(name: "Mic sensitivity") {
      Slider(value: $m.gain, in: -12...24) { Text("Mic sensitivity") }.labelsHidden()
      Reading(text: m.gain >= 0 ? "+\(Int(m.gain))" : "\(Int(m.gain))")
    }
    Row(name: "Noise gate") {
      VStack(spacing: 2) {
        GateMeter(levels: m.levels, gate: m.gate)
        Slider(value: $m.gate, in: Model.gateOff ... -10) { Text("Noise gate") }.labelsHidden()
      }
      Reading(text: m.gate <= Model.gateOff ? "Off" : "\(Int(m.gate))")
    }.help("Claude only hears sound that passes the line and sounds like a voice")
    Row(name: "Microphone") {
      Picker(
        "Microphone",
        selection: Binding(get: { m.chosenMicrophone }, set: { m.choose(microphone: $0) })
      ) {
        Text("Follows the room").tag(Model.followsRoom)
        if m.phoneConnected { Text("iPhone, through its app").tag(Tile.iPhone) }
        ForEach(m.microphones) { Text($0.name).tag($0.id) }
        if let missing = m.missingMicrophone { Text(missing.name).tag(missing.id) }
      }.labelsHidden()
    }
    Row(name: "Claude answers") {
      Picker("Claude answers", selection: $m.onlyMe) {
        Text("Everyone").tag(false)
        Text("Only me").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
    }.disabled(!VoiceID.available)
    Toggle("Only after it hears \u{201C}Claude\u{201D}", isOn: $m.byName)
    if let progress = m.voiceLearning {
      ProgressView(value: progress) {
        Text(m.learningFriend.map { "Learning \($0)\u{2019}s voice" } ?? "Learning your voice").font(.callout)
      }
    }
  }

  // MARK: Everything else

  private var footer: some View {
    HStack {
      Button("Connect iPhone") { showsCode.toggle() }.popover(isPresented: $showsCode) { code }
      Button("Rooms\u{2026}") { showsRooms.toggle() }.popover(isPresented: $showsRooms) { RoomsForm(m: m) }
      Spacer()
      if VoiceID.available, !m.knowsMe {
        Button("Learn my voice") { m.learnVoice() }.disabled(m.voiceLearning != nil)
      }
      menu
    }
    .alert("Whose voice is it?", isPresented: $asksName) {
      TextField("Name", text: $friend)
      Button("Start") { m.learnVoice(friend: m.freshName(friend)) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Then only your friend talks, for 10 seconds.")
    }
  }
  private var code: some View {
    VStack(spacing: 10) {
      if let image = qrCode(m.remote.link) {
        Image(nsImage: image).interpolation(.none).resizable().frame(width: 190, height: 190)
      }
      Text("Scan with your iPhone camera to\nconnect the Room Follow app.").font(.callout)
        .multilineTextAlignment(.center)
    }.padding(18)
  }
  private var menu: some View {
    Menu("More") {
      if VoiceID.available, m.knowsMe {
        Button("Learn my voice again") { m.learnVoice() }.disabled(m.voiceLearning != nil)
        Button("Learn a friend\u{2019}s voice\u{2026}") {
          friend = ""
          asksName = true
        }.disabled(m.voiceLearning != nil)
        if !m.friends.isEmpty {
          Button("Forget \(m.friends.formatted())") { m.forgetFriends() }
          Toggle("Tell Claude when a friend has talked", isOn: $m.introduces)
        }
        Divider()
      }
      Toggle("Send what I say right away, even when Claude is busy", isOn: $m.sendNow)
      Toggle("One call at a time", isOn: $m.oneCall)
      Toggle("Stay unlocked during calls", isOn: $m.staysUnlocked)
      Toggle("Take Claude\u{2019}s own voice out of the microphone", isOn: $m.removesEcho)
      Toggle("Move all sound, not just Claude", isOn: $m.everything)
      Divider()
      Toggle("Switch rooms by itself, from my Watch", isOn: $m.follow).disabled(!m.taught)
      Button(m.taught ? "Teach the rooms again" : "Teach it my two rooms") { m.teach() }
        .disabled(!m.teaching.isEmpty)
      Divider()
      Button("Disconnect all iPhones") { m.remote.forgetEveryone() }
      Button("Quit Room Follow") { NSApp.terminate(nil) }
    }.fixedSize()
  }
}

/// Which speaker and microphone belong to which room.
struct RoomsForm: View {
  @ObservedObject var m: Model
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      room("Main room", $m.mainRoom, speaker: "This Mac\u{2019}s speaker", mic: "This Mac\u{2019}s microphone")
      Divider()
      room("Other room", $m.otherRoom, speaker: "None", mic: "iPhone")
      Text("Claude\u{2019}s sound keeps time with the main room\u{2019}s speaker, so pick one that is always there.")
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.padding(18).frame(width: 340)
  }
  private func room(_ title: String, _ room: Binding<Room>, speaker: String, mic: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      Row(name: "Name") { TextField("Name", text: room.name, prompt: Text("Same as the speaker")).labelsHidden() }
      choice("Speaker", room.speaker, automatic: speaker, m.speakers.all.map { Choice(uid: $0.uid, name: $0.name) })
      choice("Microphone", room.microphone, automatic: mic, m.microphones.map { Choice(uid: $0.id, name: $0.name) })
    }
  }
  /// The chosen one stays in the list while it isn't connected.
  private func choice(_ title: String, _ value: Binding<Choice>, automatic: String, _ all: [Choice]) -> some View {
    let now = value.wrappedValue
    let isGone = !now.isEmpty && !all.contains(now)
    return Row(name: title) {
      Picker(title, selection: value) {
        Text(automatic).tag(Choice())
        ForEach(all, id: \.self) { Text($0.name).tag($0) }
        if isGone { Text("\(now.name), not connected").tag(now) }
      }.labelsHidden()
    }
  }
}
