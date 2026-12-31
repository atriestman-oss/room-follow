import Foundation
import Network
import Security

/// Which Mac to talk to, from the QR code. The key stays in this iPhone's Keychain.
struct Pairing: Codable, Equatable {
  var host: String, port: UInt16, key: String

  init?(_ link: URL) {
    let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
    guard link.scheme == "roomfollow", Self.isAtHome(value("h")), !value("k").isEmpty, let port = UInt16(value("p"))
    else { return nil }
    host = value("h")
    key = value("k")
    self.port = port
  }

  /// Anybody can make such a link. It must not send this iPhone's microphone out into the internet.
  static func isAtHome(_ host: String) -> Bool {
    if host == "localhost" || host.lowercased().hasSuffix(".local") { return true }
    guard let address = IPv4Address(host) else { return false }
    let part = [UInt8](address.rawValue)
    return switch part[0] {
    case 10, 127: true
    case 172: (16..<32).contains(part[1])
    case 192: part[1] == 168
    case 169: part[1] == 254
    default: false
    }
  }

  private static let place: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword, kSecAttrService: "roomfollow", kSecAttrAccount: "mac",
  ]
  static func load() -> Pairing? {
    var found: AnyObject?
    let question = place.merging([kSecReturnData: true]) { $1 }
    guard SecItemCopyMatching(question as CFDictionary, &found) == errSecSuccess, let data = found as? Data
    else { return nil }
    return try? JSONDecoder().decode(Pairing.self, from: data)
  }
  func save() {
    Self.forget()
    let entry: [CFString: Any] = [
      kSecValueData: (try? JSONEncoder().encode(self)) ?? Data(),
      kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    SecItemAdd(Self.place.merging(entry) { $1 } as CFDictionary, nil)
  }
  static func forget() { SecItemDelete(place as CFDictionary) }
}
