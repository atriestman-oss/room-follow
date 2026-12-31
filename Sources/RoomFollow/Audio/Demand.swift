/// Says when a microphone has to be open: only while somebody listens. An app that listens all day would keep macOS's
/// orange dot on, take the iPhone's microphone away from its owner, and make headphones sound like a phone.
struct Demand {
  /// What is true right now.
  struct Look {
    /// Claude listens, or this app itself has to, to learn a voice for example.
    var isNeeded = false
    /// macOS calls this app's microphone running: some app listens to it, or just plays into it.
    var isRunning = false
    /// This app plays into it, or has until a moment ago. Then `isRunning` says nothing.
    var isOurs = false
    /// Somebody looks at the meters, in the window or on the iPhone.
    var isWatched = false
  }
  enum Step: Equatable {
    case same, changed
    /// Find out whether any other app listens, and tell `answer`. Until then nothing opens or closes.
    case ask
  }
  private(set) var isHeard = false, isWatched = false
  /// Another app only plays into it. `isRunning` says nothing until that has stopped.
  private var isFooled = false
  private var isAsking = false, askAt = 0.0, watchedUntil = 0.0

  /// 20 times a second. Listening may stop for a moment in the middle of a call, so everything lasts 5 seconds longer.
  mutating func look(_ now: Look, at t: Double) -> Step {
    let before = (isHeard, isWatched)
    if !now.isOurs, !now.isRunning { isFooled = false }
    if now.isNeeded {
      isHeard = true
      isAsking = false
      askAt = t + 5
    }
    if now.isWatched {
      isWatched = true
      watchedUntil = t + 5
    }
    let isUnwatched = isWatched && t >= watchedUntil
    if isHeard, isUnwatched { isWatched = false }
    let isNews = now.isRunning && !now.isOurs && !isHeard && !isFooled
    if !isAsking, isNews || (isHeard || isFooled && !isWatched ? t >= askAt : isUnwatched) {
      isAsking = true
      return .ask
    }
    return before == (isHeard, isWatched) ? .same : .changed
  }
  mutating func answer(_ isListening: Bool, at t: Double) -> Step {
    guard isAsking else { return .same }  // Claude has started to listen in the meantime
    isAsking = false
    askAt = t + (isListening || isFooled ? 10 : 0.5)  // the first no may have come too early
    let before = (isHeard, isWatched)
    isHeard = isListening
    isFooled = !isListening
    if t >= watchedUntil { isWatched = false }
    return before == (isHeard, isWatched) ? .same : .changed
  }
}
