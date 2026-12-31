import CoreAudio

/// One of this Mac's audio devices: a speaker, a microphone, or both.
struct Device: Identifiable, Hashable {
  let id: AudioObjectID

  var name: String { CA.text(id, kAudioObjectPropertyName) }
  /// Stays the same between restarts, unlike `id`.
  var uid: String { CA.text(id, kAudioDevicePropertyDeviceUID) }
  var rate: Double { CA.number(id, kAudioDevicePropertyNominalSampleRate, or: Float64(0)) }
  var transport: UInt32 { CA.number(id, kAudioDevicePropertyTransportType, or: UInt32(0)) }

  var hasOutput: Bool { !CA.list(id, kAudioDevicePropertyStreams, CA.output).isEmpty }
  var hasInput: Bool { !CA.list(id, kAudioDevicePropertyStreams, CA.input).isEmpty }
  var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
  var isBluetooth: Bool {
    [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport)
  }
  var isScreen: Bool {
    [kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort].contains(transport)
  }
  /// Made of software, like BlackHole or this app's own devices: nobody can hear it.
  var isVirtual: Bool {
    [
      kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
      kAudioDeviceTransportTypeAutoAggregate,
    ].contains(transport)
  }

  /// The devices that somebody has put together into this one.
  private var parts: [AudioObjectID] { CA.list(id, kAudioAggregateDevicePropertyActiveSubDeviceList) }
  /// Some app plays into it or listens to it, this one included.
  var isRunning: Bool { CA.number(id, kAudioDevicePropertyDeviceIsRunningSomewhere, or: UInt32(0)) != 0 }
  /// Claude hears what is played here: BlackHole, or something with BlackHole in it, like this app's own microphone.
  var leadsToClaude: Bool { Device.blackHole.map { $0 == self || parts.contains($0.id) } ?? false }

  /// How long after it gets a sound you hear it, in seconds.
  var delay: Double {
    let frames =
      CA.number(id, kAudioDevicePropertyLatency, CA.output, or: UInt32(0))
      + CA.number(id, kAudioDevicePropertySafetyOffset, CA.output, or: UInt32(0))
      + CA.number(id, kAudioDevicePropertyBufferFrameSize, or: UInt32(512))
    return rate > 0 ? Double(frames) / rate : 0
  }

  /// The speaker's own volume, the same one macOS shows. nil if it has none.
  var volume: Float? {
    get {
      let muted = CA.number(id, kAudioDevicePropertyMute, CA.output, or: UInt32(0)) != 0
      for element in [UInt32(0), 1] {
        var a = CA.address(kAudioDevicePropertyVolumeScalar, CA.output, element: element)
        var value = Float32(0), size = UInt32(4)
        if AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr { return muted ? 0 : value }
      }
      return nil
    }
    nonmutating set {
      guard let value = newValue else { return }
      set(kAudioDevicePropertyMute, UInt32(0), [0])
      set(kAudioDevicePropertyVolumeScalar, Float32(value), [0, 1, 2])
    }
  }
  /// Element 0 is the whole device, 1 and 2 are left and right.
  private func set<T: BitwiseCopyable>(
    _ what: AudioObjectPropertySelector, _ value: T, _ elements: [UInt32], _ scope: AudioObjectPropertyScope = CA.output
  ) {
    guard Settings.areReal else { return }
    var value = value
    for element in elements {
      var a = CA.address(what, scope, element: element), can = DarwinBoolean(false)
      if AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &can) == noErr, can.boolValue {
        AudioObjectSetPropertyData(id, &a, 0, nil, 4, &value)
      }
    }
  }

  /// The microphone is muted in macOS, or turned all the way down.
  var isMuted: Bool {
    CA.number(id, kAudioDevicePropertyMute, CA.input, or: UInt32(0)) != 0
      || CA.number(id, kAudioDevicePropertyVolumeScalar, CA.input, or: Float32(1)) == 0
  }
  /// BlackHole has a mute switch and a volume, too. They are easily changed by accident, with the keys on the keyboard
  /// while the Mac plays into it, and then nothing gets through.
  func letThrough() {
    for scope in [CA.input, CA.output] {
      if CA.number(id, kAudioDevicePropertyMute, scope, or: UInt32(0)) != 0 {
        set(kAudioDevicePropertyMute, UInt32(0), [0], scope)
      }
      if CA.number(id, kAudioDevicePropertyVolumeScalar, scope, or: Float32(1)) < 1 {
        set(kAudioDevicePropertyVolumeScalar, Float32(1), [0], scope)
      }
    }
  }

  // MARK: Finding them

  static var all: [Device] { CA.list(CA.system, kAudioHardwarePropertyDevices).map(Device.init) }
  static var speakers: [Device] { all.filter { $0.hasOutput && !$0.isVirtual } }
  static var microphones: [Device] { all.filter { $0.hasInput && !$0.isVirtual } }
  static func uid(_ uid: String) -> Device? { uid.isEmpty ? nil : all.first { $0.uid == uid } }

  /// A free virtual cable. What this app plays into it comes out of `OwnMicrophone`.
  static var blackHole: Device? { uid("BlackHole2ch_UID") }

  /// The iPhone's microphone, the way macOS itself offers it (Continuity).
  static var iPhoneMicrophone: Device? {
    let kinds = [
      kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless,
    ]
    return all.first { kinds.contains($0.transport) && $0.hasInput }
  }

  // The speaker and the microphone every app uses unless told otherwise. They belong to the Mac's owner: see
  // Model+Choices.swift.
  static var normalOutput: Device? {
    get { normal(kAudioHardwarePropertyDefaultOutputDevice) }
    set { setNormal(kAudioHardwarePropertyDefaultOutputDevice, newValue) }
  }
  static var normalInput: Device? {
    get { normal(kAudioHardwarePropertyDefaultInputDevice) }
    set { setNormal(kAudioHardwarePropertyDefaultInputDevice, newValue) }
  }
  private static func normal(_ which: AudioObjectPropertySelector) -> Device? {
    let id = CA.number(CA.system, which, or: AudioObjectID(0))
    return id == 0 ? nil : Device(id: id)
  }
  private static func setNormal(_ which: AudioObjectPropertySelector, _ device: Device?) {
    guard Settings.areReal, var id = device?.id else { return }
    var a = CA.address(which)
    AudioObjectSetPropertyData(CA.system, &a, 0, nil, 4, &id)
  }
}
