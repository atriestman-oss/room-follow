import Accelerate

/// What the window shows of a voice: a spectrum, and how high it is.
struct VoiceAnalysis {
  static let bandCount = 56, frames = 4096
  /// Each 0 to 1, from 80 Hz to 8 kHz.
  var bands = [Float](repeating: 0, count: VoiceAnalysis.bandCount)
  /// In Hz. 0 when it isn't a voice.
  var pitch = 0.0

  private static let half = frames / 2
  private static let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self)!
  private static let window = vDSP.window(
    ofType: Float.self, usingSequence: .hanningDenormalized, count: frames, isHalfWindow: false)

  /// `sound` is 4096 frames.
  init(_ sound: [Float], rate: Double) {
    bands = Self.spectrum(sound, rate)
    pitch = Self.pitch(sound, rate)
  }

  private static func spectrum(_ sound: [Float], _ rate: Double) -> [Float] {
    let windowed = vDSP.multiply(sound, window)
    var real = [Float](repeating: 0, count: half), imaginary = real, magnitude = real
    real.withUnsafeMutableBufferPointer { r in
      imaginary.withUnsafeMutableBufferPointer { i in
        var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        windowed.withUnsafeBytes {
          vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
        }
        fft.forward(input: split, output: &split)
        vDSP_zvabs(&split, 1, &magnitude, 1, vDSP_Length(half))
      }
    }
    return (0..<bandCount).map { band in
      // Every band is the same number of notes wide.
      let from = 80 * pow(100, Double(band) / Double(bandCount)) * Double(frames) / rate
      let to = 80 * pow(100, Double(band + 1) / Double(bandCount)) * Double(frames) / rate
      // Old headsets send so little that the top bands don't exist.
      let low = min(half - 1, max(1, Int(from))), high = min(half - 1, max(low, Int(to)))
      let dB = 20 * log10(magnitude[low...high].max()! / Float(half) + 1e-7)
      return max(0, min(1, (dB + 78) / 60))
    }
  }

  /// Compares the sound with itself, shifted: a voice repeats itself 70 to 400 times a second.
  private static func pitch(_ sound: [Float], _ rate: Double) -> Double {
    let energy = vDSP.sumOfSquares(sound[0..<half])
    guard energy / Float(half) > 1e-5 else { return 0 }
    let shortest = Int(rate / 400), longest = min(half - 1, Int(rate / 70))
    var alike = [Float](repeating: 0, count: longest + 2)
    sound.withUnsafeBufferPointer { p in
      for shift in max(1, shortest - 1)...(longest + 1) where shift + half <= frames {
        var product: Float = 0, shifted: Float = 0
        vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + shift, 1, &product, vDSP_Length(half))
        vDSP_svesq(p.baseAddress! + shift, 1, &shifted, vDSP_Length(half))
        alike[shift] = product / sqrt(energy * shifted + 1e-12)
      }
    }
    let best = (shortest...longest).max { alike[$0] < alike[$1] }!
    guard alike[best] > 0.6 else { return 0 }
    // Two periods look just as alike as one, so take the first peak that is nearly as good.
    let first = (shortest...longest).first {
      alike[$0] > alike[best] * 0.92 && alike[$0] >= alike[$0 - 1] && alike[$0] >= alike[$0 + 1]
    }
    return rate / Double(first ?? best)
  }
}
