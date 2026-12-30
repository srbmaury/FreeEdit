import AVKit
import Flutter
import UIKit

final class MediaHostImpl: MediaHost {
  private static let narration = "narration-"
  private let textures: FlutterTextureRegistry
  private let events: MediaEvents
  private var preview: PreviewEngine?
  private let speech = SpeechEngine()
  private var pickers: MediaPickers?

  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    self.textures = textures
    events = MediaEvents(binaryMessenger: messenger)
    ExportEngine.shared.listener = { [weak self] event in
      Task { @MainActor in try? await self?.events.onExport(event: event) }
    }
  }

  /// Every error reaches the app as one it can show.
  private func known<T>(_ work: () async throws -> T) async throws -> T {
    do {
      return try await work()
    } catch let error as PigeonError {
      throw error
    } catch {
      throw mediaError("unsupported", "This file can’t be opened on this phone.")
    }
  }

  func pick(kind: PickKind, multiple: Bool) async throws -> [PickedFile] {
    try await MainActor.run { () -> MediaPickers in
      if pickers == nil { pickers = MediaPickers() }
      return pickers!
    }.pick(kind, multiple: multiple)
  }

  func probe(uri: String) async throws -> ProbeResult {
    try await known { try await MediaFiles.probe(MediaFiles.existing(uri)) }
  }

  func canRead(uri: String) throws -> Bool { (try? MediaFiles.existing(uri)) != nil }

  func readText(uri: String, maxBytes: Int64) async throws -> String {
    try await known {
      let file = try MediaFiles.existing(uri)
      // Subtitles are read once, so their copy isn't needed again.
      defer { MediaHostImpl.delete(uri) }
      guard MediaFiles.size(file) <= maxBytes else {
        throw mediaError("unreadable", "This file is too large to be a subtitle file.")
      }
      return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }
  }

  func thumbnails(uri: String, timesUs: [Int64], heightPx: Int64) async throws -> [String] {
    try await known { try await MediaFiles.thumbnails(uri, timesUs: timesUs, height: Int(heightPx)) }
  }

  func loudness(uri: String, windowUs: Int64) async throws -> FlutterStandardTypedData {
    try await known {
      let levels = try await MediaFiles.loudness(uri, windowUs: windowUs)
      return FlutterStandardTypedData(float64: levels.withUnsafeBufferPointer { Data(buffer: $0) })
    }
  }

  func createPreview() throws -> PreviewTextures {
    preview?.release()
    let next = PreviewEngine(textures) { [weak self] state in
      Task { @MainActor in try? await self?.events.onPreview(state: state) }
    }
    preview = next
    return next.textures
  }

  func setPreview(plan: EditPlan, positionUs: Int64) throws { preview?.set(plan, atUs: positionUs) }
  func play() throws { preview?.play() }
  func pause() throws { preview?.pause() }
  func seek(positionUs: Int64) throws { preview?.seek(positionUs) }

  func releasePreview() throws {
    preview?.release()
    preview = nil
  }

  func voices() async throws -> [SpeechVoice] { speech.voices() }

  func speak(text: String, voice: String, rate: Double) async throws -> SpeechResult {
    let name = "\(MediaHostImpl.narration)\(UUID().uuidString).wav"
    let file = try Folder.media.create().appendingPathComponent(name)
    try await speech.generate(text, voice: voice, rate: rate, to: file)
    do {
      return SpeechResult(uri: Folder.media.uri(name), durationUs: try await MediaFiles.probe(file).durationUs)
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw mediaError("speech", "This voice made no sound. Try another voice.")
    }
  }

  func saveProject(fileName: String, header: String, uris: [String], target: String?) async throws -> Bool {
    if let target {
      try await known { try ProjectFiles.write(to: MediaFiles.url(target), header: header, uris: uris) }
      return true
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(fileName)
    try await known {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try ProjectFiles.write(to: file, header: header, uris: uris)
    }
    return try await MainActor.run { () -> MediaPickers in
      if pickers == nil { pickers = MediaPickers() }
      return pickers!
    }.export(file)
  }

  func openProject(uri: String) async throws -> OpenedProject {
    try await known {
      // Only the files inside it are needed.
      defer { MediaHostImpl.delete(uri) }
      return try ProjectFiles.read(MediaFiles.existing(uri))
    }
  }

  func saveSpeech(uri: String, fileName: String) async throws -> String {
    let speech = try MediaFiles.existing(uri)
    // Copied first, because the project keeps the original.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent(fileName)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: speech, to: copy)
    } catch {
      throw mediaError("save", "The audio could not be saved to your phone.")
    }
    return try ExportEngine.toFiles(copy)
  }

  func stopSpeaking() throws { speech.stop() }

  func openVoiceSettings() throws {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
  }

  func keepExtras(uris: [String]) throws {
    let keep = Set(uris.compactMap { try? MediaFiles.url($0).lastPathComponent })
    DispatchQueue.global(qos: .utility).async {
      let files = try? FileManager.default.contentsOfDirectory(
        at: Folder.media.url, includingPropertiesForKeys: [.contentModificationDateKey])
      for file in files ?? [] 
      where file.lastPathComponent.hasPrefix(MediaHostImpl.narration)
        || file.lastPathComponent.hasPrefix(MediaPickers.picture)
      {
        let made = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let made, made < Date() - 3600, !keep.contains(file.lastPathComponent) {
          try? FileManager.default.removeItem(at: file)
        }
      }
    }
  }

  func startExport(request: ExportRequest) throws {
    preview?.suspend()
    ExportEngine.shared.start(request)
  }

  func cancelExport(jobId: String) throws { ExportEngine.shared.cancel(jobId) }
  func exportStatus() throws -> ExportStatus? { ExportEngine.shared.status }
  func clearExport() throws { ExportEngine.shared.clear() }

  func share(uri: String, mimeType: String) throws {
    showShareSheet(try MediaFiles.existing(uri))
  }

  func shareText(text: String) throws { showShareSheet(text) }

  private func showShareSheet(_ item: Any) {
    DispatchQueue.main.async {
      guard let top = MediaPickers.top else { return }
      let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
      // iPads show it as a bubble, which needs a place to point at.
      sheet.popoverPresentationController?.sourceView = top.view
      sheet.popoverPresentationController?.sourceRect = CGRect(
        x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
      sheet.popoverPresentationController?.permittedArrowDirections = []
      top.present(sheet, animated: true)
    }
  }

  func open(uri: String, mimeType: String) throws {
    let file = try MediaFiles.existing(uri)
    DispatchQueue.main.async {
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
      let screen = AVPlayerViewController()
      screen.player = AVPlayer(url: file)
      MediaPickers.top?.present(screen, animated: true) { screen.player?.play() }
    }
  }

  static func freeSpace() -> Int64 {
    let home = URL(fileURLWithPath: NSHomeDirectory())
    let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 { return free }
    // Simulators report nothing for the first one.
    let plain = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
    return (plain?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
  }

  func freeBytes() throws -> Int64 { MediaHostImpl.freeSpace() }

  func appVersion() throws -> String {
    let info = Bundle.main.infoDictionary
    return "\(info?["CFBundleShortVersionString"] ?? "") (\(info?["CFBundleVersion"] ?? ""))"
  }

  func cacheBytes() async throws -> Int64 {
    Folder.caches.reduce(0) { total, folder in
      let files = try? FileManager.default.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil)
      return total + (files ?? []).reduce(0) { $0 + MediaFiles.size($1) }
    }
  }

  func clearCache() async throws {
    for folder in Folder.caches { try? FileManager.default.removeItem(at: folder.url) }
  }

  func releaseUris(uris: [String]) throws { uris.forEach(MediaHostImpl.delete) }

  /// Deletes the app's own copy of a file, and nothing else.
  static func delete(_ uri: String) {
    guard uri.hasPrefix("\(Folder.scheme)://\(Folder.media.rawValue)/"), let file = try? MediaFiles.url(uri)
    else { return }
    let media = Folder.media.url.standardizedFileURL
    let folder = file.deletingLastPathComponent().standardizedFileURL
    // Picked files have a folder each; narration doesn't.
    let own = folder.path != media.path && folder.deletingLastPathComponent().path == media.path
    try? FileManager.default.removeItem(at: own ? folder : file)
  }
}
