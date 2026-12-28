import AVFoundation
import CoreImage
import Flutter
import ImageIO
import UIKit

/// What to draw during one part of the project.
final class PlanFrames: NSObject, AVVideoCompositionInstructionProtocol {
  /// One clip's picture.
  final class Layer {
    let clip: PlanClip
    let index: Int
    let track: CMPersistentTrackID
    let naturalSize: CGSize
    let turn: CGAffineTransform
    let startUs: Int64

    init(clip: PlanClip, index: Int, track: CMPersistentTrackID, source: AVAssetTrack, startUs: Int64) {
      self.clip = clip
      self.index = index
      self.track = track
      naturalSize = source.naturalSize
      turn = source.preferredTransform
      self.startUs = startUs
    }
  }

  let timeRange: CMTimeRange
  let enablePostProcessing = false
  let containsTweening = true
  let requiredSourceTrackIDs: [NSValue]?
  let passthroughTrackID = kCMPersistentTrackID_Invalid
  let main: Layer
  /// The clip that is disappearing.
  let under: Layer?
  let fill: Bool
  let drawing: PlanDrawing
  let backdrop: Backdrop?
  let background: Background?
  let presenter: PresenterLayer?

  init(
    range: CMTimeRange, main: Layer, under: Layer?, fill: Bool, drawing: PlanDrawing, backdrop: Backdrop?,
    background: Background?, presenter: PresenterLayer?
  ) {
    self.backdrop = backdrop
    self.background = background
    self.presenter = presenter
    timeRange = range
    self.main = main
    self.under = under
    self.fill = fill
    self.drawing = drawing
    requiredSourceTrackIDs = [main.track, under?.track, presenter?.track].compactMap { $0.map { NSNumber(value: $0) } }
  }
}

/// Draws every frame of the preview and the export.
final class PlanCompositor: NSObject, AVVideoCompositing {
  private static let format: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferMetalCompatibilityKey as String: true,
    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
  ]
  // Colours are mixed as they are stored, like on Android.
  private static let context = CIContext(options: [
    .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false,
  ])

  let sourcePixelBufferAttributes: [String: Any]? = PlanCompositor.format
  let requiredPixelBufferAttributesForRenderContext: [String: Any] = PlanCompositor.format
  private let queue = DispatchQueue(label: "freeedit.compositor", qos: .userInitiated)
  private let lock = NSLock()
  private var cancelling = 0
  /// The latest picture of each clip, shown when a recording's sound outlasts it.
  private var latest: [Int: CVPixelBuffer] = [:]
  private var latestPresenter: CVPixelBuffer?
  private var people: [Int: (finder: PersonFinder, us: Int64)] = [:]
  private var small: CVPixelBuffer?

  func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}

  private var round: Int {
    lock.lock()
    defer { lock.unlock() }
    return cancelling
  }

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    let asked = round
    queue.async { [self] in
      if asked != round { return request.finishCancelledRequest() }
      autoreleasepool {
        do {
          request.finish(withComposedVideoFrame: try draw(request))
        } catch {
          request.finish(with: error)
        }
      }
    }
  }

  func cancelAllPendingVideoCompositionRequests() {
    lock.lock()
    cancelling += 1
    lock.unlock()
  }

  private struct Failure: Error {}
  private var pool: (size: CGSize, pool: CVPixelBufferPool)?

  private func draw(_ request: AVAsynchronousVideoCompositionRequest) throws -> CVPixelBuffer {
    guard let frames = request.videoCompositionInstruction as? PlanFrames,
      let output = request.renderContext.newPixelBuffer()
    else { throw Failure() }
    let us = request.compositionTime.microseconds
    let canvas = CGRect(origin: .zero, size: frames.drawing.size)
    let shown = [frames.main.index, frames.under?.index].compactMap { $0 }
    latest = latest.filter { shown.contains($0.key) }

    var image = picture(frames.main, request, frames.fill, canvas)
    if let under = frames.under {
      let appeared = Double(us - frames.main.startUs) / Double(frames.main.clip.fadeUs)
      image = picture(under, request, frames.fill, canvas).applyingFilter(
        "CIDissolveTransition",
        parameters: ["inputTargetImage": image, "inputTime": min(max(appeared, 0), 1)]
      ).cropped(to: canvas)
    }

    if let background = frames.background {
      let area = background.area(canvas)
      let part = image.cropped(to: area)
        .transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY))
      let whole = CGRect(origin: .zero, size: area.size)
      image = try background.behind(part, person(0, in: part, us), whole)
        .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY))
        .composited(over: image).cropped(to: canvas)
    }
    if let presenter = frames.presenter {
      let frame = request.sourceFrame(byTrackID: presenter.track)
      if let frame { latestPresenter = frame }
      if presenter.shows(us), let frame = frame ?? latestPresenter {
        let whole = upright(plain(frame), presenter.naturalSize, presenter.turn)
        let mask = presenter.plan.effect == "original" ? nil : try person(1, in: whole, us)
        image = try presenter.over(image, whole, mask, us)
      }
    }

    // Hidden areas first, so shapes and text stay readable on top of them. Zooming
    // comes after both, so what is hidden stays hidden and shapes stay in place.
    let hidden = frames.drawing.hidden(at: us)
    if !hidden.isEmpty {
      let covered = try frames.backdrop == nil ? request.renderContext.newPixelBuffer() : buffer(canvas.size)
      guard let covered else { throw Failure() }
      try render(image, to: covered, canvas)
      try PlanDrawing.hide(hidden, in: covered)
      image = plain(covered)
    }
    if let shapes = try frames.drawing.shapes(at: us) { image = shapes.composited(over: image) }
    if let zoom = frames.drawing.zoom(at: us) {
      image = image.clampedToExtent().transformed(by: zoom).cropped(to: canvas)
    }
    if let texts = frames.drawing.texts(at: us) { image = texts.composited(over: image) }
    if let backdrop = frames.backdrop {
      try render(backdrop.around(image, canvas), to: output, CGRect(origin: .zero, size: backdrop.size))
      return output
    }
    try render(image, to: output, canvas)
    return output
  }

  /// Buffers of the picture's own size, for when the output has another.
  private func buffer(_ size: CGSize) throws -> CVPixelBuffer? {
    if pool?.size != size {
      var made: CVPixelBufferPool?
      let settings: [CFString: Any] = [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Int(size.width),
        kCVPixelBufferHeightKey: Int(size.height), kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        kCVPixelBufferMetalCompatibilityKey: true,
      ]
      CVPixelBufferPoolCreate(nil, nil, settings as CFDictionary, &made)
      guard let made else { throw Failure() }
      pool = (size, made)
    }
    var result: CVPixelBuffer?
    if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool.pool, &result) }
    return result
  }

  /// Where people are in a picture that starts at zero. [video] tells the two videos apart.
  private func person(_ video: Int, in image: CIImage, _ us: Int64) throws -> CIImage {
    let side = CGFloat(PersonFinder.side)
    let finder = people[video]?.finder ?? PersonFinder()
    guard let finder, let small = small ?? PlanCompositor.square(PersonFinder.side) else { throw Failure() }
    self.small = small
    let kx = side / image.extent.width, ky = side / image.extent.height
    let shrunk = image.clampedToExtent()
      .transformed(by: CGAffineTransform(scaleX: kx, y: ky), highQualityDownsample: true)
    try render(shrunk, to: small, CGRect(x: 0, y: 0, width: side, height: side))
    CVPixelBufferLockBaseAddress(small, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
    guard let pixels = CVPixelBufferGetBaseAddress(small) else { throw Failure() }
    let last = people[video]?.us ?? .min / 2
    let found = finder.find(
      pixels.assumingMemoryBound(to: UInt8.self), bytesPerRow: CVPixelBufferGetBytesPerRow(small),
      fresh: us <= last || us - last > 200_000)
    people[video] = (finder, us)
    let mask = CIImage(
      bitmapData: found, bytesPerRow: PersonFinder.side, size: CGSize(width: side, height: side), format: .L8,
      colorSpace: nil)
    return mask.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 1 / kx, y: 1 / ky))
      .cropped(to: image.extent)
  }

  private static func square(_ side: Int) -> CVPixelBuffer? {
    var result: CVPixelBuffer?
    CVPixelBufferCreate(nil, side, side, kCVPixelFormatType_32BGRA, format as CFDictionary, &result)
    return result
  }

  /// The right way up, with its lower left corner at zero.
  private func upright(_ image: CIImage, _ size: CGSize, _ turn: CGAffineTransform) -> CIImage {
    let stored = image.extent.size
    let toVideo = CGAffineTransform(
      a: size.width / stored.width, b: 0, c: 0, d: -size.height / stored.height, tx: 0, ty: size.height)
    let turned = toVideo.concatenating(turn)
    let whole = image.extent.applying(turned)
    return image.transformed(
      by: turned.concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -whole.minX, ty: whole.maxY)))
  }

  private func plain(_ buffer: CVPixelBuffer) -> CIImage {
    CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
  }

  /// Unlike CIContext.render(_:to:), this reports failures.
  private func render(_ image: CIImage, to buffer: CVPixelBuffer, _ canvas: CGRect) throws {
    let target = CIRenderDestination(pixelBuffer: buffer)
    target.colorSpace = nil
    let task = try PlanCompositor.context.startTask(toRender: image, from: canvas, to: target, at: .zero)
    _ = try task.waitUntilCompleted()
  }

  private func picture(
    _ layer: PlanFrames.Layer, _ request: AVAsynchronousVideoCompositionRequest, _ fill: Bool, _ canvas: CGRect
  ) -> CIImage {
    let black = CIImage(color: .black).cropped(to: canvas)
    if let frame = request.sourceFrame(byTrackID: layer.track) { latest[layer.index] = frame }
    guard let frame = latest[layer.index] else { return black }
    let image = plain(frame)
    let stored = image.extent.size
    // Core Image counts from the bottom, video from the top.
    let toVideo = CGAffineTransform(
      a: layer.naturalSize.width / stored.width, b: 0, c: 0, d: -layer.naturalSize.height / stored.height,
      tx: 0, ty: layer.naturalSize.height)
    let turned = toVideo.concatenating(layer.turn)
    let whole = image.extent.applying(turned)
    let clip = layer.clip
    let box = CGRect(
      x: whole.minX + clip.cropX * whole.width, y: whole.minY + clip.cropY * whole.height,
      width: clip.cropW * whole.width, height: clip.cropH * whole.height)
    let across = canvas.width / box.width, along = canvas.height / box.height
    let scale = fill ? max(across, along) : min(across, along)
    let place =
      turned
      .concatenating(CGAffineTransform(translationX: -box.midX, y: -box.midY))
      .concatenating(CGAffineTransform(scaleX: scale, y: -scale))
      .concatenating(CGAffineTransform(translationX: canvas.midX, y: canvas.midY))
    let area = box.applying(turned.inverted()).applying(place)
    // Whole pixels, so the edges stay sharp.
    let left = area.minX.rounded(), bottom = area.minY.rounded()
    let edges = CGRect(x: left, y: bottom, width: area.maxX.rounded() - left, height: area.maxY.rounded() - bottom)
    let placed = image.clampedToExtent().transformed(by: place, highQualityDownsample: scale < 0.5)
      .cropped(to: edges.intersection(canvas))
    return look(placed, layer.clip).composited(over: black)
  }

  private func look(_ image: CIImage, _ clip: PlanClip) -> CIImage {
    let k = clip.lookIntensity
    func matrix(_ r: CIVector, _ g: CIVector, _ b: CIVector) -> CIImage {
      image.applyingFilter("CIColorMatrix", parameters: ["inputRVector": r, "inputGVector": g, "inputBVector": b])
        .applyingFilter("CIColorClamp")
    }
    func tint(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
      matrix(CIVector(x: r, y: 0, z: 0, w: 0), CIVector(x: 0, y: g, z: 0, w: 0), CIVector(x: 0, y: 0, z: b, w: 0))
    }
    switch clip.look {
    case "warm": return tint(1 + 0.24 * k, 1 + 0.04 * k, 1 - 0.28 * k)
    case "cool": return tint(1 - 0.24 * k, 1 + 0.02 * k, 1 + 0.24 * k)
    case "mono":
      let (r, g, b, keep) = (0.2126 * k, 0.7152 * k, 0.0722 * k, 1 - k)
      return matrix(
        CIVector(x: r + keep, y: g, z: b, w: 0), CIVector(x: r, y: g + keep, z: b, w: 0),
        CIVector(x: r, y: g, z: b + keep, w: 0))
    default: return image
    }
  }
}

func doubles(_ list: FlutterStandardTypedData) -> [Double] {
  list.data.withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
}

/// Pictures put on videos, upright and no larger than needed.
enum Pictures {
  private static let own = "freeedit-asset:"

  /// A file, or one of the app's own backgrounds.
  static func open(_ uri: String) -> CGImage? {
    guard uri.hasPrefix(own) else { return (try? MediaFiles.url(uri)).flatMap(decode) }
    // The same as in the web editor.
    let colors: [UInt32]
    switch uri.dropFirst(own.count) {
    case "studio": colors = [0xDDE5ED, 0x9DAEC2]
    case "twilight": colors = [0x29274B, 0x9E679D]
    case "forest": colors = [0xC2D6C9, 0x43695D]
    default: return nil
    }
    let space = CGColorSpaceCreateDeviceRGB()
    let parts = colors.flatMap { c in [16, 8, 0].map { CGFloat((c >> UInt32($0)) & 0xFF) / 255 } + [1] }
    guard let gradient = CGGradient(colorSpace: space, colorComponents: parts, locations: [0, 1], count: 2)
    else { return nil }
    let size = CGSize(width: 960, height: 540)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: format).image {
      $0.cgContext.drawLinearGradient(
        gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    }.cgImage
  }

  static func decode(_ url: URL) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
      CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary)
    }
  }

  static func draw(_ size: CGSize, _ actions: (CGContext) -> Void) throws -> CIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(size: size, format: format).image { actions($0.cgContext) }
    guard let made = image.cgImage else { throw mediaError("unknown", "A picture could not be drawn.") }
    return CIImage(cgImage: made, options: [.colorSpace: NSNull()])
  }

  /// Fills the current drawing with a picture, cutting its edges.
  static func cover(_ size: CGSize, with picture: CGImage) {
    let k = max(size.width / CGFloat(picture.width), size.height / CGFloat(picture.height))
    let w = CGFloat(picture.width) * k, h = CGFloat(picture.height) * k
    UIImage(cgImage: picture).draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
  }
}

/// Blurs or replaces what is behind people.
final class Background {
  private let plan: PlanBackground
  private var picture: CIImage?

  init(_ plan: PlanBackground) { self.plan = plan }

  /// The camera's part of the picture, in whole pixels.
  func area(_ canvas: CGRect) -> CGRect {
    CGRect(
      x: (plan.areaX * canvas.width).rounded(), y: ((1 - plan.areaY - plan.areaH) * canvas.height).rounded(),
      width: max(1, (plan.areaW * canvas.width).rounded()), height: max(1, (plan.areaH * canvas.height).rounded())
    ).intersection(canvas)
  }

  func behind(_ image: CIImage, _ person: CIImage, _ canvas: CGRect) throws -> CIImage {
    let behind: CIImage
    switch plan.mode {
    case "blur":
      behind = image.clampedToExtent()
        .applyingGaussianBlur(sigma: plan.blur * min(canvas.width, canvas.height)).cropped(to: canvas)
    case "image":
      behind = try picture ?? paint(canvas)
      picture = behind
    default:
      func color(_ shift: Int64) -> CGFloat { CGFloat((plan.color >> shift) & 0xFF) / 255 }
      behind = CIImage(color: CIColor(red: color(16), green: color(8), blue: color(0))).cropped(to: canvas)
    }
    return image.applyingFilter(
      "CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: behind, kCIInputMaskImageKey: person])
  }

  private func paint(_ canvas: CGRect) throws -> CIImage {
    guard let picture = Pictures.open(plan.uri) else {
      throw mediaError("missing", "FreeEdit can no longer open one of the pictures.")
    }
    return try Pictures.draw(canvas.size) { _ in Pictures.cover(canvas.size, with: picture) }
  }
}

/// A second video in a part of the picture.
final class PresenterLayer {
  let plan: PlanPresenter
  let track: CMPersistentTrackID
  let naturalSize: CGSize
  let turn: CGAffineTransform
  /// The shape and its outline at their largest, from the middle of the video's place.
  private var drawn: (size: CGSize, shape: CIImage, outline: CIImage?)?
  private static let margin: CGFloat = 4

  init(_ plan: PlanPresenter, track: CMPersistentTrackID, naturalSize: CGSize, turn: CGAffineTransform) {
    self.plan = plan
    self.track = track
    self.naturalSize = naturalSize
    self.turn = turn
  }

  func shows(_ us: Int64) -> Bool { us >= plan.startUs && us < plan.startUs + plan.outUs - plan.inUs }

  /// [video] starts at zero, and [person] is as large as it.
  func over(_ picture: CIImage, _ video: CIImage, _ person: CIImage?, _ us: Int64) throws -> CIImage {
    let size = picture.extent.size
    let along = min(max(Double(us - plan.startUs) / Double(max(1, plan.outUs - plan.inUs)), 0), 1)
    let zoom = plan.zoomFrom + (plan.zoomTo - plan.zoomFrom) * along
    let w = plan.w * zoom * size.width, h = plan.h * zoom * size.height
    let box = CGRect(
      x: (plan.x + plan.moveX * along) * size.width - w / 2,
      y: (1 - plan.y - plan.moveY * along) * size.height - h / 2, width: w, height: h)
    let most = max(plan.zoomFrom, plan.zoomTo)
    let drawn = try self.drawn.flatMap { $0.size == size ? $0 : nil }
      ?? paint(size, CGSize(width: plan.w * most * size.width, height: plan.h * most * size.height))
    self.drawn = drawn
    func fit(_ image: CIImage) -> CIImage {
      image.transformed(
        by: CGAffineTransform(scaleX: zoom / most, y: zoom / most)
          .concatenating(CGAffineTransform(translationX: box.midX, y: box.midY)))
    }
    let k = max(box.width / video.extent.width, box.height / video.extent.height)
    let place = CGAffineTransform(scaleX: k, y: k).concatenating(
      CGAffineTransform(
        translationX: box.midX - video.extent.width * k / 2, y: box.midY - video.extent.height * k / 2))
    let around = box.insetBy(dx: -2, dy: -2)
    func put(_ image: CIImage) -> CIImage {
      image.clampedToExtent().transformed(by: place, highQualityDownsample: k < 0.5).cropped(to: around)
    }
    var shown = put(video)
    if let person {
      let behind =
        plan.effect == "blur"
        ? shown.clampedToExtent().applyingGaussianBlur(sigma: 0.04 * min(box.width, box.height)).cropped(to: around)
        : picture
      shown = shown.applyingFilter(
        "CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: behind, kCIInputMaskImageKey: put(person)])
    }
    if let outline = drawn.outline { shown = fit(outline).composited(over: shown) }
    return shown.applyingFilter(
      "CIBlendWithAlphaMask",
      parameters: [kCIInputBackgroundImageKey: picture, kCIInputMaskImageKey: fit(drawn.shape)]
    ).cropped(to: picture.extent)
  }

  private func paint(_ size: CGSize, _ box: CGSize) throws -> (size: CGSize, shape: CIImage, outline: CIImage?) {
    let margin = PresenterLayer.margin
    let area = CGRect(x: margin, y: margin, width: box.width, height: box.height)
    let whole = CGSize(width: (box.width + 2 * margin).rounded(.up), height: (box.height + 2 * margin).rounded(.up))
    func centered(_ image: CIImage) -> CIImage {
      // UIKit counts from the top.
      image.transformed(by: CGAffineTransform(translationX: -area.midX, y: area.midY - whole.height))
    }
    let short = min(box.width, box.height)
    let radius = plan.radius * short
    let shape = centered(try Pictures.draw(whole) { _ in
      UIColor.white.setFill()
      UIBezierPath(roundedRect: area, cornerRadius: radius).fill()
    })
    guard let color = plan.outline else { return (size, shape, nil) }
    let outline = centered(try Pictures.draw(whole) { _ in
      func part(_ shift: Int64) -> CGFloat { CGFloat((color >> shift) & 0xFF) / 255 }
      let thick = 0.03 * short
      // Wider than the shape, which cuts it.
      let ring = UIBezierPath(rect: area.insetBy(dx: -4, dy: -4))
      ring.append(
        UIBezierPath(roundedRect: area.insetBy(dx: thick, dy: thick), cornerRadius: max(0, radius - thick)))
      ring.usesEvenOddFillRule = true
      UIColor(red: part(16), green: part(8), blue: part(0), alpha: 1).setFill()
      ring.fill()
    })
    return (size, shape, outline)
  }
}

/// Puts the finished picture, with rounded corners and a shadow, on a color or a picture.
final class Backdrop {
  let size: CGSize
  private let plan: PlanBackdrop
  private let inset: CGRect
  private var drawn: (behind: CIImage, corners: CIImage)?

  init(_ plan: PlanBackdrop, scale: Double) {
    func even(_ value: Int64) -> Double { max(2, (Double(value) * scale / 2).rounded() * 2) }
    self.plan = plan
    size = CGSize(width: even(plan.width), height: even(plan.height))
    let w = plan.insetW * size.width, h = plan.insetH * size.height
    inset = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
  }

  func around(_ picture: CIImage, _ canvas: CGRect) throws -> CIImage {
    let drawn = try self.drawn ?? paint()
    self.drawn = drawn
    let k = inset.width / canvas.width
    let place = CGAffineTransform(scaleX: k, y: inset.height / canvas.height)
      .concatenating(CGAffineTransform(translationX: inset.minX, y: inset.minY))
    // The mask cuts the edges.
    let placed = picture.clampedToExtent().transformed(by: place, highQualityDownsample: k < 0.5)
      .cropped(to: CGRect(origin: .zero, size: size))
    return placed.applyingFilter(
      "CIBlendWithAlphaMask",
      parameters: [kCIInputBackgroundImageKey: drawn.behind, kCIInputMaskImageKey: drawn.corners])
  }

  private func paint() throws -> (behind: CIImage, corners: CIImage) {
    var picture: CGImage?
    if !plan.uri.isEmpty {
      picture = (try? MediaFiles.url(plan.uri)).flatMap(Pictures.decode)
      if picture == nil { throw mediaError("missing", "FreeEdit can no longer open one of the pictures.") }
    }
    let path = UIBezierPath(roundedRect: inset, cornerRadius: plan.radius * min(inset.width, inset.height))
    let whole = CGRect(origin: .zero, size: size)
    func color(_ shift: Int64) -> CGFloat { CGFloat((plan.color >> shift) & 0xFF) / 255 }
    let behind = try Pictures.draw(size) { context in
      UIColor(red: color(16), green: color(8), blue: color(0), alpha: 1).setFill()
      context.fill(whole)
      if let picture { Pictures.cover(size, with: picture) }
      let blur = plan.shadow * min(size.width, size.height)
      guard blur >= 1 else { return }
      context.setShadow(
        offset: CGSize(width: 0, height: blur / 2), blur: blur, color: UIColor(white: 0, alpha: 0.45).cgColor)
      UIColor.black.setFill()
      path.fill()
    }
    let corners = try Pictures.draw(size) { _ in
      UIColor.white.setFill()
      path.fill()
    }
    return (behind, corners)
  }
}

/// Texts, shapes and hidden areas of a project at one size.
final class PlanDrawing {
  /// Speed changes can move a frame by a few milliseconds, so areas are hidden early and shown late.
  private static let marginUs: Int64 = 20_000
  private static let styles: [String: HideStyle] = ["blur": .blur, "pixels": .pixels, "black": .black]

  let size: CGSize
  private let texts: [PlanText]
  private let shapes: [PlanMark]
  private let zooms: [PlanZoom]
  private let areas: [PlanMark]
  /// Shapes that fade or move, each drawn once.
  private let moving: [PlanMark]
  private var shownMoving: [Int: Sprite] = [:]
  private let movingTexts: [PlanText]
  private var shownMovingTexts: [Int: Sprite] = [:]
  private var pictures: [String: CGImage] = [:]
  private var shownShapes: (key: [Int], image: CIImage?)?
  private var shownTexts: (key: [Int], image: CIImage?)?

  init(texts: [PlanText], marks: [PlanMark], zooms: [PlanZoom], size: CGSize) {
    self.size = size
    self.zooms = zooms
    func moves(_ t: PlanText) -> Bool { t.moveX != 0 || t.moveY != 0 || t.zoomFrom != 1 || t.zoomTo != 1 }
    self.texts = texts.filter { !moves($0) }
    movingTexts = texts.filter(moves)
    areas = marks.filter { PlanDrawing.styles[$0.kind] != nil }
    // Spotlights darken what is around them, so they go under the other shapes.
    let others = marks.filter { PlanDrawing.styles[$0.kind] == nil }
    let ordered = others.filter { $0.kind == "spotlight" } + others.filter { $0.kind != "spotlight" }
    func moves(_ m: PlanMark) -> Bool {
      m.fades || m.slideX != 0 || m.moveX != 0 || m.moveY != 0 || m.zoomFrom != 1 || m.zoomTo != 1
    }
    shapes = ordered.filter { !moves($0) }
    moving = ordered.filter(moves)
  }

  func hidden(at us: Int64) -> [PlanMark] {
    areas.filter { us >= $0.startUs - PlanDrawing.marginUs && us < $0.endUs + PlanDrawing.marginUs }
  }

  static func hide(_ areas: [PlanMark], in buffer: CVPixelBuffer) throws {
    guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
      throw mediaError("hide", "An area could not be hidden.")
    }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else {
      throw mediaError("hide", "An area could not be hidden.")
    }
    let w = Double(CVPixelBufferGetWidth(buffer)), h = Double(CVPixelBufferGetHeight(buffer))
    for m in areas {
      // Whole pixels, rounded outwards.
      let left = min(max(((m.x - m.w / 2) * w).rounded(.down), 0), w)
      let right = min(max(((m.x + m.w / 2) * w).rounded(.up), 0), w)
      let top = min(max(((m.y - m.h / 2) * h).rounded(.down), 0), h)
      let bottom = min(max(((m.y + m.h / 2) * h).rounded(.up), 0), h)
      let style = styles[m.kind] ?? .black
      // The short side is split into about twelve cells, as on the web.
      let cell = max(4, min(right - left, bottom - top) / (style == .blur ? 6 : 12))
      HideArea(
        base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(buffer),
        Int32(left), Int32(top), Int32(right), Int32(bottom),
        Int32((right - left) / cell), Int32((bottom - top) / cell), style)
    }
  }

  /// How to move closer at a time, or nil when the whole picture shows.
  func zoom(at us: Int64) -> CGAffineTransform? {
    guard let z = zooms.first(where: { us >= $0.startUs && us < $0.endUs }) else { return nil }
    let entering = z.easeInUs > 0 ? Double(us - z.startUs) / Double(z.easeInUs) : 1
    let leaving = z.easeOutUs > 0 ? Double(z.endUs - us) / Double(z.easeOutUs) : 1
    let t = min(entering, leaving, 1)
    let scale = 1 + (z.scale - 1) * t * t * (3 - 2 * t)
    let half = 0.5 / scale
    let x = min(max(z.x, half), 1 - half), y = min(max(z.y, half), 1 - half)
    // Core Image counts from the bottom.
    return CGAffineTransform(translationX: -x * size.width, y: -(1 - y) * size.height)
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
  }

  /// The shapes at a time, or nil when there are none. Made again only when that changes.
  func shapes(at us: Int64) throws -> CIImage? {
    var result = try still(at: us)
    for (i, m) in moving.enumerated() {
      guard us >= m.startUs, us < m.endUs else {
        shownMoving[i] = nil
        continue
      }
      if shownMoving[i] == nil {
        try load([m])
        shownMoving[i] =
          m.kind == "spotlight"
          ? sprite(CGRect(origin: .zero, size: size), 1) { draw(m, $0) }
          : sprite(around(m), max(m.zoomFrom, m.zoomTo)) { draw(m, $0) }
      }
      guard let sprite = shownMoving[i] else { continue }
      let there = m.easeUs > 0 ? min(1, Double(min(us - m.startUs, m.endUs - us)) / Double(m.easeUs)) : 1
      let along = Double(us - m.startUs) / Double(max(1, m.endUs - m.startUs))
      let x = m.slideX * (1 - there) + m.moveX * along, y = m.moveY * along
      var image = sprite.placed(
        around: CGPoint(x: m.x * size.width, y: m.y * size.height),
        zoom: m.zoomFrom + (m.zoomTo - m.zoomFrom) * along,
        by: CGSize(width: x * size.width, height: y * size.height), in: size)
      if m.fades, there < 1 {
        image = image.applyingFilter(
          "CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: there)])
      }
      if let below = result {
        // Spotlights go under the other shapes.
        result = m.kind == "spotlight" ? below.composited(over: image) : image.composited(over: below)
      } else {
        result = image
      }
    }
    return result
  }

  /// Reads the pictures that [marks] need.
  private func load(_ marks: [PlanMark]) throws {
    for m in marks {
      for uri in [m.kind == "image" ? m.uri : "", m.fillUri] where !uri.isEmpty && pictures[uri] == nil {
        guard let image = Pictures.open(uri) else {
          throw mediaError("missing", "FreeEdit can no longer open one of the pictures.")
        }
        pictures[uri] = image
      }
    }
  }

  private func still(at us: Int64) throws -> CIImage? {
    let now = shapes.indices.filter { us >= shapes[$0].startUs && us < shapes[$0].endUs }
    if let shownShapes, shownShapes.key == now { return shownShapes.image }
    try load(now.map { shapes[$0] })
    let image = now.isEmpty ? nil : layer { context in now.forEach { draw(shapes[$0], context) } }
    shownShapes = (now, image)
    return image
  }

  func texts(at us: Int64) -> CIImage? {
    var result = stillTexts(at: us)
    for (i, t) in movingTexts.enumerated() {
      guard us >= t.startUs, us < t.endUs else {
        shownMovingTexts[i] = nil
        continue
      }
      let box = place(t).box.insetBy(dx: -2, dy: -2)
      if shownMovingTexts[i] == nil { shownMovingTexts[i] = sprite(box, max(t.zoomFrom, t.zoomTo)) { _ in draw(t) } }
      let along = Double(us - t.startUs) / Double(max(1, t.endUs - t.startUs))
      guard
        let image = shownMovingTexts[i]?.placed(
          around: CGPoint(x: box.midX, y: box.midY), zoom: t.zoomFrom + (t.zoomTo - t.zoomFrom) * along,
          by: CGSize(width: t.moveX * along * size.width, height: t.moveY * along * size.height), in: size)
      else { continue }
      result = result.map { image.composited(over: $0) } ?? image
    }
    return result
  }

  /// A drawing of one part of the canvas, larger than it shows if it will grow.
  private struct Sprite {
    let image: CIImage
    let area: CGRect

    /// Puts it [zoom] times as large and moved [by] some pixels, both seen from [around]. All count from the top.
    func placed(around: CGPoint, zoom: Double, by: CGSize, in size: CGSize) -> CIImage {
      let kx = area.width * zoom / image.extent.width, ky = area.height * zoom / image.extent.height
      let left = around.x + (area.minX - around.x) * zoom + by.width
      let bottom = around.y + (area.maxY - around.y) * zoom + by.height
      return image.transformed(
        by: CGAffineTransform(scaleX: kx, y: ky)
          .concatenating(CGAffineTransform(translationX: left, y: size.height - bottom)))
    }
  }

  private func sprite(_ area: CGRect, _ zoom: Double, _ draw: (CGContext) -> Void) -> Sprite? {
    let k = min(zoom, 3000 / max(1, area.width, area.height))
    let pixels = CGSize(width: max(1, (area.width * k).rounded()), height: max(1, (area.height * k).rounded()))
    return raster(pixels) {
      $0.scaleBy(x: pixels.width / area.width, y: pixels.height / area.height)
      $0.translateBy(x: -area.minX, y: -area.minY)
      draw($0)
    }.map { Sprite(image: $0, area: area) }
  }

  /// The part of the canvas that a shape is drawn on, with its line and turned. Counts from the top.
  private func around(_ m: PlanMark) -> CGRect {
    let w = m.w * size.width, h = m.h * size.height
    var box = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    if m.kind == "drawing" {
      for stroke in m.strokes {
        for p in points(stroke, box) { box = box.union(CGRect(x: p.x, y: p.y, width: 0, height: 0)) }
      }
    }
    let line = max(
      min(size.width, size.height) * 0.012 * (m.kind == "arrow" ? 6 : 1), (m.strokes.map(\.width).max() ?? 0) * w)
    return box.insetBy(dx: -line - 2, dy: -line - 2)
      .applying(CGAffineTransform(rotationAngle: m.rotation * .pi / 180))
      .offsetBy(dx: m.x * size.width, dy: m.y * size.height).integral
  }

  private func stillTexts(at us: Int64) -> CIImage? {
    let now = texts.indices.filter { us >= texts[$0].startUs && us < texts[$0].endUs }
    if let shownTexts, shownTexts.key == now { return shownTexts.image }
    let image = now.isEmpty ? nil : layer { _ in now.forEach { draw(texts[$0]) } }
    shownTexts = (now, image)
    return image
  }

  private func layer(_ draw: (CGContext) -> Void) -> CIImage? { raster(size, draw) }

  private func raster(_ size: CGSize, _ draw: (CGContext) -> Void) -> CIImage? {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    format.preferredRange = .standard
    let drawn = UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext) }
    return drawn.cgImage.map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
  }

  private func color(_ argb: Int64, alpha: CGFloat? = nil) -> UIColor {
    func part(_ shift: Int64) -> CGFloat { CGFloat((argb >> shift) & 0xFF) / 255 }
    return UIColor(red: part(16), green: part(8), blue: part(0), alpha: alpha ?? part(24))
  }

  private func draw(_ m: PlanMark, _ context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    if m.rotation != 0 {
      let cx = m.x * size.width, cy = m.y * size.height
      context.translateBy(x: cx, y: cy)
      context.rotate(by: m.rotation * .pi / 180)
      context.translateBy(x: -cx, y: -cy)
    }
    // Lines that cross don't show through each other.
    let faint = m.opacity < 1 && m.kind != "spotlight"
    if faint {
      context.setAlpha(m.opacity)
      context.beginTransparencyLayer(auxiliaryInfo: nil)
    }
    shape(m, context)
    if faint { context.endTransparencyLayer() }
  }

  /// Colours the inside of [path], or puts a picture there that is as large as [box].
  private func fill(_ m: PlanMark, _ path: CGPath, _ box: CGRect, _ context: CGContext) {
    if let fill = m.fill {
      context.setFillColor(color(fill).cgColor)
      context.addPath(path)
      context.fillPath()
    }
    guard let picture = pictures[m.fillUri], box.width > 0, box.height > 0 else { return }
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.translateBy(x: box.minX, y: box.minY)
    Pictures.cover(box.size, with: picture)
    context.restoreGState()
  }

  private func shape(_ m: PlanMark, _ context: CGContext) {
    let w = m.w * size.width, h = m.h * size.height
    let cx = m.x * size.width, cy = m.y * size.height
    let box = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    let line = min(size.width, size.height) * 0.012
    context.setStrokeColor(color(m.color).cgColor)
    context.setLineWidth(line)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    switch m.kind {
    case "box":
      fill(m, CGPath(rect: box, transform: nil), box, context)
      context.stroke(box)
    case "circle":
      fill(m, CGPath(ellipseIn: box, transform: nil), box, context)
      context.strokeEllipse(in: box)
    case "highlight":
      context.setFillColor(color(m.color, alpha: 90 / 255).cgColor)
      context.fill(box)
    case "spotlight":
      context.setFillColor(UIColor(white: 0, alpha: m.opacity).cgColor)
      context.addRect(CGRect(origin: .zero, size: size))
      context.addEllipse(in: box)
      context.fillPath(using: .evenOdd)
    case "click":
      context.setFillColor(color(m.color, alpha: 46 / 255).cgColor)
      context.fillEllipse(in: box)
      context.strokeEllipse(in: box)
      let r = min(w, h) * 0.08
      context.setFillColor(color(m.color).cgColor)
      context.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    case "icon":
      let r = min(w, h) / 2
      let disc = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
      context.setFillColor(color(m.color).cgColor)
      context.fillEllipse(in: disc)
      strokes(m, disc, context)
    case "drawing":
      // One picture goes behind all of them.
      let insides = m.strokes.filter(\.closed).map { stroke in
        let path = CGMutablePath()
        path.addLines(between: points(stroke, box))
        path.closeSubpath()
        return path
      }
      let whole = insides.reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }
      for path in insides { fill(m, path, whole, context) }
      strokes(m, box, context)
    case "image":
      guard let picture = pictures[m.uri] else { return }
      let k = min(w / CGFloat(picture.width), h / CGFloat(picture.height))
      let fitted = CGSize(width: CGFloat(picture.width) * k, height: CGFloat(picture.height) * k)
      UIImage(cgImage: picture).draw(
        in: CGRect(
          x: cx - fitted.width / 2, y: cy - fitted.height / 2, width: fitted.width, height: fitted.height))
    case "callout": callout(m, box, context)
    default:  // An arrow.
      let sx: CGFloat = m.left ? -1 : 1, sy: CGFloat = m.down ? 1 : -1
      let tip = CGPoint(x: cx + sx * w / 2, y: cy + sy * h / 2)
      let tail = CGPoint(x: cx - sx * w / 2, y: cy - sy * h / 2)
      let head = min(hypot(tip.x - tail.x, tip.y - tail.y) * 0.4, line * 5)
      let angle = atan2(tip.y - tail.y, tip.x - tail.x)
      context.move(to: tail)
      context.addLine(to: tip)
      for side in [-0.55, 0.55] {
        context.move(to: tip)
        context.addLine(to: CGPoint(x: tip.x - head * cos(angle + side), y: tip.y - head * sin(angle + side)))
      }
      context.strokePath()
    }
  }

  private func points(_ stroke: PlanStroke, _ box: CGRect) -> [CGPoint] {
    let p = doubles(stroke.points)
    return stride(from: 0, to: p.count - 1, by: 2).map {
      CGPoint(x: box.minX + p[$0] * box.width, y: box.minY + p[$0 + 1] * box.height)
    }
  }

  private func strokes(_ m: PlanMark, _ box: CGRect, _ context: CGContext) {
    for stroke in m.strokes {
      let points = self.points(stroke, box)
      guard let first = points.first else { continue }
      context.setStrokeColor(color(stroke.color).cgColor)
      context.setLineWidth(stroke.width * box.width)
      context.move(to: first)
      // A dot needs a little length to be drawn.
      if points.count == 1 { context.addLine(to: CGPoint(x: first.x + 0.01, y: first.y)) }
      points.dropFirst().forEach { context.addLine(to: $0) }
      context.strokePath()
    }
  }

  /// A bubble with as large a text as fits.
  private func callout(_ m: PlanMark, _ box: CGRect, _ context: CGContext) {
    let body = CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height * 0.85)
    color(m.color).setFill()
    UIBezierPath(roundedRect: body, cornerRadius: min(body.width, body.height) * 0.2).fill()
    context.move(to: CGPoint(x: box.minX + box.width * 0.2, y: body.maxY - 1))
    context.addLine(to: CGPoint(x: box.minX + box.width * 0.28, y: box.maxY))
    context.addLine(to: CGPoint(x: box.minX + box.width * 0.38, y: body.maxY - 1))
    context.closePath()
    context.fillPath()
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    var points = body.height * 0.42
    let width = body.width * 0.88
    func text(_ string: String) -> NSAttributedString {
      NSAttributedString(
        string: string,
        attributes: [
          .font: UIFont.boldSystemFont(ofSize: points), .foregroundColor: color(m.ink), .paragraphStyle: style,
        ])
    }
    let longest = m.text.split(whereSeparator: \.isWhitespace).max { $0.count < $1.count }
    guard let longest else { return }
    let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    func height() -> CGFloat {
      text(m.text).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude), options: options, context: nil
      ).height.rounded(.up)
    }
    while points > 4, height() > body.height * 0.86 || text(String(longest)).size().width > width { points *= 0.92 }
    let tall = height()
    text(m.text).draw(
      with: CGRect(x: body.midX - width / 2, y: body.midY - tall / 2, width: width, height: tall),
      options: options, context: nil)
  }

  private func font(_ item: PlanText, _ points: CGFloat) -> UIFont {
    let plain = item.bold ? UIFont.boldSystemFont(ofSize: points) : UIFont.systemFont(ofSize: points)
    let design: UIFontDescriptor.SystemDesign
    switch item.font {
    case "serif": design = .serif
    case "mono": design = .monospaced
    default: return plain
    }
    return plain.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: points) } ?? plain
  }

  private static let textOptions: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

  /// A text and where it goes, with its box. Counts from the top.
  private func place(_ item: PlanText) -> (text: NSAttributedString, height: CGFloat, box: CGRect) {
    let points = item.size * min(size.width, size.height)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    var attributes: [NSAttributedString.Key: Any] = [
      .font: font(item, points),
      .foregroundColor: color(item.color), .paragraphStyle: style,
    ]
    if item.box == "none" {
      let shadow = NSShadow()
      shadow.shadowBlurRadius = points * 0.08
      shadow.shadowOffset = CGSize(width: 0, height: points * 0.04)
      shadow.shadowColor = UIColor(white: 0, alpha: 0.69)
      attributes[.shadow] = shadow
    }
    let text = NSAttributedString(string: item.text, attributes: attributes)
    let widest = size.width * 0.9
    let box = text.boundingRect(
      with: CGSize(width: widest, height: .greatestFiniteMagnitude), options: PlanDrawing.textOptions, context: nil)
    let pad = points * 0.35
    let halfW = box.width / 2 + pad, halfH = box.height / 2 + pad / 2
    // Keep the text on the canvas wherever its anchor is.
    func keep(_ center: CGFloat, _ half: CGFloat, _ total: CGFloat) -> CGFloat {
      half * 2 >= total ? total / 2 : min(max(center, half), total - half)
    }
    let cx = keep(item.x * size.width, halfW, size.width)
    let cy = keep(item.y * size.height, halfH, size.height)
    return (text, box.height, CGRect(x: cx - halfW, y: cy - halfH, width: halfW * 2, height: halfH * 2))
  }

  private func draw(_ item: PlanText) {
    let (text, height, box) = place(item)
    if item.box != "none" {
      (item.box == "light" ? UIColor(white: 1, alpha: 217 / 255) : UIColor(white: 0, alpha: 178 / 255)).setFill()
      UIBezierPath(roundedRect: box, cornerRadius: item.size * min(size.width, size.height) * 0.15).fill()
    }
    let widest = size.width * 0.9
    text.draw(
      with: CGRect(x: box.midX - widest / 2, y: box.midY - height / 2, width: widest, height: height.rounded(.up)),
      options: PlanDrawing.textOptions, context: nil)
  }
}
