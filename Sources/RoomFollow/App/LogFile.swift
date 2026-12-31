import Foundation

/// ~/Library/Logs/Room Follow.log says what the app did and when, for finding out what went wrong. It never holds sound
/// or anything that was said.
enum LogFile {
  static let url =
    Hooks.logFolder.map { URL(fileURLWithPath: $0 + "/room-follow.log") }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Room Follow.log")
  /// Tools don't write to it.
  nonisolated(unsafe) static var isOn = false
  private static let limit: UInt64 = 2_000_000

  static func add(_ what: String) {
    guard isOn else { return }
    let line = Data("\(Date().formatted(.iso8601)) \(what)\n".utf8)
    guard let file = try? FileHandle(forWritingTo: url) else {
      try? line.write(to: url)
      return
    }
    if (try? file.seekToEnd()) ?? 0 > limit { try? file.truncate(atOffset: 0) }
    file.write(line)
    try? file.close()
  }
}
