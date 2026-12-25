import AVFoundation
import CryptoKit
import UIKit

func mediaError(_ code: String, _ message: String) -> PigeonError {
  PigeonError(code: code, message: message, details: nil)
}

/// Where the app keeps files. iOS moves the app's folders on every update, so
/// saved projects name a folder and a file instead of a full path.
enum Folder: String, CaseIterable {
  /// Copies of picked media, and narration. Used by projects.
  case media
  /// The last export, for playing and sharing it.
  case exports
  /// Shown in the Files app.
  case documents
  case thumbs, loudness, denoised

  /// Folders with files the app can make again.
  static let caches: [Folder] = [.thumbs, .loudness, .denoised]
  static let scheme = "freeedit"

  var url: URL {
    let files = FileManager.default
    func system(_ place: FileManager.SearchPathDirectory) -> URL { files.urls(for: place, in: .userDomainMask)[0] }
    switch self {
    case .documents: return system(.documentDirectory)
    case .media: return system(.applicationSupportDirectory).appendingPathComponent(rawValue, isDirectory: true)
    default: return system(.cachesDirectory).appendingPathComponent(rawValue, isDirectory: true)
    }
  }

  @discardableResult
  func create() throws -> URL {
    var folder = url
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    if self == .media {
      // Media never leaves the phone, so it stays out of iCloud backups too.
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try folder.setResourceValues(values)
    }
    return folder
  }

  func uri(_ path: String) -> String {
    var parts = URLComponents()
    parts.scheme = Folder.scheme
    parts.host = rawValue
    parts.path = "/" + path
    return parts.string!
  }
}

/// Read-only access to the user's media.
enum MediaFiles {
  private static let silentDb = -120.0
  private static let missing = mediaError("missing", "FreeEdit can no longer open this file.")
  private static let noSound = mediaError("unreadable", "The sound in this recording could not be read.")

  static func url(_ uri: String) throws -> URL {
    guard let parts = URLComponents(string: uri), let url = URL(string: uri) else { throw missing }
    guard parts.scheme == Folder.scheme else {
      guard url.isFileURL else { throw missing }
      return url
    }
    guard let folder = Folder(rawValue: parts.host ?? "") else { throw missing }
    let file = folder.url.appendingPathComponent(String(parts.path.dropFirst())).standardizedFileURL
    guard file.path.hasPrefix(folder.url.standardizedFileURL.path + "/") else { throw missing }
    return file
  }

  static func existing(_ uri: String) throws -> URL {
    let file = try url(uri)
    guard FileManager.default.isReadableFile(atPath: file.path) else { throw missing }
    return file
  }

  static func open(_ url: URL) async throws -> AVURLAsset {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    await asset.loadValues(forKeys: ["tracks", "duration"])
    for key in ["tracks", "duration"] {
      var error: NSError?
      if asset.statusOfValue(forKey: key, error: &error) != .loaded {
        throw mediaError("unsupported", "This file can’t be opened on this phone.")
      }
    }
    for track in asset.tracks {
      await track.loadValues(forKeys: ["naturalSize", "preferredTransform", "timeRange", "nominalFrameRate"])
    }
    return asset
  }

  static func open(_ uri: String) async throws -> AVURLAsset { try await open(existing(uri)) }

  static func size(_ url: URL) -> Int64 {
    Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  /// The size a video is shown at, after turning it the right way up.
  static func shownSize(_ track: AVAssetTrack) -> CGSize {
    let box = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
    return CGSize(width: abs(box.width), height: abs(box.height))
  }

  static func probe(_ url: URL) async throws -> ProbeResult {
    let asset = try await open(url)
    let video = asset.tracks(withMediaType: .video).first
    let audio = asset.tracks(withMediaType: .audio).first
    let duration = asset.duration.microseconds
    guard video != nil || audio != nil, duration > 0 else {
      throw mediaError("unreadable", "No playable video or audio")
    }
    let shown = video.map(shownSize) ?? .zero
    return ProbeResult(
      name: url.lastPathComponent, durationUs: duration,
      width: Int64(shown.width.rounded()), height: Int64(shown.height.rounded()),
      hasVideo: video != nil, hasAudio: audio != nil, sizeBytes: size(url))
  }

  static func key(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  static func thumbnails(_ uri: String, timesUs: [Int64], height: Int) async throws -> [String] {
    let dir = try Folder.thumbs.create()
    let files = timesUs.map { dir.appendingPathComponent(key("\(uri)|\($0)|\(height)") + ".jpg") }
    func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
    if files.allSatisfy(exists) { return files.map(\.path) }
    let generator = AVAssetImageGenerator(asset: try await open(uri))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: height * 4, height: height)
    let tolerance = CMTime(microseconds: 300_000)
    generator.requestedTimeToleranceBefore = tolerance
    generator.requestedTimeToleranceAfter = tolerance
    var last: CGImage?
    for (time, file) in zip(timesUs, files) where !exists(file) {
      if let image = try? generator.copyCGImage(at: CMTime(microseconds: time), actualTime: nil) { last = image }
      guard let last else { continue }
      try UIImage(cgImage: last).jpegData(compressionQuality: 0.8)?.write(to: file, options: .atomic)
    }
    return files.map { exists($0) ? $0.path : "" }
  }

  /// Reads a recording's sound as interleaved samples, with the time each block starts.
  static func readSound<Sample>(
    _ asset: AVURLAsset, as type: Sample.Type, rate: Int?, maxChannels: UInt32, range: CMTimeRange? = nil,
    block: (_ start: CMTime, _ samples: UnsafeBufferPointer<Sample>, _ channels: Int, _ rate: Double) throws -> Void
  ) throws {
    guard let track = asset.tracks(withMediaType: .audio).first else {
      throw mediaError("unreadable", "This recording has no sound.")
    }
    var settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: MemoryLayout<Sample>.size * 8,
      AVLinearPCMIsFloatKey: type == Float.self, AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    if let rate { settings[AVSampleRateKey] = rate }
    if let first = track.formatDescriptions.first {
      let format = first as! CMAudioFormatDescription
      let count = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mChannelsPerFrame ?? 2
      if count > maxChannels { settings[AVNumberOfChannelsKey] = maxChannels }
    }
    let reader = try AVAssetReader(asset: asset)
    if let range { reader.timeRange = range }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw noSound }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? noSound }
    defer { reader.cancelReading() }
    var more = true
    while more {
      try autoreleasepool {
        guard let buffer = output.copyNextSampleBuffer() else {
          more = false
          return
        }
        guard let data = CMSampleBufferGetDataBuffer(buffer),
          let format = CMSampleBufferGetFormatDescription(buffer),
          let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { return }
        let bytes = CMBlockBufferGetDataLength(data)
        let count = bytes / MemoryLayout<Sample>.stride
        let samples = UnsafeMutableBufferPointer<Sample>.allocate(capacity: max(1, count))
        defer { samples.deallocate() }
        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes, destination: samples.baseAddress!)
        try block(
          CMSampleBufferGetPresentationTimeStamp(buffer), UnsafeBufferPointer(rebasing: samples[0..<count]),
          Int(info.mChannelsPerFrame), info.mSampleRate)
      }
    }
    if reader.status == .failed { throw reader.error ?? noSound }
  }

  /// Peak level per window in dBFS, cached because decoding a long recording takes a while.
  static func loudness(_ uri: String, windowUs: Int64) async throws -> [Double] {
    let file = try existing(uri)
    let cached = try Folder.loudness.create().appendingPathComponent(key("\(uri)|\(size(file))|\(windowUs)"))
    if let data = try? Data(contentsOf: cached) {
      return data.withUnsafeBytes { raw in raw.bindMemory(to: Float.self).map(Double.init) }
    }
    var peaks: [Float] = []
    try readSound(await open(file), as: Float.self, rate: nil, maxChannels: 2) { start, samples, channels, rate in
      let first = Double(start.microseconds)
      for frame in 0..<(samples.count / channels) {
        let time = first + Double(frame) * 1_000_000 / rate
        if time < 0 { continue }
        let window = Int(time) / Int(windowUs)
        while window >= peaks.count { peaks.append(0) }
        for c in 0..<channels { peaks[window] = max(peaks[window], abs(samples[frame * channels + c])) }
      }
    }
    let result = peaks.map { $0 <= 0 ? silentDb : max(silentDb, 20 * log10(Double($0))) }
    try result.map(Float.init).withUnsafeBufferPointer { Data(buffer: $0) }.write(to: cached, options: .atomic)
    return result
  }
}

extension CMTime {
  init(microseconds: Int64) { self.init(value: microseconds, timescale: 1_000_000) }
  var microseconds: Int64 {
    isNumeric ? CMTimeConvertScale(self, timescale: 1_000_000, method: .roundHalfAwayFromZero).value : 0
  }
}

extension CMTimeRange {
  init(startUs: Int64, endUs: Int64) {
    self.init(start: CMTime(microseconds: startUs), end: CMTime(microseconds: endUs))
  }
}
