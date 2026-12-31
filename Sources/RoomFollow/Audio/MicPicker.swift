/// Decides which microphone Claude should hear.
///
/// It knows nothing about devices: four times a second it is told what is true, and answers with what to do. That way
/// a test can play a whole evening in a moment.
struct MicPicker {
  struct Look {
    /// The microphones that fit where Claude is, best first.
    var fitting: [String] = []
    /// Somebody has chosen this one by hand.
    var chosen = ""
    /// The ones in Bluetooth headphones, and the iPhone's microphone in macOS. They take a few seconds to start, and
    /// somebody notices when they do.
    var shy: Set<String> = []
    /// The iPhone's microphone in macOS, if there is one.
    var iPhone = ""
    /// Somebody has muted it in macOS.
    var isMuted: (String) -> Bool = { _ in false }
    /// It is inside a MacBook that is closed, so it can't hear anything.
    var isCovered: (String) -> Bool = { _ in false }
    /// The one Claude hears now, and how it is doing.
    var current = "", pulse = Pulse()
    /// Sound is arriving from the iPhone app.
    var phoneSends = false
    /// What listening to the ones in `trying` has shown so far.
    var tryouts: [String: Tryout.Finding] = [:]
  }
  enum Step: Equatable { case stay, use(String), restart }

  /// Listen to these on the side, to find out whether they work.
  private(set) var trying: [String] = []
  /// Claude has heard somebody through this one, until they muted it.
  private(set) var muted = ""
  /// The iPhone app should send its microphone, or get ready to.
  var wantsPhone: Bool { phoneSince != nil }

  /// It has sent nothing since then.
  private var phoneSince: Double?
  /// The current one, and since when.
  private var used = (id: "", since: 0.0)
  /// Somebody wants the current one to be silent, until then at least.
  private var quietUntil = -Double.infinity
  /// When somebody clicked on a microphone or a room, if the best one for that isn't in use yet. Infinity: just now.
  private var click: Double?
  /// One that didn't work is left alone until then, and isn't the first guess any more.
  private var pauses: [String: Double] = [:], failures: [String: Int] = [:]

  /// The best one that really sends sound. All others have to show that first, on the side. So Claude never loses one
  /// that works to one that may not.
  mutating func next(_ now: Look, at t: Double) -> Step {
    let before = trying, hears = now.pulse.hears(at: t)
    if used.id != now.current { used = (now.current, t) }
    if used.id == now.fitting.first { click = nil }
    if click == .infinity {
      // That ends a mute. But what they want now gets a few seconds to start, before any other one steps in.
      if t - quietUntil < 1 { quietUntil = t + 8 }
      (muted, click) = ("", t)
    }
    if hears { (muted, quietUntil) = ("", -Double.infinity) }
    if hears, t - used.since > 120 { failures[used.id] = nil }
    if now.pulse.sendsNothing(at: t) {
      muted = isMuted(now) ? used.id : ""
      if used.id == muted || isWanted(used.id, now) { quietUntil = max(quietUntil, t) }
    }
    for (id, finding) in now.tryouts where finding == .fails { pause(id, now, at: t) }
    trying = []

    // Silence that somebody wants is as good as sound. If not even zeros arrive any more, it is stuck.
    let silence = min(now.pulse.silence(at: t), t - quietUntil), isThere = now.fitting.contains(used.id)
    // One that is gone can't start again. It stays open, because Claude takes nothing at all for a broken microphone.
    let isStuck = isThere && used.id != Tile.iPhone && silence > (now.shy.contains(used.id) ? 60 : 8)

    // Whoever mutes a microphone doesn't want to be heard through another one instead. Only a click changes that. And
    // one that has just gone may be back in a moment, after the Mac has slept for example.
    if click == nil, !used.id.isEmpty, isThere ? used.id == muted : t - quietUntil < 5 {
      phoneSince = nil
      return isStuck ? .restart : .stay
    }

    let isSilent = !used.id.isEmpty && silence > 1.5
    if isSilent, t >= pauses[used.id, default: 0] { pause(used.id, now, at: t) }

    // Better ones always get their chance. The others only when this one no longer sends anything.
    let place = now.fitting.firstIndex(of: used.id) ?? now.fitting.endIndex, isLost = silence > 0.5
    let others = now.fitting.enumerated().filter { $0.offset < place || $0.offset > place && isLost }
    let asksPhone = used.id == Tile.iPhone || others.contains { $0.element == Tile.iPhone }
    phoneSince = asksPhone ? now.phoneSends ? t : phoneSince ?? t : nil
    if used.id.isEmpty { return guess(now, at: t).map(Step.use) ?? .stay }

    for (offset, id) in others {
      let isBetter = offset < place, works = works(id, now)
      // As long as this one works, there is time to find out about an even better one.
      if works, isSilent || isBetter && trying.isEmpty { return .use(id) }
      if works || before.contains(id) || mayTry(id, trying.isEmpty && (isBetter || isSilent), now, at: t),
        id != Tile.iPhone, t >= pauses[id, default: 0]
      {
        trying.append(id)
      }
    }

    if isSilent, !isThere, let id = guess(now, at: t) { return .use(id) }
    // What was clicked doesn't work, and Claude hears them all the same. So from now on this one counts.
    if hears, trying.isEmpty, used.id == Tile.iPhone || !isPhoneComing(at: t) { click = nil }
    return isStuck ? .restart : .stay
  }

  /// Nothing comes out of the current one, and that is what somebody wants.
  func isQuiet(at t: Double) -> Bool { used.id == muted || t - quietUntil < 1 }

  /// The current one sends nothing but zeros, although it has worked before.
  private func isMuted(_ now: Look) -> Bool {
    let id = used.id, worked = now.pulse.worked(since: click ?? -.infinity)
    guard id == muted || worked > (now.shy.contains(id) ? 2 : 0.5) else { return false }
    // An iPhone also sends zeros while it is in somebody's hand, and a MacBook while it is closed.
    return now.isMuted(id) || !now.isCovered(id) && (id != now.iPhone || id == now.chosen)
  }
  /// Somebody wants this one even if nothing comes out of it: they have chosen it, or muted it in macOS.
  private func isWanted(_ id: String, _ now: Look) -> Bool {
    id == now.chosen && !now.isCovered(id) || id == now.fitting.first && now.isMuted(id)
  }

  private func works(_ id: String, _ now: Look) -> Bool {
    if id == Tile.iPhone { return now.phoneSends }
    return now.tryouts[id] == .works || now.tryouts[id] == .zeros && isWanted(id, now)
  }
  /// `isWorthIt`: somebody would rather have this one, or nothing else is left.
  private func mayTry(_ id: String, _ isWorthIt: Bool, _ now: Look, at t: Double) -> Bool {
    guard now.shy.contains(id) else { return true }
    // The iPhone's own app is better, so it gets a few seconds first.
    return isWorthIt && !(id == now.iPhone && isPhoneComing(at: t))
  }
  private func isPhoneComing(at t: Double) -> Bool { phoneSince.map { t - $0 < 6 } ?? false }

  /// Nothing is open yet, and somebody listens. So start with the best one that is likely to work at once.
  private func guess(_ now: Look, at t: Double) -> String? {
    // It was muted in the last call, too, or until a moment ago.
    if now.fitting.contains(muted) { return t >= pauses[muted, default: 0] ? muted : nil }
    if !muted.isEmpty, t - quietUntil < 5 { return nil }
    func doubts(_ id: String) -> [Double] {
      let isChosen = id == now.chosen, pause = max(0, pauses[id, default: 0] - t)
      if id == Tile.iPhone { return [pause, 1, 1] }
      return [pause, isChosen || failures[id] == nil ? 0 : 1, !isChosen && now.shy.contains(id) ? 1 : 0]
    }
    return now.fitting.min { doubts($0).lexicographicallyPrecedes(doubts($1)) }
  }

  /// It couldn't be started.
  mutating func failed(_ id: String, at t: Double) {
    if t >= pauses[id, default: 0] { failures[id, default: 0] += 1 }
    pauses[id] = t + (id == muted ? 1 : 10)  // nobody steps in for a muted one
  }
  /// Claude hears nobody for a while. The iPhone app sends nothing then, which doesn't mean that it is gone.
  mutating func wait(at t: Double) {
    trying = []
    if wantsPhone { phoneSince = t }
  }
  /// Nobody listens any more.
  mutating func rest() {
    trying = []
    phoneSince = nil
  }
  /// Claude is somewhere else, so every one gets a new chance.
  mutating func forget() {
    pauses = [:]
    failures = [:]
  }
  /// Somebody has clicked on a microphone or a room. That counts for more than a mute from before. Call this right before
  /// the change that makes everything the way they want it: if the current one is the best until then, the click is over.
  mutating func clicked() {
    click = .infinity
    forget()
  }

  /// Waking an iPhone through macOS shows on its screen, and headphones sound like a phone while their microphone is on.
  /// So those are tried less and less often.
  private mutating func pause(_ id: String, _ now: Look, at t: Double) {
    failures[id, default: 0] += 1
    let times = Double(failures[id]!)
    pauses[id] =
      t + (id == now.iPhone ? min(600, 60 * times) : now.shy.contains(id) ? min(600, 10 * times) : min(10, 2 * times))
  }
}
