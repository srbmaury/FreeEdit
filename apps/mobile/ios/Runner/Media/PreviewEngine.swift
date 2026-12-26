import AVFoundation
import Flutter

/// The latest picture of the player, for Flutter to draw.
private final class PreviewTexture: NSObject, FlutterTexture {
  private let lock = NSLock()
  private var latest: CVPixelBuffer?

  func set(_ buffer: CVPixelBuffer?) {
    lock.lock()
    latest = buffer
    lock.unlock()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    return latest.map { Unmanaged.passRetained($0) }
  }
}

/// Plays the edit plan into a Flutter texture. Main thread only. Crossfades are
/// part of the picture, so the second texture that Android needs is never shown.
final class PreviewEngine: NSObject {
  private let registry: FlutterTextureRegistry
  private let emit: (PreviewState) -> Void
  private let texture = PreviewTexture()
  private let id: Int64
  private let player = AVPlayer()
  private var output: AVPlayerItemVideoOutput?
  private var link: CADisplayLink?
  private var watching: [NSKeyValueObservation] = []
  private var ending: NSObjectProtocol?

  private var plan: EditPlan?
  private var built: BuiltPlan?
  private var loading: Task<Void, Never>?
  private var round = 0
  private var positionUs: Int64 = 0
  private var wantsToPlay = false
  /// Whether the player has really started since it was last told to.
  private var started = false
  private var ended = false
  private var error: String?
  /// Where the player has been told to go, until it gets there.
  private var target: Int64?
  private var seeking = false
  private var last: PreviewState?

  var textures: PreviewTextures { PreviewTextures(picture: id, fading: id) }

  init(_ registry: FlutterTextureRegistry, emit: @escaping (PreviewState) -> Void) {
    self.registry = registry
    self.emit = emit
    id = registry.register(texture)
    super.init()
    player.actionAtItemEnd = .pause
    // Meant for streaming. With files on the phone it can wait forever.
    player.automaticallyWaitsToMinimizeStalling = false
    watching.append(player.observe(\.timeControlStatus) { [weak self] _, _ in self?.reportSoon() })
    let link = CADisplayLink(target: Weak(self), selector: #selector(Weak.tick))
    link.preferredFramesPerSecond = 60
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  /// A display link keeps its target, which would keep the engine alive.
  private final class Weak: NSObject {
    weak var engine: PreviewEngine?
    init(_ engine: PreviewEngine) { self.engine = engine }
    @objc func tick(_ link: CADisplayLink) { engine?.tick(link) }
  }

  func set(_ next: EditPlan, atUs: Int64) {
    let before = plan
    plan = next
    error = nil
    positionUs = atUs
    // Moving a text or a shape only changes what is drawn on top.
    if let before, let built, let item = player.currentItem, loading == nil, sameClips(before, next) {
      item.videoComposition = built.redrawn(next, size: size(next))
      go(to: atUs)
      return
    }
    load()
  }

  private func sameClips(_ a: EditPlan, _ b: EditPlan) -> Bool {
    a.clips == b.clips && a.narrations == b.narrations && a.width == b.width && a.height == b.height
      && a.fill == b.fill && a.hasVideo == b.hasVideo && a.hasAudio == b.hasAudio
      && samePresenter(a.presenter, b.presenter)
      && a.levelSpeech == b.levelSpeech && a.fadeInUs == b.fadeInUs && a.fadeOutUs == b.fadeOutUs
  }

  /// Whether only its place or look changed.
  private func samePresenter(_ a: PlanPresenter?, _ b: PlanPresenter?) -> Bool {
    a?.uri == b?.uri && a?.startUs == b?.startUs && a?.inUs == b?.inUs && a?.outUs == b?.outUs
      && a?.hasAudio == b?.hasAudio && a?.volume == b?.volume
  }

  /// The texture never needs more pixels than a phone screen shows.
  private func size(_ plan: EditPlan) -> CGSize {
    let scale = min(1, 1080 / Double(max(1, min(plan.width, plan.height))))
    func even(_ value: Int64) -> Double { max(2, (Double(value) * scale / 2).rounded() * 2) }
    return CGSize(width: even(plan.width), height: even(plan.height))
  }

  private func load() {
    guard let plan else { return }
    round += 1
    let round = round
    loading?.cancel()
    let size = size(plan)
    loading = Task { [weak self] in
      let result: Result<BuiltPlan, Error>
      do {
        result = .success(try await PlanBuilder.build(plan, size: size, maxFps: 60))
      } catch {
        result = .failure(error)
      }
      await MainActor.run {
        guard let self, self.round == round else { return }
        self.loading = nil
        switch result {
        case .success(let built): self.show(built)
        case .failure(let error): self.fail(error)
        }
      }
    }
    report()
  }

  private func show(_ next: BuiltPlan) {
    built = next
    // Texts may have changed while the clips were loading.
    let item = AVPlayerItem(asset: next.composition)
    item.audioMix = next.audioMix
    item.audioTimePitchAlgorithm = .spectral
    if let plan, next.videoComposition != nil { item.videoComposition = next.redrawn(plan, size: size(plan)) }
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferMetalCompatibilityKey as String: true,
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ])
    item.add(output)
    self.output = output
    watching = Array(watching.prefix(1))  // Only the player's.
    watching.append(
      item.observe(\.status) { [weak self] item, _ in
        DispatchQueue.main.async {
          guard let self, item === self.player.currentItem, item.status == .failed else { return }
          self.fail(item.error ?? mediaError("unknown", ""))
        }
      })
    if let ending { NotificationCenter.default.removeObserver(ending) }
    ending = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      self.wantsToPlay = false
      self.started = false
      self.ended = true
      self.positionUs = self.built?.durationUs ?? self.positionUs
      self.report()
    }
    seeking = false
    player.replaceCurrentItem(with: item)
    go(to: positionUs)
    if wantsToPlay { start() }
    report()
  }

  private func fail(_ error: Error) {
    if error is CancellationError { return }
    let reason = (error as? PigeonError)?.message ?? error.localizedDescription
    self.error = "The preview could not start. \(reason)".trimmingCharacters(in: .whitespaces)
    unload()
    wantsToPlay = false
    report()
  }

  private func start() {
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    try? AVAudioSession.sharedInstance().setActive(true)
    started = false
    player.play()
  }

  func play() {
    wantsToPlay = true
    started = false
    if ended { go(to: 0) }
    if player.currentItem == nil {
      if loading == nil { load() }
    } else if loading == nil {
      start()
    }
    report()
  }

  func pause() {
    wantsToPlay = false
    started = false
    player.pause()
    report()
  }

  func seek(_ us: Int64) { go(to: us) }

  private func go(to us: Int64) {
    positionUs = max(0, min(us, built?.durationUs ?? us))
    ended = false
    target = positionUs
    seekNext()
    report()
  }

  /// One seek at a time: starting another cancels the first, so while dragging nothing would show.
  private func seekNext() {
    guard !seeking, let to = target, let item = player.currentItem else { return }
    seeking = true
    // The very end has no frame of its own.
    let shown = min(to, max(0, (built?.durationUs ?? to) - 1000))
    item.seek(to: CMTime(microseconds: shown), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self, item === self.player.currentItem else { return }
        self.seeking = false
        if self.target == to { self.target = nil } else { self.seekNext() }
        self.report()
      }
    }
  }

  private func tick(_ link: CADisplayLink) {
    if let output {
      let time = output.itemTime(forHostTime: link.targetTimestamp)
      if output.hasNewPixelBuffer(forItemTime: time),
        let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
      {
        texture.set(buffer)
        registry.textureFrameAvailable(id)
      }
    }
    if player.timeControlStatus == .playing { report() }
  }

  private func reportSoon() { DispatchQueue.main.async { [weak self] in self?.report() } }

  private func report() {
    let playing = player.timeControlStatus == .playing && wantsToPlay
    if player.currentItem != nil, target == nil, !ended, loading == nil, player.rate != 0 {
      positionUs = min(max(0, player.currentTime().microseconds), built?.durationUs ?? .max)
    }
    // Stopped from outside, for example by a phone call.
    if player.timeControlStatus == .playing { started = true }
    if started, wantsToPlay, loading == nil, player.timeControlStatus == .paused {
      wantsToPlay = false
      started = false
    }
    let state = PreviewState(
      positionUs: positionUs, playing: playing,
      buffering: loading != nil || player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
      ended: ended, error: error, fade: 0)
    if state == last { return }
    last = state
    emit(state)
  }

  private func unload() {
    round += 1
    loading?.cancel()
    loading = nil
    player.replaceCurrentItem(with: nil)
    output = nil
    built = nil
    target = nil
    seeking = false
  }

  /// Frees the decoders so an export can use them.
  func suspend() {
    wantsToPlay = false
    unload()
    report()
  }

  func release() {
    link?.invalidate()
    link = nil
    if let ending { NotificationCenter.default.removeObserver(ending) }
    watching = []
    unload()
    registry.unregisterTexture(id)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
