import Foundation

/// What Claude adds to its own log file from now on. All Claude apps write to the same one, and start a new one when
/// it is full. The log says what happened in which chat, never what was said.
final class ClaudeLog {
  private let folder: String
  private var file: FileHandle?, number: UInt64 = 0, half = Data()

  init(_ folder: String = Hooks.logFolder ?? NSHomeDirectory() + "/Library/Logs/Claude") { self.folder = folder }

  /// The end of the log so far, to know which chat each app shows.
  func start() -> [Substring] {
    half = Data()
    var lines = [Substring]()
    for name in ["main1.log", "main.log"] {
      guard let file = FileHandle(forReadingAtPath: "\(folder)/\(name)") else { continue }
      let end = (try? file.seekToEnd()) ?? 0
      try? file.seek(toOffset: end > 3_000_000 ? end - 3_000_000 : 0)
      let isLast = name == "main.log"
      lines += split((try? file.readToEnd()) ?? Data(), isLast: isLast)
      if isLast {
        self.file = file
        number = Self.identity("\(folder)/\(name)")?.number ?? 0
      } else {
        try? file.close()
      }
    }
    return lines
  }

  /// What was added since the last time.
  func news() -> [Substring] {
    let path = folder + "/main.log"
    guard let now = Self.identity(path) else { return [] }
    if file == nil || now.number != number || now.size < (try? file!.offset()) ?? 0 {
      try? file?.close()
      file = FileHandle(forReadingAtPath: path)
      number = now.number
      half = Data()
    }
    guard let file, now.size > (try? file.offset()) ?? 0, let data = try? file.readToEnd() else { return [] }
    return split(data, isLast: true)
  }

  private static func identity(_ path: String) -> (number: UInt64, size: UInt64)? {
    var s = stat()
    return stat(path, &s) == 0 ? (UInt64(s.st_ino), UInt64(s.st_size)) : nil
  }
  /// The lines that matter here. One that is still being written waits for its end.
  private func split(_ data: Data, isLast: Bool) -> [Substring] {
    let all = (isLast ? half : Data()) + data
    guard let end = all.lastIndex(of: UInt8(ascii: "\n")) else {
      if isLast { half = all }
      return []
    }
    if isLast { half = Data(all[all.index(after: end)...]) }
    return String(decoding: all[all.startIndex...end], as: UTF8.self).split(separator: "\n").filter {
      $0.contains("local_") || $0.contains("ermission re")
    }
  }

  // MARK: Whose chat is it?

  private static var owners: [String: String] = [:]

  /// Each Claude app keeps a note of its own chats. Which app a line is about can only be told from there.
  static func owner(of chat: String) -> String? {
    if let known = owners[chat] { return known }
    if let standIns = Hooks.owners {
      return standIns.split(separator: ",").map { $0.split(separator: "=") }.first { $0[0] == chat }
        .map { String($0[1]) }
    }
    let files = FileManager.default, support = NSHomeDirectory() + "/Library/Application Support"
    func inside(_ folder: String) -> [String] {
      ((try? files.contentsOfDirectory(atPath: folder)) ?? []).map { "\(folder)/\($0)" }
    }
    for app in inside(support) {
      let folder = (app as NSString).lastPathComponent
      guard folder == "Claude" || folder.hasPrefix("Claude-") else { continue }
      let notes = inside(app + "/claude-code-sessions").flatMap(inside)
      guard notes.contains(where: { files.fileExists(atPath: "\($0)/\(chat).json") }) else { continue }
      owners[chat] = ClaudeApps.name(folder: folder)
      return owners[chat]
    }
    return nil
  }
}
