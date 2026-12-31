import Foundation
import Network
import Security

/// What the Mac and the iPhone say to each other. This file is compiled into both apps.
enum Wire {
  static let port: UInt16 = 8793, version = 1
  /// `state` and `command` are JSON, `meter` is 60 bytes, and sound is 16-bit mono at 48 kHz.
  enum Kind: UInt8 { case state = 0, command, meter, claudeSound, micSound }
  private static let limit = 1 << 20

  /// Encrypted, and only for someone who holds the key from the QR code.
  static func secure(key: String) -> NWParameters {
    func data(_ s: String) -> __DispatchData {
      Data(s.utf8).withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_add_pre_shared_key(options, data(key), data("room-follow"))
    sec_protocol_options_append_tls_ciphersuite(
      options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
    // Network.framework offers a key like this only with TLS 1.2.
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    tcp.keepaliveIdle = 3
    tcp.keepaliveInterval = 2
    tcp.keepaliveCount = 3
    tcp.connectionTimeout = 5
    let parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.prohibitedInterfaceTypes = [.cellular]
    parameters.allowLocalEndpointReuse = true
    parameters.serviceClass = .interactiveVoice
    return parameters
  }

  /// One byte says what it is, four say how long it is.
  static func pack(_ kind: Kind, _ data: Data) -> Data {
    var head = Data([kind.rawValue])
    withUnsafeBytes(of: UInt32(data.count).bigEndian) { head.append(contentsOf: $0) }
    return head + data
  }
  static func read(_ c: NWConnection, _ got: @escaping (Kind, Data) -> Void, ended: @escaping () -> Void) {
    c.receive(minimumIncompleteLength: 5, maximumLength: 5) { head, _, _, error in
      guard error == nil, let head, head.count == 5, let kind = Kind(rawValue: head[head.startIndex]) else {
        return ended()
      }
      let length = head.dropFirst().reduce(0) { $0 << 8 | Int($1) }
      guard length <= limit else { return ended() }
      guard length > 0 else {
        got(kind, Data())
        return read(c, got, ended: ended)
      }
      c.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
        guard error == nil, let data, data.count == length else { return ended() }
        got(kind, data)
        read(c, got, ended: ended)
      }
    }
  }

  static func pcm(_ sound: UnsafePointer<Float>, _ count: Int, stride: Int = 1) -> Data {
    let numbers = (0..<count).map { Int16(max(-1, min(1, sound[$0 * stride])) * 32767) }
    return numbers.withUnsafeBytes { Data($0) }
  }
  static func floats(_ data: Data) -> [Float] {
    var numbers = [Int16](repeating: 0, count: data.count / 2)
    _ = numbers.withUnsafeMutableBytes { data.copyBytes(to: $0, count: data.count / 2 * 2) }
    return numbers.map { Float($0) / 32767 }
  }
}
