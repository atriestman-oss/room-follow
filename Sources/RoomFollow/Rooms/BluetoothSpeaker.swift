import IOBluetooth

/// Connects a Bluetooth speaker this Mac already knows, like a click in the Bluetooth menu.
final class BluetoothSpeaker: NSObject {
  private let device: IOBluetoothDevice
  private var done: ((Bool) -> Void)?
  /// The ones that are being connected right now.
  private static var busy: [String: BluetoothSpeaker] = [:]

  /// Main thread. Calls back within about 10 seconds. False: switched off, out of reach, or taken by another device.
  /// Its sound device shows up a moment after a true.
  static func connect(uid: String, done: @escaping (Bool) -> Void) {
    guard let address = Choice.bluetoothAddress(uid), let device = IOBluetoothDevice(addressString: address) else {
      return done(false)
    }
    guard busy[uid] == nil else { return }
    let speaker = BluetoothSpeaker(device)
    speaker.done = {
      busy[uid] = nil
      done($0)
    }
    busy[uid] = speaker
    if device.openConnection(speaker) != kIOReturnSuccess { speaker.finish(false) }
  }

  private init(_ device: IOBluetoothDevice) { self.device = device }
  private func finish(_ ok: Bool) {
    let d = done
    done = nil
    d?(ok)
  }
  @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
    finish(status == kIOReturnSuccess)
  }
}
