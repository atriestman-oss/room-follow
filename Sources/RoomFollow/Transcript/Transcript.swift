import Foundation

struct Line: Identifiable, Equatable {
  let id: Int
  /// The call it belongs to, 0 if it was said outside of one.
  var call = 0
  var who: String, text: String, final: Bool
}
struct Call: Identifiable, Equatable {
  let id: Int
  let name: String, start: Date
  var live: Bool
}

/// The running conversation. Kept in memory only, and gone when the app quits.
@MainActor final class Transcript {
  let you = Listener(), claude = Listener()
  /// Who is talking into the microphone right now.
  var speaker: () -> String = { "You" }
  private(set) var lines: [Line] = [], calls: [Call] = []
  /// The call somebody chose to read, 0 to follow the newest one.
  var viewing = 0
  var shown: Int { viewing != 0 && calls.contains { $0.id == viewing } ? viewing : calls.last?.id ?? 0 }
  /// The lines that are still being spoken, for each side.
  private var open: [Side: Int] = [:]
  private var nextLine = 1
  enum Side { case microphone, claude }

  init() {
    you.onText = { [weak self] text, final in
      MainActor.assumeIsolated { self?.put(.microphone, self?.speaker() ?? "You", text, final) }
    }
    claude.onText = { [weak self] text, final in
      MainActor.assumeIsolated { self?.put(.claude, "Claude", text, final) }
    }
  }

  /// `names` is every Claude that is on a call, newest last. Each call gets its own transcript.
  func follow(_ names: [String]) {
    for i in calls.indices where calls[i].live && !names.contains(calls[i].name) { calls[i].live = false }
    for name in names where !calls.contains(where: { $0.live && $0.name == name }) {
      for id in open.values { if let i = lines.firstIndex(where: { $0.id == id }) { lines[i].final = true } }
      open = [:]
      viewing = 0
      calls.append(Call(id: (calls.last?.id ?? 0) + 1, name: name, start: Date(), live: true))
    }
    if calls.count > 20 {
      let gone = calls.removeFirst().id
      lines.removeAll { $0.call == gone }
    }
  }

  func put(_ side: Side, _ who: String, _ text: String, _ final: Bool) {
    if let id = open[side], let i = lines.firstIndex(where: { $0.id == id }) {
      if !text.isEmpty {
        lines[i] = Line(id: id, call: lines[i].call, who: who, text: text, final: final)
      } else if final {
        lines.remove(at: i)
      }
    } else if !text.isEmpty {
      lines.append(Line(id: nextLine, call: calls.last?.id ?? 0, who: who, text: text, final: final))
      open[side] = nextLine
      nextLine += 1
    }
    if final {
      let id = open.removeValue(forKey: side)
      if side == .microphone, isEcho(text) { lines.removeAll { $0.id == id } }
    }
    if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
  }
  /// Claude's own words, coming back in through the microphone.
  private func isEcho(_ text: String) -> Bool {
    func words(_ s: String) -> [String] {
      s.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
    }
    let heard = words(text)
    let said = Set(lines.suffix(8).filter { $0.who == "Claude" }.flatMap { words($0.text) })
    return heard.count >= 4 && Double(heard.filter(said.contains).count) > 0.8 * Double(heard.count)
  }

  /// Forgets the call that is shown.
  func clear() {
    let call = shown
    lines.removeAll { $0.call == call }
    open = [:]
    if calls.contains(where: { $0.id == call && !$0.live }) {
      calls.removeAll { $0.id == call }
      viewing = 0
    }
  }
  func stop() {
    you.stop()
    claude.stop()
    open = [:]
  }
}
