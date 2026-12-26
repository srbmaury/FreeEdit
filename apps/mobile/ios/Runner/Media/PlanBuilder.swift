import AVFoundation

/// An edit plan as something AVFoundation can play and export.
struct BuiltPlan {
  let composition: AVMutableComposition
  let audioMix: AVMutableAudioMix
  /// Nil when there is only sound.
  let videoComposition: AVMutableVideoComposition?
  let durationUs: Int64
  fileprivate let clips: [PlanFrames.Layer]

  /// The same clips with other texts and marks.
  func redrawn(_ plan: EditPlan, size: CGSize) -> AVMutableVideoComposition? {
    guard let videoComposition else { return nil }
    return PlanBuilder.frames(plan, clips: clips, size: size, frameDuration: videoComposition.frameDuration)
  }
}

/// Turns an edit plan into the one composition used by both preview and export.
enum PlanBuilder {
  static func build(
    _ plan: EditPlan, size: CGSize, maxFps: Int64, audioOnly: Bool = false,
    progress: @escaping (Double) -> Void = { _ in }
  ) async throws -> BuiltPlan {
    guard !plan.clips.isEmpty else { throw mediaError("invalid", "Nothing to play") }
    let video = plan.hasVideo && !audioOnly
    let composition = AVMutableComposition()
    // Clips in a crossfade overlap, so a clip that fades in goes on the other track.
    let pictures = [Lane(composition, .video), Lane(composition, .video)]
    let sounds = [Lane(composition, .audio), Lane(composition, .audio)]
    var layers: [PlanFrames.Layer] = []
    var fps = 0.0
    var start: Int64 = 0
    var on = 0
    let noisy = Double(plan.clips.filter { $0.hasAudio && $0.noiseKept != nil }.count)
    var cleaned = 0.0

    for (i, clip) in plan.clips.enumerated() {
      try Task.checkCancellation()
      let fadeOut = i + 1 < plan.clips.count ? plan.clips[i + 1].fadeUs : 0
      start -= clip.fadeUs
      if clip.fadeUs > 0 { on = 1 - on }
      let length = clip.lengthUs
      let asset = try await MediaFiles.open(clip.uri)
      if video {
        guard let track = asset.tracks(withMediaType: .video).first else {
          throw mediaError("decode", "This phone can’t decode one of the clips.")
        }
        let id = try pictures[on].add(track, inUs: clip.inUs, outUs: clip.outUs, startUs: start, lengthUs: length)
        layers.append(PlanFrames.Layer(clip: clip, index: i, track: id, source: track, startUs: start))
        fps = max(fps, Double(track.nominalFrameRate) * clip.speed)
      }
      if clip.hasAudio && plan.hasAudio {
        var source = asset
        var range = (clip.inUs, clip.outUs)
        if let keep = clip.noiseKept {
          let done = cleaned
          source = try await NoiseRemover.clean(clip.uri, inUs: clip.inUs, outUs: clip.outUs, keep: keep) {
            progress((done + $0) / noisy)
          }
          cleaned += 1
          range = (0, clip.outUs - clip.inUs)
        }
        if let track = source.tracks(withMediaType: .audio).first {
          try sounds[on].add(track, inUs: range.0, outUs: range.1, startUs: start, lengthUs: length)
          sounds[on].volume(
            clip.volume, startUs: start, endUs: start + length, fadeIn: clip.fadeUs, fadeOut: fadeOut)
        }
      }
      start += length
    }

    // Narration that overlaps needs a track each.
    var spoken: [Lane] = []
    for n in plan.narrations.sorted(by: { $0.startUs < $1.startUs }) where plan.hasAudio {
      let asset = try await MediaFiles.open(n.uri)
      guard let track = asset.tracks(withMediaType: .audio).first else {
        throw mediaError("missing", "FreeEdit can no longer open one of the original files.")
      }
      var lane: Lane! = spoken.first { $0.endUs <= n.startUs }
      if lane == nil {
        lane = Lane(composition, .audio)
        spoken.append(lane)
      }
      try lane.add(track, inUs: 0, outUs: n.durationUs, startUs: n.startUs, lengthUs: n.durationUs)
      // Cut off by the end of the project.
      let cut = n.durationUs < n.sourceDurationUs ? min(50_000, n.durationUs) : 0
      lane.volume(n.volume, startUs: n.startUs, endUs: n.startUs + n.durationUs, fadeIn: 0, fadeOut: cut)
    }

    let mix = AVMutableAudioMix()
    mix.inputParameters = (sounds + spoken).compactMap { $0.parameters }
    let rate = min(Double(maxFps), max(1, fps.rounded(.up)))
    return BuiltPlan(
      composition: composition, audioMix: mix,
      videoComposition: video
        ? frames(plan, clips: layers, size: size, frameDuration: CMTime(value: 1, timescale: CMTimeScale(rate)))
        : nil,
      durationUs: start, clips: layers)
  }

  fileprivate static func frames(
    _ plan: EditPlan, clips: [PlanFrames.Layer], size: CGSize, frameDuration: CMTime
  ) -> AVMutableVideoComposition {
    let drawing = PlanDrawing(texts: plan.texts, marks: plan.marks, zooms: plan.zooms, size: size)
    var instructions: [PlanFrames] = []
    for (i, layer) in clips.enumerated() {
      let clip = layer.clip
      let solo = layer.startUs + clip.fadeUs
      let end = layer.startUs + clip.lengthUs - (i + 1 < clips.count ? clips[i + 1].clip.fadeUs : 0)
      func add(_ from: Int64, _ to: Int64, under: PlanFrames.Layer?) {
        guard to > from else { return }
        instructions.append(
          PlanFrames(
            range: CMTimeRange(startUs: from, endUs: to), main: layer, under: under, fill: plan.fill,
            drawing: drawing))
      }
      if i > 0 { add(layer.startUs, solo, under: clips[i - 1]) }
      add(solo, end, under: nil)
    }
    let result = AVMutableVideoComposition()
    result.customVideoCompositorClass = PlanCompositor.self
    result.renderSize = size
    result.frameDuration = frameDuration
    // Asks for HDR recordings to be converted to ordinary colours.
    result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
    result.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
    result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    result.instructions = instructions
    return result
  }

  /// A track of the composition that fills the time between its parts.
  private final class Lane {
    private let composition: AVMutableComposition
    private let type: AVMediaType
    private var track: AVMutableCompositionTrack?
    private(set) var parameters: AVMutableAudioMixInputParameters?
    private(set) var endUs: Int64 = 0

    init(_ composition: AVMutableComposition, _ type: AVMediaType) {
      self.composition = composition
      self.type = type
    }

    @discardableResult
    func add(
      _ source: AVAssetTrack, inUs: Int64, outUs: Int64, startUs: Int64, lengthUs: Int64
    ) throws -> CMPersistentTrackID {
      if track == nil {
        track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
        if type == .audio { parameters = AVMutableAudioMixInputParameters(track: track) }
      }
      guard let track else { throw mediaError("invalid", "This edit has too many tracks.") }
      // Picture and sound of a recording rarely start and end together.
      let has = source.timeRange
      let from = max(inUs, has.start.microseconds)
      let to = min(outUs, has.end.microseconds)
      if to > from {
        let speed = Double(outUs - inUs) / Double(lengthUs)
        let at = startUs + Int64((Double(from - inUs) / speed).rounded())
        let until = to == outUs ? startUs + lengthUs : startUs + Int64((Double(to - inUs) / speed).rounded())
        let last = track.segments.last?.timeMapping.target.end ?? .zero
        let start = CMTime(microseconds: at)
        if last < start { track.insertEmptyTimeRange(CMTimeRange(start: last, end: start)) }
        let range = CMTimeRange(startUs: from, endUs: to)
        try track.insertTimeRange(range, of: source, at: start)
        if until - at != to - from, until > at {
          track.scaleTimeRange(
            CMTimeRange(start: start, duration: range.duration), toDuration: CMTime(microseconds: until - at))
        }
      }
      endUs = startUs + lengthUs
      return track.trackID
    }

    func volume(_ value: Double, startUs: Int64, endUs: Int64, fadeIn: Int64, fadeOut: Int64) {
      let v = Float(value)
      if fadeIn > 0 {
        parameters?.setVolumeRamp(
          fromStartVolume: 0, toEndVolume: v, timeRange: CMTimeRange(startUs: startUs, endUs: startUs + fadeIn))
      } else {
        parameters?.setVolume(v, at: CMTime(microseconds: startUs))
      }
      if fadeOut > 0 {
        parameters?.setVolumeRamp(
          fromStartVolume: v, toEndVolume: 0, timeRange: CMTimeRange(startUs: endUs - fadeOut, endUs: endUs))
      }
    }
  }
}

extension PlanClip {
  var lengthUs: Int64 { Int64((Double(outUs - inUs) / speed).rounded()) }
}
