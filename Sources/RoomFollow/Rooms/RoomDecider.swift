import Foundation

/// How strong the signal of a Watch or iPhone is in each of the two rooms, in dBm.
struct Spot: Codable {
  var main: Double, mainSpread: Double, other: Double, otherSpread: Double
  /// How clearly the two rooms differ. 1 is the least that is of any use.
  var quality: Double { abs(main - other) / max(1.5, (mainSpread + otherSpread) / 2) }
}

/// Which of the two rooms is somebody in? Only does the maths, so that tests don't need a Watch.
struct RoomDecider {
  private(set) var inOther = false
  /// 0 is the main room, 1 the other one.
  private var position = 0.0, since = 0.0
  private var readings: [String: [(time: Double, value: Double)]] = [:]

  mutating func add(_ device: String, _ value: Double, at t: Double) {
    readings[device, default: []].append((t, value))
    readings[device]!.removeAll { t - $0.time > 15 }
  }

  /// The middle of the last 4 seconds, or of the last 5 readings when they come slowly. Never of fewer than 3.
  func level(_ device: String, at t: Double) -> Double? {
    let all = readings[device] ?? [], recent = all.filter { t - $0.time <= 4 }
    let values = (recent.count >= 5 ? recent : Array(all.suffix(5))).map(\.value).sorted()
    return values.count < 3 ? nil : values[values.count / 2]
  }

  /// True when the room changed. Without a signal it stays in the last known room.
  mutating func update(_ spots: [String: Spot], at t: Double, dt: Double) -> Bool {
    var sum = 0.0, weight = 0.0
    for (device, spot) in spots {
      guard let level = level(device, at: t), spot.quality > 1 else { continue }
      sum += spot.quality * min(1, max(0, (spot.main - level) / (spot.main - spot.other)))
      weight += spot.quality
    }
    guard weight > 0 else { return false }
    // Rooms that look alike need more evidence before switching.
    let best = spots.values.map(\.quality).max() ?? 1
    position += (sum / weight - position) * (1 - exp(-dt / (0.8 * max(1, pow(3.6 / best, 2)))))
    let want = inOther ? position > 0.35 : position > 0.65
    guard want != inOther, t - since > 2 else { return false }
    inOther = want
    since = t
    return true
  }
}
