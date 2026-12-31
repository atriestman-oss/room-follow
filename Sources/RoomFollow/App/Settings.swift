import Foundation

// What is remembered between launches, in the app's own preferences.

enum Settings {
  /// False while drawing pictures: they start out fresh, and must not change what somebody has set up, here or in macOS.
  static var areReal = true
  fileprivate static var store: UserDefaults? { areReal ? .standard : nil }
}
func setting<T>(_ key: String, _ fallback: T) -> T { Settings.store?.object(forKey: key) as? T ?? fallback }
func setting<T: Decodable>(json key: String, _ fallback: T) -> T {
  Settings.store?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
}
func keep(_ key: String, _ value: Any?) { Settings.store?.set(value, forKey: key) }
func keep<T: Encodable>(json key: String, _ value: T) { keep(key, try? JSONEncoder().encode(value)) }

/// For the tests: environment variables that point the app at stand-ins, so that the real Claude is left alone.
enum Hooks {
  /// Watch only programs with this file name, never the real Claude apps.
  static let program = value("RF_WATCH")
  /// The folder with the stand-ins' log.
  static let logFolder = value("RF_LOG")
  /// Which stand-in a chat belongs to: "chat=Claude 1,chat=Claude 2".
  static let owners = value("RF_OWNER")
  /// The port the iPhone app connects to.
  static let port = value("RF_PORT").flatMap(UInt16.init)
  /// Which part of a test to run.
  static let part = value("RF_ONLY")

  private static func value(_ name: String) -> String? { ProcessInfo.processInfo.environment[name] }
}
