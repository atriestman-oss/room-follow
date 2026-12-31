import AppKit
import CoreAudio

/// This app in every other app's list of microphones. Claude is told once to use it, so the Mac's own microphone setting
/// can stay the way its owner likes it.
///
/// It is BlackHole under another name, and only there while this app is on. When it goes, even in the middle of a call,
/// Claude takes the Mac's microphone, as if somebody had unplugged a headset. When it is back, Claude's next call finds
/// it again.
enum OwnMicrophone {
  /// Logic Pro asks about every new device whether to use it, and whoever says yes has lost their audio interface. So
  /// the name says who this one is for.
  static let name = "Room Follow Mic for Claude"
  private static let uid = "room-follow-microphone"
  /// The device itself, while it is there.
  nonisolated(unsafe) private(set) static var device: Device?
  /// It has been there since then.
  nonisolated(unsafe) private(set) static var since = Double.infinity
  nonisolated(unsafe) private static var guardian: Process?
  /// Pictures and tests don't change what other apps see.
  private static var isReal: Bool { Settings.areReal && Hooks.program == nil }

  /// Any number of times, for as long as it should be there.
  static func add(_ cable: Device) {
    guard isReal else { return }
    if guardian?.isRunning != true { callGuardian() }
    let found = Device.uid(uid)
    if found == nil, device != nil, uptime() < since + 3 { return }  // macOS doesn't list a new one at once
    device = found
    guard device == nil else { return }
    let what: [String: Any] = [
      kAudioAggregateDeviceNameKey: name, kAudioAggregateDeviceUIDKey: uid,
      kAudioAggregateDeviceMainSubDeviceKey: cable.uid,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: cable.uid]],
    ]
    var id = AudioObjectID(0)
    let status = AudioHardwareCreateAggregateDevice(what as CFDictionary, &id)
    LogFile.add(status == noErr ? "added: \(name)" : "couldn't add a microphone (\(status))")
    guard status == noErr else { return }
    device = Device(id: id)
    since = uptime()
  }
  /// Any number of times, too.
  static func remove() {
    guard isReal else { return }
    device = nil
    since = .infinity
    guard let old = Device.uid(uid) else { return }
    let status = AudioHardwareDestroyAggregateDevice(old.id)
    LogFile.add(status == noErr ? "removed: \(name)" : "couldn't remove its microphone (\(status))")
  }

  /// What an app uses if it wants to hear a microphone. BlackHole itself is a cable that others use for their own things,
  /// a music program for example. That is no reason to open a microphone, unless it is the Mac's own choice.
  static func offered(_ cable: Device?) -> Device? { Device.normalInput == cable ? cable : device }

  /// Does any other app listen to `offered`? Looking at all of them takes a while, so the answer comes later.
  ///
  /// macOS names the cable for everybody who listens, no matter under which name they do. But it knows whether anybody uses
  /// a device under this one.
  static func ask(_ cable: Device, offered: Device, _ answer: @escaping @MainActor (Bool) -> Void) {
    DispatchQueue.global(qos: .utility).async {
      let isHeard =
        offered.isRunning
        && CA.list(CA.system, kAudioHardwarePropertyProcessObjectList).contains { program in
          CA.number(program, kAudioProcessPropertyIsRunningInput, or: UInt32(0)) != 0
            && CA.number(program, kAudioProcessPropertyPID, or: getpid()) != getpid()
            && CA.list(program, kAudioProcessPropertyDevices, CA.input).contains(cable.id)
        }
      DispatchQueue.main.async { MainActor.assumeIsolated { answer(isHeard) } }
    }
  }

  // MARK: After a crash

  /// macOS would leave the microphone in the list, and Claude would hear nothing. So a second copy of this program waits
  /// for the end of the first.
  static let guardianOption = "--clean-up-after"
  private static func callGuardian() {
    let copy = Process()
    copy.executableURL = Bundle.main.executableURL
    copy.arguments = [guardianOption, "\(getpid())"]
    try? copy.run()
    guardian = copy
  }
  /// What the second copy does.
  static func cleanUp(after app: pid_t) {
    signal(SIGTERM, SIG_IGN)  // whoever ends both of them by name means the app
    LogFile.isOn = true
    let events = kqueue()
    var event = kevent(
      ident: UInt(app), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: UInt32(NOTE_EXIT),
      data: 0, udata: nil)
    // If it has already ended, there is nothing to wait for.
    if kevent(events, &event, 1, nil, 0, nil) == 0 {
      while kevent(events, nil, 0, &event, 1, nil) < 0, errno == EINTR {}
    }
    // Somebody may have opened it again. Then the microphone is in good hands.
    if AppDelegate.otherCopy(not: app) == nil { remove() }
  }
}
