import AVFoundation

/// Makes narration with the voices installed on the phone. They all work offline.
final class SpeechEngine {
  private let synthesizer = AVSpeechSynthesizer()
  private var current: Job?

  private final class Job {
    private let lock = NSLock()
    private var done: CheckedContinuation<Void, Error>?
    private var file: AVAudioFile?
    func write(_ sound: AVAudioPCMBuffer, to url: URL) throws {
      lock.lock(); defer { lock.unlock() }
      guard done != nil else { return }
      if file == nil {
        file = try AVAudioFile(forWriting: url, settings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sound.format.sampleRate,
          AVNumberOfChannelsKey: sound.format.channelCount, AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: sound.format.commonFormat, interleaved: sound.format.isInterleaved)
      }
      try file?.write(from: sound)
    }
    func end(_ error: Error) {
      lock.lock(); let hasFile = file != nil; lock.unlock()
      finish(hasFile ? .success(()) : .failure(error))
    }

    init(_ done: CheckedContinuation<Void, Error>) { self.done = done }

    func finish(_ result: Result<Void, Error>) {
      lock.lock()
      let waiting = done
      done = nil
      file = nil
      lock.unlock()
      waiting?.resume(with: result)
    }
  }

  func voices() -> [SpeechVoice] {
    let preferred = AVSpeechSynthesisVoice.currentLanguageCode()
    let standard = AVSpeechSynthesisVoice(language: preferred)?.identifier
    let language = preferred.prefix(2)
    var voices = AVSpeechSynthesisVoice.speechVoices()
    if #available(iOS 17, *) {
      // Leaves out singing cellos, and voices the user made of a person.
      voices.removeAll { !$0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice]) }
    }
    func name(_ voice: AVSpeechSynthesisVoice) -> String {
      Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
    }
    func order(_ v: AVSpeechSynthesisVoice) -> (Int, Int, String, Int, Int, String) {
      (
        v.language == preferred ? 0 : 1, v.language.prefix(2) == language ? 0 : 1, name(v),
        v.identifier == standard ? 0 : 1, -v.quality.rawValue, v.name
      )
    }
    return voices.sorted { order($0) < order($1) }.map {
      SpeechVoice(id: $0.identifier, language: $0.language, languageName: name($0), name: $0.name)
    }
  }

  /// Main thread only.
  @MainActor
  func generate(_ text: String, voice: String, rate: Double, to file: URL) async throws {
    guard let chosen = AVSpeechSynthesisVoice(identifier: voice) else {
      throw mediaError("speech", "This voice is no longer on the phone. Choose another one.")
    }
    stop()
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = chosen
    utterance.rate = SpeechEngine.speed(rate)
    let failed = mediaError("speech", "The speech could not be made. Please try again.")
    do {
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
        let job = Job(done)
        current = job
        synthesizer.write(utterance) { buffer in
          guard let sound = buffer as? AVAudioPCMBuffer else { return job.finish(.failure(failed)) }
          // An empty buffer means the end.
          if sound.frameLength == 0 { return job.end(failed) }
          do {
            try job.write(sound, to: file)
          } catch {
            job.finish(.failure(failed))
          }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
          job.finish(.failure(mediaError("speech", "The voice took too long. Please try again.")))
          if self?.current === job { self?.stop() }
        }
      }
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
  }

  /// Apple's scale isn't a multiple of normal speed.
  private static func speed(_ rate: Double) -> Float {
    AVSpeechUtteranceDefaultSpeechRate * Float(rate)
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    current?.finish(.failure(mediaError("speech", "Stopped.")))
  }
}
