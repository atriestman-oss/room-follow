import CoreGraphics
import Foundation
import IOKit

enum Screen {
  /// Then macOS hides every window from other apps, and nobody can press Claude's buttons.
  static var isLocked: Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
  }

  /// A MacBook's own microphone hears nothing then.
  static var isLidClosed: Bool {
    let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    defer { IOObjectRelease(power) }
    let isClosed = IORegistryEntryCreateCFProperty(power, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
    return isClosed?.takeRetainedValue() as? Bool == true
  }

  @MainActor private static var awake: NSObjectProtocol?
  /// Holds off the screen saver, and the lock that comes with it, the way a video call does.
  @MainActor static func stayOn(_ on: Bool) {
    if on, awake == nil {
      awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "On a call with Claude")
    } else if !on, let activity = awake {
      ProcessInfo.processInfo.endActivity(activity)
      awake = nil
    }
  }
}
