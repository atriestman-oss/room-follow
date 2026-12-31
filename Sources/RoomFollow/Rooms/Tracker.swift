import CoreBluetooth
import Foundation

/// Listens for how strong the Bluetooth signals of an Apple Watch and an iPhone are, to tell which room they are in.
final class Tracker: NSObject, CBCentralManagerDelegate {
  static let devices = ["Apple Watch", "iPhone"]
  /// Which device, and its signal in dBm. Main thread.
  var onSample: (String, Double) -> Void = { _, _ in }
  private var bluetooth: CBCentralManager?, lastSeen: [String: Double] = [:], asking = false

  /// Listens to every signal there is, which is quick. It takes turns with a Bluetooth speaker though, and makes that
  /// stutter, so it is only for learning the rooms. Asks for permission the first time.
  func start() { if bluetooth == nil { bluetooth = CBCentralManager(delegate: self, queue: .main) } }
  func stop() {
    bluetooth?.stopScan()
    bluetooth = nil
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    guard central.state == .poweredOn else { return }
    central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
  }
  func centralManager(
    _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
    rssi: NSNumber
  ) {
    guard rssi.intValue < 0, let device = peripheral.name.flatMap(Self.device) else { return }
    heard(device, rssi.doubleValue)
  }
  private func heard(_ device: String, _ signal: Double) {
    lastSeen[device] = uptime()
    onSample(device, signal)
  }

  /// macOS's own Bluetooth report has the signals too. A Watch that doesn't say its name is only in there.
  func askIfNeeded() {
    guard !asking, uptime() - (lastSeen["Apple Watch"] ?? 0) > 0.9 else { return }
    asking = true
    Self.inBackground { [self] found in
      for f in found { if let device = Self.device(named: f.name) { heard(device, f.signal) } }
      asking = false
    }
  }

  static func device(named name: String) -> String? {
    devices.first { name.localizedCaseInsensitiveContains($0 == "iPhone" ? "iphone" : "watch") }
  }

  /// A connected device and its signal, in dBm. -40 is close by, -65 is hardly there.
  typealias Signal = (name: String, address: String, signal: Double)

  /// Answers on the main thread.
  static func inBackground(_ done: @escaping ([Signal]) -> Void) {
    DispatchQueue.global(qos: .utility).async {
      let found = report()
      DispatchQueue.main.async { done(found) }
    }
  }
  /// Takes a second or so.
  static func report() -> [Signal] {
    let tool = Process(), pipe = Pipe()
    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    tool.arguments = ["SPBluetoothDataType", "-json"]
    tool.standardOutput = pipe
    tool.standardError = FileHandle.nullDevice
    guard (try? tool.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    tool.waitUntilExit()
    return signals(in: data)
  }
  static func signals(in data: Data) -> [Signal] {
    var found: [Signal] = []
    func search(_ json: Any) {
      if let list = json as? [Any] { list.forEach(search) }
      for (key, value) in json as? [String: Any] ?? [:] {
        guard let device = value as? [String: Any], let signal = device["device_rssi"].flatMap({ Double("\($0)") })
        else {
          search(value)
          continue
        }
        found.append((key, Choice.bluetoothAddress(device["device_address"] as? String ?? "") ?? "", signal))
      }
    }
    if let json = try? JSONSerialization.jsonObject(with: data) { search(json) }
    return found
  }
}
