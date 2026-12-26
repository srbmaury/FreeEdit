import AVFoundation

/// Makes a copy of a clip's sound without background noise or with even speech. The preview and the
/// export play that copy, so both sound the same. Copies are kept for reuse.
enum NoiseRemover {
  private static let rate = 48_000
  private static let limit: Int64 = 1_000_000_000

  /// Sound from [inUs] to [outUs], starting at zero. [keep] is the share of
  /// the original left in, or nil to leave the noise alone.
  static func clean(
    _ uri: String, inUs: Int64, outUs: Int64, keep: Double?, level: Bool, progress: (Double) -> Void
  ) async throws -> AVURLAsset {
    let dir = try Folder.denoised.create()
    let source = try MediaFiles.existing(uri)
    let name = MediaFiles.key("\(uri)|\(MediaFiles.size(source))|\(inUs)|\(outUs)|\(keep ?? -1)|\(level)")
    var file = dir.appendingPathComponent(name + ".caf")
    if !FileManager.default.fileExists(atPath: file.path) {
      let part = dir.appendingPathComponent(UUID().uuidString + ".caf")
      defer { try? FileManager.default.removeItem(at: part) }
      try write(await MediaFiles.open(source), to: part, inUs: inUs, outUs: outUs, keep: keep, level: level, progress: progress)
      if !FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.moveItem(at: part, to: file)
      }
    }
    var values = URLResourceValues()
    values.contentModificationDate = Date()
    try? file.setResourceValues(values)
    prune(dir)
    return try await MediaFiles.open(file)
  }

  private static func write(
    _ source: AVURLAsset, to file: URL, inUs: Int64, outUs: Int64, keep: Double?, level: Bool,
    progress: (Double) -> Void
  ) throws {
    let hop = NoiseModel.hop
    // The model needs a moment to learn the noise, so it starts a little early.
    let from = keep == nil ? inUs : max(0, inUs - 1_000_000)
    func frames(_ us: Int64) -> Int { Int((Double(us) * Double(rate) / 1_000_000).rounded()) }
    var skip = frames(inUs - from) + (keep == nil ? 0 : NoiseModel.delay)
    var left = frames(outUs - inUs)
    let total = max(1, left)

    var model: NoiseModel?
    var leveler: SpeechLeveler?
    var output: AVAudioFile?
    var buffer: AVAudioPCMBuffer!
    var pending: [Int16] = []
    var channels = 1
    var read = 0
    var clean: [Int16] = []

    func open(_ count: Int) throws {
      channels = count
      if keep != nil {
        model = NoiseModel(channels: count)
        if model == nil { throw mediaError("noise", "Noise removal could not start.") }
      }
      if level { leveler = SpeechLeveler(rate: rate, channels: count) }
      guard
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: AVAudioChannelCount(count),
          interleaved: true)
      else { throw mediaError("noise", "Noise removal could not start.") }
      clean = [Int16](repeating: 0, count: hop * count)
      output = try AVAudioFile(
        forWriting: file, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
      buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop))
    }
    func run() throws {
      try Task.checkCancellation()
      var offset = 0
      while pending.count - offset >= hop * channels, left > 0 {
        pending.withUnsafeBufferPointer { p in
          if let model, let keep {
            model.process(p.baseAddress! + offset, output: &clean, keep: Float(keep))
          } else {
            clean.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: p.baseAddress! + offset, count: $0.count) }
          }
        }
        leveler?.process(&clean, frames: hop)
        offset += hop * channels
        let drop = min(skip, hop)
        skip -= drop
        let count = min(hop - drop, left)
        guard count > 0 else { continue }
        clean.withUnsafeBufferPointer {
          buffer.int16ChannelData![0].update(from: $0.baseAddress! + drop * channels, count: count * channels)
        }
        buffer.frameLength = AVAudioFrameCount(count)
        try output!.write(from: buffer)
        left -= count
      }
      pending.removeFirst(offset)
      progress(1 - Double(left) / Double(total))
    }

    try MediaFiles.readSound(
      source, as: Int16.self, rate: rate, maxChannels: 2, range: CMTimeRange(startUs: from, endUs: outUs)
    ) { start, samples, count, _ in
      if output == nil { try open(count) }
      // Recordings can start late or have gaps.
      let gap = frames(start.microseconds - from) - read
      if gap > hop {
        pending.append(contentsOf: repeatElement(0, count: gap * channels))
        read += gap
      }
      pending.append(contentsOf: samples)
      read += samples.count / channels
      try run()
    }
    if output == nil { try open(1) }
    // Silence pushes the last samples out of the model.
    while left > 0 {
      pending.append(contentsOf: repeatElement(0, count: hop * channels * 10))
      try run()
    }
  }

  /// Drops the oldest copies, but none that may still be playing.
  private static func prune(_ dir: URL) {
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    let dated = files.map { file -> (URL, Date) in
      let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
      return (file, values?.contentModificationDate ?? .distantPast)
    }
    var total: Int64 = 0
    for (file, date) in dated.sorted(by: { $0.1 > $1.1 }) {
      total += MediaFiles.size(file)
      if total > limit, date < Date() - 3600 { try? FileManager.default.removeItem(at: file) }
    }
  }
}
