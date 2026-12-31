import CEngine
import CoreAudio
import Foundation

/// Takes Claude's sound off the normal output and plays it in the right room.
///
/// If this app quits or crashes, macOS drops the capture by itself and sound goes back to normal.
final class Router {
  private var tap = AudioObjectID(0), clock = AudioObjectID(0), second = AudioObjectID(0)
  private var mainProc: AudioDeviceIOProcID?, secondProc: AudioDeviceIOProcID?
  private(set) var engine: OpaquePointer?
  /// A copy of the captured sound, for the transcript.
  private(set) var monitor: OpaquePointer?
  private(set) var rate = 44100.0
  /// Everything the running path was built from. When it no longer matches, build it again.
  private(set) var signature = ""
  var running: Bool { engine != nil }
  /// Called before the engine goes away, so that nobody uses it any more.
  var onStop: () -> Void = {}

  /// About 93 ms on their way to the other room, enough for when the Mac is busy.
  static let ringTarget: UInt32 = 4096
  /// Music studios play straight through their own hardware, and have to stay on time.
  private static let leaveAlone = ["com.apple.logic", "com.apple.garageband", "com.ableton", "com.avid"]

  /// The programs whose sound is captured, or, for `everything`, the ones that are left out.
  static func sources(everything: Bool) -> [AudioObjectID] {
    CA.list(CA.system, kAudioHardwarePropertyProcessObjectList).filter { process in
      let program = CA.text(process, kAudioProcessPropertyBundleID)
      guard everything else { return program.hasPrefix("com.anthropic.claude") }
      return leaveAlone.contains { program.hasPrefix($0) }
        || CA.number(process, kAudioProcessPropertyPID, or: pid_t(0)) == getpid()
    }.sorted()
  }

  /// `other` is the second speaker's UID, `Tile.iPhone`, or empty for none.
  static func signature(everything: Bool, main: Device?, other: String) -> String {
    let second = Device.uid(other)
    return [
      "\(CA.restarts)", "\(everything)", "\(sources(everything: everything))", "\(main?.id ?? 0)@\(main?.rate ?? 0)",
      other == Tile.iPhone ? other : "\(second?.id ?? 0)@\(second?.rate ?? 0)",
    ].joined(separator: "|")
  }

  /// `iPhone` gets the engine to pull the second speaker's sound from.
  func start(everything: Bool, main: Device?, other: String, iPhone: (OpaquePointer) -> Void) throws {
    stop()
    guard let main else { throw Problem("This Mac has no speaker right now") }
    let programs = Self.sources(everything: everything)
    if !everything && programs.isEmpty { throw Problem("Waiting for Claude to open") }
    do {
      try capture(programs, everything: everything, main: main)
      let speaker = Device.uid(other)
      let nominal = Device(id: clock).rate
      rate = nominal > 0 ? nominal : main.rate
      let otherRate = speaker?.rate ?? (other == Tile.iPhone ? 48000 : rate)
      guard let e = rf_create(rate, otherRate, Self.ringTarget) else { throw Problem("Out of memory") }
      engine = e
      monitor = rf_mic_create(rate)
      rf_enable_hold(e)
      rf_set_monitor(e, monitor)
      rf_set_alone(e, speaker == nil && other != Tile.iPhone)
      try CA.check(
        AudioDeviceCreateIOProcIDWithBlock(&mainProc, clock, nil) { _, input, _, output, _ in
          rf_main_abl(e, input, output)
        }, "Playing on \(main.name)")
      if let speaker {
        let later = Double(Self.ringTarget) / rate + speaker.delay - main.delay
        rf_set_align_frames(e, UInt32(max(0, later * rate)))
        second = speaker.id
        try CA.check(
          AudioDeviceCreateIOProcIDWithBlock(&secondProc, second, nil) { _, _, _, output, _ in
            rf_other_abl(e, output)
          }, "Playing on \(speaker.name)")
        try CA.check(AudioDeviceStart(second, secondProc), "Starting \(speaker.name)")
      }
      try CA.check(AudioDeviceStart(clock, mainProc), "Starting \(main.name)")
      if other == Tile.iPhone { iPhone(e) }
      signature = Self.signature(everything: everything, main: main, other: other)
    } catch {
      stop()
      throw error
    }
  }

  /// Mutes the programs' own output and hands their sound to a private device that runs on the main speaker's clock.
  private func capture(_ programs: [AudioObjectID], everything: Bool, main: Device) throws {
    let what =
      everything
      ? CATapDescription(stereoGlobalTapButExcludeProcesses: programs)
      : CATapDescription(stereoMixdownOfProcesses: programs)
    what.uuid = UUID()
    what.name = "Room Follow"
    what.isPrivate = true
    what.muteBehavior = .mutedWhenTapped
    try CA.check(AudioHardwareCreateProcessTap(what, &tap), "Capturing the sound")
    let device: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Room Follow",
      kAudioAggregateDeviceUIDKey: "roomfollow.\(what.uuid.uuidString)",
      kAudioAggregateDeviceMainSubDeviceKey: main.uid,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: main.uid]],
      kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapUIDKey: what.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
      ],
    ]
    try CA.check(AudioHardwareCreateAggregateDevice(device as CFDictionary, &clock), "Using \(main.name)")
  }

  func stop() {
    onStop()
    if let mainProc {
      AudioDeviceStop(clock, mainProc)
      AudioDeviceDestroyIOProcID(clock, mainProc)
    }
    if let secondProc {
      AudioDeviceStop(second, secondProc)
      AudioDeviceDestroyIOProcID(second, secondProc)
    }
    mainProc = nil
    secondProc = nil
    if clock != 0 { AudioHardwareDestroyAggregateDevice(clock) }
    if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    clock = 0
    tap = 0
    signature = ""
    guard let e = engine else { return }
    let m = monitor
    engine = nil
    monitor = nil
    // An audio thread may still be finishing its last few milliseconds.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      rf_destroy(e)
      rf_mic_destroy(m)
    }
  }
}
