import AVFoundation
import Photos
import UIKit

/// The one export of the app. Use on the main thread.
///
/// iOS doesn't let apps draw video in the background. An export that is left
/// starts again by itself when the app is opened.
final class ExportEngine {
  static let shared = ExportEngine()

  /// The running export, or a finished one the app hasn't cleared yet.
  private(set) var status: ExportStatus?
  var listener: ((ExportEvent) -> Void)?
  private var request: ExportRequest?
  private var work: Task<Void, Never>?
  private var round = 0
  private var saving = false
  /// The app was left, so the running export stops and starts again later.
  private var restarting = false
  private var away = false
  private var publication: Publication?

  /// Settles whether cancelling or saving came first.
  private final class Publication: @unchecked Sendable {
    private let lock = NSLock()
    private var state = 0
    func cancel() -> Bool {
      lock.lock(); defer { lock.unlock() }
      guard state == 0 else { return false }
      state = 1; return true
    }
    func commit() -> Bool {
      lock.lock(); defer { lock.unlock() }
      guard state == 0 else { return false }
      state = 2; return true
    }
  }
  private var background = UIBackgroundTaskIdentifier.invalid

  private init() {
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
      [weak self] _ in self?.left()
    }
    center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) {
      [weak self] _ in self?.returned()
    }
  }

  var busy: Bool { request != nil }

  func start(_ next: ExportRequest) {
    if busy {
      listener?(failure(next.jobId, "busy", "Another export is still running."))
      return
    }
    request = next
    status = ExportStatus(
      projectId: next.projectId, audioOnly: next.audioOnly, wav: next.wav, event: ExportEvent(jobId: next.jobId, phase: .encoding))
    UIApplication.shared.isIdleTimerDisabled = true
    run(next)
  }

  private func run(_ request: ExportRequest) {
    round += 1
    let round = round
    saving = false
    let publication = Publication()
    self.publication = publication
    func step(_ event: ExportEvent) {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.round == round, self.work != nil else { return }
        self.saving = event.phase == .saving
        self.send(event)
      }
    }
    work = Task.detached { [weak self] in
      var result: ExportEvent
      do {
        result = try await ExportEngine.export(request, publication: publication, step: step)
      } catch is CancellationError {
        result = ExportEvent(jobId: request.jobId, phase: .cancelled)
      } catch {
        result = ExportEngine.describe(error, request.jobId)
      }
      let event = result
      await MainActor.run {
        guard let self, self.round == round else { return }
        if self.restarting {
          self.restarting = false
          self.work = nil
          if self.away { self.endBackground() } else { self.returned() }
        } else { self.finish(event) }
      }
    }
  }

  private func finish(_ event: ExportEvent) {
    work = nil
    publication = nil
    restarting = false
    request = nil
    UIApplication.shared.isIdleTimerDisabled = false
    send(event)
    endBackground()
  }

  private func send(_ event: ExportEvent) {
    if event.phase == .cancelled { status = nil } else { status?.event = event }
    listener?(event)
  }

  func cancel(_ jobId: String) {
    guard let request, request.jobId == jobId else { return }
    restarting = false
    if work == nil { finish(ExportEvent(jobId: jobId, phase: .cancelled)); return }
    guard publication?.cancel() == true || work?.isCancelled == true else { return }
    work?.cancel()
  }

  func clear() {
    if !busy { status = nil }
  }

  private func left() {
    away = true
    guard busy, work != nil else { return }
    background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endBackground() }
    // Copying a finished file is allowed in the background.
    if saving { return }
    guard publication?.cancel() == true else { return }
    restarting = true
    work?.cancel()
  }

  private func returned() {
    away = false
    endBackground()
    guard let request, work == nil else { return }
    send(ExportEvent(jobId: request.jobId, phase: .encoding))
    run(request)
  }

  private func endBackground() {
    if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
    background = .invalid
  }

  // MARK: - Work, off the main thread

  private static func export(_ request: ExportRequest, publication: Publication, step: @escaping (ExportEvent) -> Void) async throws
    -> ExportEvent
  {
    let root = try Folder.exports.create()
    // Only the last export is kept. The one before has always stopped by now.
    for old in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
      try? FileManager.default.removeItem(at: old)
    }
    let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var retain = false
    defer { if !retain { try? FileManager.default.removeItem(at: dir) } }
    let sound: Int64 = request.wav ? 1_728_000 : 192_000
    let bytes = (request.videoBitrate + sound) / 8 * request.expectedDurationUs / 1_000_000
    // The file briefly exists twice while it is copied to Photos.
    if MediaHostImpl.freeSpace() < bytes * 2 + 50_000_000 {
      throw mediaError("storage", "There isn’t enough free storage for this export.")
    }
    if !request.audioOnly { _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }

    let file = dir.appendingPathComponent(request.fileName)
    do {
      let plan = request.plan
      let built = try await PlanBuilder.build(
        plan, size: CGSize(width: Double(plan.width), height: Double(plan.height)), maxFps: request.maxFps,
        audioOnly: request.audioOnly)
      try await encode(built, request, to: file) {
        step(ExportEvent(jobId: request.jobId, phase: .encoding, progress: $0))
      }
      step(ExportEvent(jobId: request.jobId, phase: .saving))
      let info = try await MediaFiles.probe(file)
      // Never report success for a file that isn't the edit that was asked for.
      let tolerance = max(500_000, request.expectedDurationUs / 50)
      guard abs(info.durationUs - request.expectedDurationUs) <= tolerance, info.hasVideo != request.audioOnly else {
        throw mediaError("verify", "The exported file didn’t match your edit, so it was discarded.")
      }
      try Task.checkCancellation()
      guard publication.commit() else { throw CancellationError() }
      let saved = try await save(file, audioOnly: request.audioOnly)
      retain = saved.uri.hasPrefix("freeedit://exports/")
      return ExportEvent(
        jobId: request.jobId, phase: .done, progress: 1, outputUri: saved.uri, width: info.width,
        height: info.height, sizeBytes: info.sizeBytes, durationUs: info.durationUs, message: saved.place)
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
  }

  private static func encode(
    _ built: BuiltPlan, _ request: ExportRequest, to file: URL, progress: @escaping (Double) -> Void
  ) async throws {
    let reader = try AVAssetReader(asset: built.composition)
    let total = CMTime(microseconds: built.durationUs)
    reader.timeRange = CMTimeRange(start: .zero, duration: total)
    let writer = try AVAssetWriter(outputURL: file, fileType: request.wav ? .wav : request.audioOnly ? .m4a : .mp4)
    writer.shouldOptimizeForNetworkUse = !request.wav
    var pumps: [Pump] = []

    if let composition = built.videoComposition {
      let output = AVAssetReaderVideoCompositionOutput(
        videoTracks: built.composition.tracks(withMediaType: .video),
        videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
      output.videoComposition = composition
      output.alwaysCopiesSampleData = false
      let fps = Int(composition.frameDuration.timescale)
      let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264,
          AVVideoWidthKey: Int(composition.renderSize.width), AVVideoHeightKey: Int(composition.renderSize.height),
          AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
          ],
          AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: Int(request.videoBitrate), AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
          ],
        ])
      pumps.append(Pump(output, input))
    }
    let sounds = built.composition.tracks(withMediaType: .audio)
    if !sounds.isEmpty {
      let output = AVAssetReaderAudioMixOutput(
        audioTracks: sounds,
        audioSettings: [
          AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
          AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
          AVLinearPCMIsNonInterleaved: false,
        ])
      output.audioMix = built.audioMix
      output.audioTimePitchAlgorithm = .spectral
      output.alwaysCopiesSampleData = false
      let input = AVAssetWriterInput(
        mediaType: .audio,
        outputSettings: request.wav
          ? [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
          ]
          : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
          ])
      pumps.append(Pump(output, input))
    }
    guard !pumps.isEmpty else { throw mediaError("invalid", "This edit can’t be exported.") }
    for pump in pumps {
      guard reader.canAdd(pump.output), writer.canAdd(pump.input) else {
        throw mediaError("encode", "This phone can’t encode at these settings. Try a lower resolution.")
      }
      reader.add(pump.output)
      pump.input.expectsMediaDataInRealTime = false
      writer.add(pump.input)
    }
    guard writer.startWriting() else { throw EncodeFailure(writer.error) }
    guard reader.startReading() else {
      writer.cancelWriting()
      throw DecodeFailure(reader.error)
    }
    writer.startSession(atSourceTime: .zero)

    await withTaskCancellationHandler {
      await withTaskGroup(of: Void.self) { group in
        for (i, pump) in pumps.enumerated() {
          group.addTask {
            await pump.run { time in
              // The picture takes nearly all of the time.
              if i == 0 { progress(min(1, max(0, time.seconds / total.seconds))) }
            }
          }
        }
      }
    } onCancel: {
      pumps.forEach { $0.cancel() }
    }
    if Task.isCancelled {
      reader.cancelReading()
      writer.cancelWriting()
      throw CancellationError()
    }
    if reader.status == .failed {
      writer.cancelWriting()
      throw DecodeFailure(reader.error)
    }
    if writer.status == .failed {
      reader.cancelReading()
      throw EncodeFailure(writer.error)
    }
    writer.endSession(atSourceTime: total)
    await writer.finishWriting()
    if writer.status != .completed { throw EncodeFailure(writer.error) }
  }

  /// Moves one track from the reader to the writer.
  private final class Pump: @unchecked Sendable {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "freeedit.export", qos: .userInitiated)
    private var cancelled = false
    private var completion: CheckedContinuation<Void, Never>?
    private var finished = false

    private func finish() {
      guard !finished, let done = completion else { return }
      finished = true
      completion = nil
      input.markAsFinished()
      done.resume()
    }

    init(_ output: AVAssetReaderOutput, _ input: AVAssetWriterInput) {
      self.output = output
      self.input = input
    }

    func cancel() { queue.async { self.cancelled = true; self.finish() } }

    func run(_ progress: @escaping (CMTime) -> Void) async {
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        queue.async { [self] in
          completion = done
          if cancelled { finish(); return }
          var told = 0.0
          input.requestMediaDataWhenReady(on: queue) { [self] in
            while input.isReadyForMoreMediaData, !finished {
              let more = autoreleasepool { () -> Bool in
                guard !cancelled, let buffer = output.copyNextSampleBuffer() else { return false }
                let time = CMSampleBufferGetPresentationTimeStamp(buffer)
                if CACurrentMediaTime() - told > 0.25 {
                  told = CACurrentMediaTime()
                  progress(time)
                }
                return input.append(buffer)
              }
              if !more { finish() }
            }
          }
        }
      }
    }
  }

  private struct DecodeFailure: Error {
    let cause: Error?
    init(_ cause: Error?) { self.cause = cause }
  }
  private struct EncodeFailure: Error {
    let cause: Error?
    init(_ cause: Error?) { self.cause = cause }
  }

  /// Puts videos in Photos. Sound, and videos when Photos isn't allowed, go to the Files app.
  private static func save(_ file: URL, audioOnly: Bool) async throws -> (uri: String, place: String) {
    let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
    if !audioOnly, status == .authorized || status == .limited {
      do {
        try await PHPhotoLibrary.shared().performChanges {
          PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
        }
      } catch {
        throw mediaError("save", "The video could not be saved to Photos.")
      }
      return (Folder.exports.uri(file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent), "Saved to Photos")
    }
    return (try toFiles(file), "Saved to the Files app, under FreeEdit")
  }

  /// Moves a file to the folder shown in the Files app, without replacing anything there.
  static func toFiles(_ file: URL) throws -> String {
    let folder = Folder.documents.url
    let name = file.deletingPathExtension().lastPathComponent
    var target = folder.appendingPathComponent(file.lastPathComponent)
    var n = 2
    while FileManager.default.fileExists(atPath: target.path) {
      target = folder.appendingPathComponent("\(name) (\(n)).\(file.pathExtension)")
      n += 1
    }
    do {
      try FileManager.default.moveItem(at: file, to: target)
    } catch {
      throw mediaError("save", "The file could not be saved to your phone.")
    }
    return Folder.documents.uri(target.lastPathComponent)
  }

  private func failure(_ jobId: String, _ code: String, _ message: String) -> ExportEvent {
    ExportEngine.failure(jobId, code, message)
  }

  private static func failure(_ jobId: String, _ code: String, _ message: String) -> ExportEvent {
    ExportEvent(jobId: jobId, phase: .failed, errorCode: code, message: message)
  }

  private static func describe(_ error: Error, _ jobId: String) -> ExportEvent {
    if let known = error as? PigeonError {
      return failure(jobId, known.code, known.message ?? "The export stopped unexpectedly.")
    }
    let cause = (error as? DecodeFailure)?.cause ?? (error as? EncodeFailure)?.cause ?? error
    if MediaHostImpl.freeSpace() < 20_000_000 || (cause as? AVError)?.code == .diskFull {
      return failure(jobId, "storage", "Your device ran out of storage.")
    }
    if error is DecodeFailure { return failure(jobId, "decode", "This phone can’t play or draw one of the clips.") }
    if error is EncodeFailure {
      return failure(jobId, "encode", "This phone can’t encode at these settings. Try a lower resolution.")
    }
    return failure(jobId, "unknown", "The export stopped unexpectedly (\((cause as NSError).code)).")
  }
}
