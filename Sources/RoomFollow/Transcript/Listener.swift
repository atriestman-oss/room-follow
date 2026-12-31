import AVFoundation
import CEngine
import Speech

/// Turns one stream of sound into text, live, on this Mac.
final class Listener {
  /// What was understood so far, and whether that is final.
  var onText: (String, Bool) -> Void = { _, _ in }
  private var input: AsyncStream<AnalyzerInput>.Continuation?, task: Task<Void, Never>?
  private var converter: AVAudioConverter?, source: OpaquePointer?, fed: UInt64 = 0
  private let format = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

  func start() {
    guard task == nil else { return }
    let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(400))
    self.input = input
    task = Task { [weak self] in
      do {
        let transcriber = SpeechTranscriber(
          locale: await Self.language(), transcriptionOptions: [],
          reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        try await Self.prepare(transcriber)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: stream)
        for try await result in transcriber.results {
          let text = String(result.text.characters).trimmingCharacters(in: .whitespaces)
          let isFinal = result.isFinal
          await MainActor.run { [weak self] in self?.onText(text, isFinal) }
        }
      } catch { LogFile.add("transcript: \(error.localizedDescription)") }
    }
  }

  /// This Mac's own language if speech recognition knows it, or else English.
  private static func language() async -> Locale {
    await SpeechTranscriber.supportedLocale(equivalentTo: .current) ?? Locale(identifier: "en-US")
  }
  /// The first time, macOS downloads its speech model.
  private static func prepare(_ transcriber: SpeechTranscriber) async throws {
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
      try await request.downloadAndInstall()
    }
  }

  func stop() {
    input?.finish()
    input = nil
    task?.cancel()
    task = nil
    source = nil
    converter = nil
  }

  /// Hands over what `mic` heard since the last time.
  func feed(_ mic: OpaquePointer, rate: Double) {
    let now = rf_mic_now(mic)
    // `now < fed`: a new one in the same place in memory, which counts from the start again.
    if source != mic || now < fed || converter?.inputFormat.sampleRate != rate {
      source = mic
      fed = now
      converter = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1).flatMap {
        AVAudioConverter(from: $0, to: format)
      }
      return
    }
    let count = UInt32(min(now - fed, UInt64(rate)))
    guard count > 0, let converter,
      let sound = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: count),
      let output = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: UInt32(Double(count) * 16000 / rate) + 64)
    else { return }
    guard rf_mic_copy(mic, fed, count, sound.floatChannelData![0]) else {
      fed = now
      return
    }
    sound.frameLength = count
    fed += UInt64(count)
    var given = false
    converter.convert(to: output, error: nil) { _, status in
      status.pointee = given ? .noDataNow : .haveData
      defer { given = true }
      return given ? nil : sound
    }
    if output.frameLength > 0 { input?.yield(AnalyzerInput(buffer: output)) }
  }
}
