import AVFoundation
import CEngine
import Speech

/// Did someone say Claude's name? Speech recognition often writes it as a near-miss. Returns which word it was.
func hearsName(_ words: [String]) -> Int? {
  let sure: Set = ["claude", "claude's", "claud", "clawed", "klaud", "klaude", "clod"]
  let near: Set = ["cloud", "clyde", "clode", "cloud's"]
  let lead: Set = ["hey", "ok", "okay", "yo", "hi"]
  let w = words.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
  return w.indices.last {
    sure.contains(w[$0]) || (near.contains(w[$0]) && ($0 == 0 || lead.contains(w[$0 - 1])))
  }
}

/// Listens for Claude's name. The sound never leaves this Mac.
final class NameListener {
  /// Gets the moment the name was said, in microphone frames.
  var onName: (UInt64) -> Void = { _ in }
  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var request: SFSpeechAudioBufferRecognitionRequest?, task: SFSpeechRecognitionTask?
  private var started: UInt64 = 0, fed: UInt64 = 0

  /// Hands over what the microphone heard since the last time.
  func feed(_ mic: OpaquePointer, rate: Double) {
    let now = rf_mic_now(mic)
    // Recognition gets slower the longer it runs.
    if request == nil || now > started + UInt64(45 * rate) { restart(mic, rate) }
    guard let request, now > fed else { return }
    let count = UInt32(min(now - fed, 24000))
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)
    else { return }
    guard rf_mic_copy(mic, fed, count, buffer.floatChannelData![0]) else {
      fed = now
      return
    }
    buffer.frameLength = count
    request.append(buffer)
    fed += UInt64(count)
  }

  func stop() {
    let r = request, t = task
    request = nil
    task = nil
    r?.endAudio()
    t?.cancel()
  }

  private func restart(_ mic: OpaquePointer, _ rate: Double) {
    stop()
    guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return }
    let r = SFSpeechAudioBufferRecognitionRequest()
    r.requiresOnDeviceRecognition = true
    r.shouldReportPartialResults = true
    r.contextualStrings = ["Claude", "Hey Claude"]
    started = rf_mic_now(mic)
    fed = started
    request = r
    task = recognizer.recognitionTask(with: r) { [weak self] result, error in
      DispatchQueue.main.async {
        // Once stopped, `request` is another one or none, and `mic` may be gone.
        guard let self, self.request === r else { return }
        if let words = result?.bestTranscription.segments, let i = hearsName(words.map(\.substring)) {
          let now = rf_mic_now(mic), back = UInt64(1.6 * rate), t = words[i].timestamp
          let said =
            t > 0 ? self.started + UInt64(max(0, t - 0.4) * rate) : now > back ? now - back : 0
          self.stop()
          self.onName(max(said, now > 4 * back ? now - 4 * back : 0))
        } else if error != nil || result?.isFinal == true {
          self.stop()
        }
      }
    }
  }
}
