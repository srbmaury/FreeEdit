import AVFoundation

/// An edit plan as something AVFoundation can play and export.
struct BuiltPlan {
  let composition: AVMutableComposition
  let audioMix: AVMutableAudioMix
  /// Nil when there is only sound.
  let videoComposition: AVMutableVideoComposition?
  let durationUs: Int64
  fileprivate let clips: [PlanFrames.Layer]
  fileprivate let presenter: PresenterTrack?

  /// The same clips with other texts and marks.
  func redrawn(_ plan: EditPlan, size: CGSize) -> AVMutableVideoComposition? {
    guard let videoComposition else { return nil }
    return PlanBuilder.frames(plan, clips: clips, presenter: presenter, size: size, frameDuration: videoComposition.frameDuration)
  }
}

/// The second video's place in the composition.
struct PresenterTrack {
  let id: CMPersistentTrackID
  let naturalSize: CGSize
  let turn: CGAffineTransform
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
    let ends = SoundEnds(
      fadeInUs: plan.fadeInUs, fadeOutUs: plan.fadeOutUs,
      totalUs: plan.clips.reduce(0) { $0 + $1.lengthUs - $1.fadeUs })
    let noisy = Double(plan.clips.filter { $0.hasAudio && ($0.noiseKept != nil || plan.levelSpeech) }.count)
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
        if clip.noiseKept != nil || plan.levelSpeech {
          let done = cleaned
          source = try await NoiseRemover.clean(clip.uri, inUs: clip.inUs, outUs: clip.outUs, keep: clip.noiseKept, level: plan.levelSpeech) {
            progress((done + $0) / noisy)
          }
          cleaned += 1
          range = (0, clip.outUs - clip.inUs)
        }
        if let track = source.tracks(withMediaType: .audio).first {
          try sounds[on].add(track, inUs: range.0, outUs: range.1, startUs: start, lengthUs: length)
          sounds[on].volume(
            clip.volume, startUs: start, endUs: start + length, fadeIn: clip.fadeUs, fadeOut: fadeOut, ends,
            envelope: doubles(clip.envelope))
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
      lane.volume(n.volume, startUs: n.startUs, endUs: n.startUs + n.durationUs, fadeIn: 0, fadeOut: cut, ends)
    }

    var presenter: PresenterTrack?
    if let p = plan.presenter {
      let asset = try await MediaFiles.open(p.uri)
      let length = p.outUs - p.inUs
      if video {
        guard let track = asset.tracks(withMediaType: .video).first else {
          throw mediaError("decode", "This phone can’t decode the presenter’s video.")
        }
        let id = try Lane(composition, .video)
          .add(track, inUs: p.inUs, outUs: p.outUs, startUs: p.startUs, lengthUs: length)
        presenter = PresenterTrack(id: id, naturalSize: track.naturalSize, turn: track.preferredTransform)
      }
      if p.hasAudio, plan.hasAudio, let track = asset.tracks(withMediaType: .audio).first {
        let lane = Lane(composition, .audio)
        spoken.append(lane)
        try lane.add(track, inUs: p.inUs, outUs: p.outUs, startUs: p.startUs, lengthUs: length)
        lane.volume(p.volume, startUs: p.startUs, endUs: p.startUs + length, fadeIn: 0, fadeOut: 0, ends)
      }
    }

    let mix = AVMutableAudioMix()
    mix.inputParameters = (sounds + spoken).compactMap { $0.parameters }
    let rate = min(Double(maxFps), max(1, fps.rounded(.up)))
    return BuiltPlan(
      composition: composition, audioMix: mix,
      videoComposition: video
        ? frames(
          plan, clips: layers, presenter: presenter, size: size,
          frameDuration: CMTime(value: 1, timescale: CMTimeScale(rate)))
        : nil,
      durationUs: start, clips: layers, presenter: presenter)
  }

  fileprivate static func frames(
    _ plan: EditPlan, clips: [PlanFrames.Layer], presenter: PresenterTrack?, size: CGSize, frameDuration: CMTime
  ) -> AVMutableVideoComposition {
    let drawing = PlanDrawing(texts: plan.texts, marks: plan.marks, zooms: plan.zooms, size: size)
    let backdrop = plan.backdrop.map { Backdrop($0, scale: size.width / Double(max(1, plan.width))) }
    let background = plan.background.map(Background.init)
    var second: PresenterLayer?
    if let p = plan.presenter, let presenter {
      second = PresenterLayer(p, track: presenter.id, naturalSize: presenter.naturalSize, turn: presenter.turn)
    }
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
            drawing: drawing, backdrop: backdrop, background: background, presenter: second))
      }
      if i > 0 { add(layer.startUs, solo, under: clips[i - 1]) }
      add(solo, end, under: nil)
    }
    let result = AVMutableVideoComposition()
    result.customVideoCompositorClass = PlanCompositor.self
    result.renderSize = backdrop?.size ?? size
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

    func volume(
      _ value: Double, startUs: Int64, endUs: Int64, fadeIn: Int64, fadeOut: Int64, _ ends: SoundEnds,
      envelope: [Double] = []
    ) {
      /// Times from the start, and the volume then.
      let points = stride(from: 0, to: envelope.count - 1, by: 2).map {
        (us: startUs + Int64(envelope[$0].rounded()), volume: envelope[$0 + 1])
      }
      func level(_ us: Int64) -> Double {
        guard let next = points.firstIndex(where: { $0.us > us }) else { return points.last?.volume ?? 1 }
        guard next > 0 else { return points[0].volume }
        let a = points[next - 1], b = points[next]
        return a.volume + (b.volume - a.volume) * Double(us - a.us) / Double(b.us - a.us)
      }
      func volume(_ us: Int64) -> Float {
        let appeared = fadeIn > 0 ? Double(us - startUs) / Double(fadeIn) : 1
        let left = fadeOut > 0 ? Double(endUs - us) / Double(fadeOut) : 1
        return Float(value * min(max(min(appeared, left), 0), 1) * ends.volume(us) * level(us))
      }
      // The volume moves in a straight line between these, except where two fades meet.
      let fades = [startUs, startUs + fadeIn, endUs - fadeOut, endUs, ends.fadeInUs, ends.totalUs - ends.fadeOutUs]
      let corners = Set(fades + points.map(\.us)).filter { $0 >= startUs && $0 <= endUs }.sorted()
      for (from, to) in zip(corners, corners.dropFirst()) {
        if volume(from) == volume(to), volume((from + to) / 2) == volume(from) {
          parameters?.setVolume(volume(from), at: CMTime(microseconds: from))
          continue
        }
        let steps: Int64 = to - from > 80_000 ? 8 : 1
        for i in 0..<steps {
          let a = from + (to - from) * i / steps, b = from + (to - from) * (i + 1) / steps
          parameters?.setVolumeRamp(
            fromStartVolume: volume(a), toEndVolume: volume(b), timeRange: CMTimeRange(startUs: a, endUs: b))
        }
      }
    }
  }
}

/// How all sound appears at the start and disappears at the end of the project.
private struct SoundEnds {
  let fadeInUs: Int64, fadeOutUs: Int64, totalUs: Int64

  func volume(_ us: Int64) -> Double {
    let appeared = fadeInUs > 0 ? Double(us) / Double(fadeInUs) : 1
    let left = fadeOutUs > 0 ? Double(totalUs - us) / Double(fadeOutUs) : 1
    return min(max(min(appeared, left), 0), 1)
  }
}

extension PlanClip {
  var lengthUs: Int64 { Int64((Double(outUs - inUs) / speed).rounded()) }
}
