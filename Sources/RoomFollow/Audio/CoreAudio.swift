import CoreAudio
import Foundation

/// Something that went wrong, in words the window can show.
struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

/// Core Audio's questions and answers, without the pointers.
enum CA {
  static let system = AudioObjectID(kAudioObjectSystemObject)
  static let output = kAudioObjectPropertyScopeOutput
  static let input = kAudioObjectPropertyScopeInput

  static func address(
    _ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    element: UInt32 = kAudioObjectPropertyElementMain
  ) -> AudioObjectPropertyAddress {
    .init(mSelector: what, mScope: scope, mElement: element)
  }

  static func number<T: BitwiseCopyable>(
    _ object: AudioObjectID, _ what: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, or fallback: T
  ) -> T {
    var a = address(what, scope)
    var value = fallback
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : fallback
  }

  static func list(
    _ object: AudioObjectID, _ what: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> [AudioObjectID] {
    var a = address(what, scope)
    var size = UInt32(0)
    guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return Array(ids.prefix(Int(size) / 4))
  }

  static func text(_ object: AudioObjectID, _ what: AudioObjectPropertySelector) -> String {
    var a = address(what)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<CFString?>.size)
    guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return "" }
    return value?.takeRetainedValue() as String? ?? ""
  }

  static func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw Problem("\(what) failed (\(status))") }
  }

  /// How often macOS's sound system has started again, after a crash for example. Whatever played or listened before that
  /// has stopped, without a word.
  nonisolated(unsafe) private(set) static var restarts = 0

  nonisolated(unsafe) private static var onChange: () -> Void = {}
  /// Calls back on the main thread whenever a device comes, goes, or is chosen in macOS.
  static func onDevicesChanged(_ changed: @escaping () -> Void) {
    onChange = changed
    listen()
  }
  private static func listen() {
    for what in [
      kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
      kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyServiceRestarted,
    ] {
      var a = address(what)
      AudioObjectRemovePropertyListener(system, &a, heard, nil)
      AudioObjectAddPropertyListener(system, &a, heard, nil)
    }
  }
  private static let heard: AudioObjectPropertyListenerProc = { _, count, what, _ in
    let isNewStart = (0..<Int(count)).contains { what[$0].mSelector == kAudioHardwarePropertyServiceRestarted }
    DispatchQueue.main.async {
      if isNewStart {
        CA.restarts += 1
        CA.listen()  // it may have forgotten who wants to know
      }
      CA.onChange()
    }
    return noErr
  }
}
