import AppKit
import CEngine

extension Model {
  var isMain: Bool { target == Tile.mainRoom }
  var here: Tile? { tiles.first { $0.id == target } }
  /// A short Wi-Fi dropout should not move Claude to another room.
  var phoneHere: Bool { remote.connected || uptime() - remote.lastSeen < 8 }
  /// The iPhone is connected to the other room's speaker itself, and can play there for this Mac.
  var phoneCarries: Bool { phoneHere && otherRoom.speaker.isSameSpeaker(as: remote.speaker) }
  var mainSpeaker: Device? { Device.uid(speakers.main(mainRoom, besides: otherRoom)?.uid ?? "") }
  /// The other room's speaker, if it can be reached right now.
  var otherSpeaker: String {
    speakers.find(otherRoom.speaker)?.uid ?? (phoneCarries ? otherRoom.speaker.uid : "")
  }
  var inOtherRoom: Bool { !isMain && target == otherSpeaker }

  func nameOfPlace(_ id: String) -> String {
    tiles.first { $0.id == id }?.name ?? speakers.all.first { $0.uid == id }.map(Speakers.short) ?? "another speaker"
  }

  /// Starting out, Claude stays where the sound is now.
  var firstPlace: String {
    let normal = speakers.all.first { $0.uid == speakers.normal }
    return normal?.kind == .bluetooth ? speakers.normal : Tile.mainRoom
  }

  private func isThere(_ id: String) -> Bool {
    if id == Tile.iPhone { return phoneHere }
    return id == Tile.mainRoom || id == otherSpeaker || speakers.all.contains { $0.uid == id }
  }

  /// How the sound gets to a place: a speaker's ID, or `Tile.iPhone`. Empty if it can't.
  ///
  /// When the iPhone is connected to the other room's speaker, it always goes through the iPhone. Wi-Fi reaches much
  /// further than Bluetooth, and the iPhone is in the room with the speaker.
  private func way(to id: String) -> String {
    if id == otherSpeaker, phoneCarries { return Tile.iPhone }
    return isThere(id) ? id : ""
  }
  /// The second speaker: where Claude is, or, in the main room, the one that stays ready.
  private var second: String {
    guard isMain else { return way(to: target) }
    return way(to: !lastOther.isEmpty && isThere(lastOther) ? lastOther : otherSpeaker)
  }
  /// Claude's voice comes to the iPhone right now.
  var playsOnPhone: Bool { on && !isMain && second == Tile.iPhone }

  // MARK: Going somewhere

  /// A tap on a tile.
  func choose(_ id: String) {
    stay()
    guard let tile = tiles.first(where: { $0.id == id }) else { return }
    LogFile.add("tap: \(tile.name)\(tile.away ? ", not connected" : "")")
    if tile.away { return connect(tile) }
    adopt(id)
    picker.clicked()
    go(id, isNewRoom: true)
  }

  /// The first speaker somebody taps is their other room. Headphones aren't a room.
  private func adopt(_ id: String) {
    guard otherRoom.speaker.isEmpty, let s = speakers.all.first(where: { $0.uid == id }),
      !["headphones", "airpodspro"].contains(Speakers.icon(s.name))
    else { return }
    otherRoom.speaker = Choice(uid: s.uid, name: s.name)
  }

  /// `isNewRoom`: they are there now. The microphone they have picked was for the room they left.
  func go(_ id: String, isNewRoom: Bool = false) {
    guard !id.isEmpty else { return }
    awaited = nil
    connecting = ""
    problem = ""
    guard id != target else { return }
    target = id
    picker.forget()
    if !isMain { lastOther = id }
    if on, router.signature != signature { restart() } else { place() }
    if isNewRoom, !picked.isEmpty { picked = Choice() } else { applyMicrophone() }
    showVolume()
    if on { LogFile.add("now in: \(nameOfPlace(id))") }
  }
  /// Fades to where Claude should be. Both speakers play already, so this is instant.
  private func place() {
    if let e = router.engine { rf_set_position(e, isMain ? 0 : 1) }
    applyPhoneVolume()
    updateEcho()
  }

  /// Connects a Bluetooth speaker, and moves there as soon as it is ready. Claude keeps talking where it is until then.
  func connect(_ tile: Tile) {
    guard connecting != tile.id else { return }
    let t = uptime()
    connecting = tile.id
    awaited = (tile.id, t + 20)
    problem = ""
    BluetoothSpeaker.connect(uid: tile.id) { [weak self] ok in
      MainActor.assumeIsolated {
        LogFile.add("\(tile.name) \(ok ? "answered" : "didn't answer") after \(Self.short(uptime() - t)) s")
        if !ok, self?.connecting == tile.id { self?.gaveUp() }
      }
    }
  }
  private func gaveUp() {
    let name = tiles.first { $0.id == connecting }?.name ?? "that speaker"
    connecting = ""
    awaited = nil
    problem = "Couldn\u{2019}t reach \(name). Is it switched on, and not connected to something else?"
  }
  nonisolated static func short(_ x: Double) -> String { String(format: "%.1f", x) }

  // MARK: What is there

  /// Right after a device comes, goes or is chosen in macOS, and every 2 seconds.
  func refresh() {
    cable = .blackHole
    speakers = .now
    followPickedSpeaker()
    let t = uptime()
    if target == mainSpeaker?.uid { target = Tile.mainRoom }  // it had to step in
    if target == Tile.iPhone, phoneCarries { target = otherSpeaker }  // now they are the same place
    let tiles = speakers.tiles(
      main: mainRoom, other: otherRoom, phone: phoneHere, carries: phoneCarries, using: target)
    if tiles != self.tiles { self.tiles = tiles }
    listMicrophones()
    followPickedMicrophone()

    let missing = !mainRoom.speaker.isEmpty && speakers.find(mainRoom.speaker) == nil
    let remark =
      missing && isMain
      ? "\(mainRoom.speaker.name) isn\u{2019}t connected, so Claude uses the \(tiles.first?.name ?? "Mac")."
      : weakSignal.isEmpty ? "" : tip(weakSignal)
    if remark != self.remark { self.remark = remark }

    if let a = awaited {
      if isThere(a.id) {
        LogFile.add("\(tiles.first { $0.id == a.id }?.name ?? "speaker") is back")
        let isTheirs = connecting == a.id  // otherwise, Claude only goes back to where it was
        if isTheirs { picker.clicked() }
        go(a.id, isNewRoom: isTheirs)
      } else if t > a.until {
        if connecting == a.id { gaveUp() }
        awaited = nil
      }
    }
    if on, router.signature != signature { restart() }
    if on { applyMicrophone() }
  }

  /// Somebody has set it up differently.
  func changed(_ room: Room, from old: Room) {
    guard live else { return }
    keep(json: "mainRoom", mainRoom)
    keep(json: "otherRoom", otherRoom)
    if room.microphone != old.microphone { picker.clicked() }
    refresh()
  }
  /// For pictures: these rooms, with the speakers in `speakers`.
  func show(main: Room, other: Room) {
    mainRoom = main
    otherRoom = other
    tiles = speakers.tiles(main: main, other: other, phone: true)
    remark = ""
  }

  /// The iPhone came, went, or was connected to another speaker.
  func phoneChanged() {
    phoneConnected = remote.connected
    refresh()
  }

  // MARK: A weak signal

  /// Once a minute while Claude talks through a Bluetooth speaker of this Mac. A weak signal is why it sounds choppy,
  /// and nothing on this Mac's side helps then.
  func checkSignal() {
    guard on, !isMain, second == target, let address = Choice.bluetoothAddress(target) else {
      return weakSignal = ""
    }
    let name = here?.name ?? "", place = target
    Tracker.inBackground { found in
      guard let signal = found.first(where: { $0.address == address })?.signal else { return }
      LogFile.add("Bluetooth signal in \(name): \(Int(signal)) dBm")
      MainActor.assumeIsolated { self.weakSignal = signal < -62 && self.target == place ? name : "" }
    }
  }
  private func tip(_ room: String) -> String {
    "Bluetooth barely reaches \(room), so Claude may sound choppy there. Connect your iPhone to that speaker instead, and the"
      + " sound takes the Wi-Fi."
  }

  // MARK: The sound itself

  private var signature: String {
    target == Tile.elsewhere ? "" : Router.signature(everything: everything, main: mainSpeaker, other: second)
  }

  func restart() {
    guard live, on else { return }
    guard target != Tile.elsewhere else {
      router.stop()
      levels.claude = 0
      return
    }
    restarts += 1
    if !isThere(target) { lostSpeaker() }
    do {
      try router.start(everything: everything, main: mainSpeaker, other: second) { [weak self] engine in
        self?.remote.startSpeaker(engine)
      }
      if awaited == nil { problem = "" }
      guard let e = router.engine else { return }
      rf_set_paused(e, paused)
      rf_set_music(e, everything)
      rf_set_position(e, isMain ? 0 : 1)
      applyMainVolume()
      applyPhoneVolume()
      updateEcho()
    } catch { problem = error.localizedDescription }
  }

  /// A speaker that disconnects must not take Claude's voice with it. Claude moves to the main room, and back by itself
  /// if the speaker returns soon.
  private func lostSpeaker() {
    let id = target, t = uptime()
    let name = id == Tile.iPhone ? "The iPhone" : nameOfPlace(id)
    LogFile.add("lost: \(name)")
    target = Tile.mainRoom
    guard connecting.isEmpty else { return }  // somebody has already sent Claude somewhere else
    awaited = (id, t + 120)
    problem = "\(name) disconnected. Claude goes back there as soon as it is connected again."
    guard !SoundMenu.isOpen else { return }  // somebody has just disconnected it
    for wait in [3.0, 20] {
      DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
        // Never take it away from an iPhone. Only the app can say whether that has it.
        guard let self, awaited?.id == id, connecting.isEmpty, remote.connected,
          !remote.speaker.isSameSpeaker(as: Choice(uid: id))
        else { return }
        BluetoothSpeaker.connect(uid: id) { _ in }
      }
    }
  }

  // MARK: Volume

  func showVolume() {
    guard NSEvent.pressedMouseButtons == 0 else { return }  // somebody is dragging the slider
    let now =
      playsOnPhone || target == Tile.iPhone
      ? phoneVolume
      : isMain ? mainSpeaker?.volume.map(Double.init) ?? mainVolume : Device.uid(target)?.volume.map(Double.init)
    if now != volume { volume = now }
  }
  func setVolume(_ v: Double) {
    volume = v
    guard live else { return }
    if playsOnPhone || target == Tile.iPhone {
      phoneVolume = v
      applyPhoneVolume()
    } else if let speaker = isMain ? mainSpeaker : Device.uid(target), speaker.volume != nil {
      speaker.volume = Float(v)
    } else if isMain {
      mainVolume = v
      applyMainVolume()
    }
  }
  private func applyPhoneVolume() {
    remote.volume = playsOnPhone ? Float(phoneVolume * phoneVolume) : nil
  }
  private func applyMainVolume() {
    guard let e = router.engine else { return }
    rf_set_main_volume(e, mainSpeaker?.volume == nil ? Float(mainVolume * mainVolume) : 1)
  }
}
