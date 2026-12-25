import AVFoundation
import CoreImage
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

  init(range: CMTimeRange, main: Layer, under: Layer?, fill: Bool, drawing: PlanDrawing) {
    timeRange = range
    self.main = main
    self.under = under
    self.fill = fill
    self.drawing = drawing
    requiredSourceTrackIDs = [main, under].compactMap { $0.map { NSNumber(value: $0.track) } }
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

    let overlay = frames.drawing.overlay(at: us)
    let hidden = frames.drawing.hidden(at: us)
    if hidden.isEmpty {
      try render(overlay.map { $0.composited(over: image) } ?? image, to: output, canvas)
      return output
    }
    // Hidden areas first, so shapes and text stay readable on top of them.
    guard let overlay else {
      try render(image, to: output, canvas)
      try PlanDrawing.hide(hidden, in: output)
      return output
    }
    guard let covered = request.renderContext.newPixelBuffer() else { throw Failure() }
    try render(image, to: covered, canvas)
    try PlanDrawing.hide(hidden, in: covered)
    try render(overlay.composited(over: plain(covered)), to: output, canvas)
    return output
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
    let box = image.extent.applying(turned)
    let across = canvas.width / box.width, along = canvas.height / box.height
    let scale = fill ? max(across, along) : min(across, along)
    let place =
      turned
      .concatenating(CGAffineTransform(translationX: -box.midX, y: -box.midY))
      .concatenating(CGAffineTransform(scaleX: scale, y: -scale))
      .concatenating(CGAffineTransform(translationX: canvas.midX, y: canvas.midY))
    let area = image.extent.applying(place)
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

/// Texts, shapes and hidden areas of a project at one size.
final class PlanDrawing {
  /// Speed changes can move a frame by a few milliseconds, so areas are hidden early and shown late.
  private static let marginUs: Int64 = 20_000
  private static let styles: [String: HideStyle] = ["blur": .blur, "pixels": .pixels, "black": .black]

  let size: CGSize
  private let texts: [PlanText]
  private let shapes: [PlanMark]
  private let areas: [PlanMark]
  private var shown: (key: [Int], image: CIImage?)?

  init(texts: [PlanText], marks: [PlanMark], size: CGSize) {
    self.size = size
    self.texts = texts
    areas = marks.filter { PlanDrawing.styles[$0.kind] != nil }
    // Spotlights darken what is around them, so they go under the other shapes.
    let others = marks.filter { PlanDrawing.styles[$0.kind] == nil }
    shapes = others.filter { $0.kind == "spotlight" } + others.filter { $0.kind != "spotlight" }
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

  /// Everything drawn on top at a time, or nil when there is nothing. Made again only when that changes.
  func overlay(at us: Int64) -> CIImage? {
    func now(_ start: Int64, _ end: Int64) -> Bool { us >= start && us < end }
    let marks = shapes.indices.filter { now(shapes[$0].startUs, shapes[$0].endUs) }
    let lines = texts.indices.filter { now(texts[$0].startUs, texts[$0].endUs) }
    let key = marks + [-1] + lines
    if let shown, shown.key == key { return shown.image }
    var image: CIImage?
    if !marks.isEmpty || !lines.isEmpty {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = false
      format.preferredRange = .standard
      let drawn = UIGraphicsImageRenderer(size: size, format: format).image { context in
        marks.forEach { draw(shapes[$0], context.cgContext) }
        lines.forEach { draw(texts[$0]) }
      }
      image = drawn.cgImage.map { CIImage(cgImage: $0, options: [.colorSpace: NSNull()]) }
    }
    shown = (key, image)
    return image
  }

  private func color(_ argb: Int64, alpha: CGFloat? = nil) -> UIColor {
    func part(_ shift: Int64) -> CGFloat { CGFloat((argb >> shift) & 0xFF) / 255 }
    return UIColor(red: part(16), green: part(8), blue: part(0), alpha: alpha ?? part(24))
  }

  private func draw(_ m: PlanMark, _ context: CGContext) {
    let w = m.w * size.width, h = m.h * size.height
    let cx = m.x * size.width, cy = m.y * size.height
    let box = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    let line = min(size.width, size.height) * 0.012
    context.setStrokeColor(color(m.color).cgColor)
    context.setLineWidth(line)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    switch m.kind {
    case "box": context.stroke(box)
    case "circle": context.strokeEllipse(in: box)
    case "highlight":
      context.setFillColor(color(m.color, alpha: 90 / 255).cgColor)
      context.fill(box)
    case "spotlight":
      context.setFillColor(UIColor(white: 0, alpha: 140 / 255).cgColor)
      context.addRect(CGRect(origin: .zero, size: size))
      context.addEllipse(in: box)
      context.fillPath(using: .evenOdd)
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

  private func draw(_ item: PlanText) {
    let points = item.size * min(size.width, size.height)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    var attributes: [NSAttributedString.Key: Any] = [
      .font: item.bold ? UIFont.boldSystemFont(ofSize: points) : UIFont.systemFont(ofSize: points),
      .foregroundColor: color(item.color), .paragraphStyle: style,
    ]
    if !item.background {
      let shadow = NSShadow()
      shadow.shadowBlurRadius = points * 0.08
      shadow.shadowOffset = CGSize(width: 0, height: points * 0.04)
      shadow.shadowColor = UIColor(white: 0, alpha: 0.69)
      attributes[.shadow] = shadow
    }
    let text = NSAttributedString(string: item.text, attributes: attributes)
    let widest = size.width * 0.9
    let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
    let box = text.boundingRect(
      with: CGSize(width: widest, height: .greatestFiniteMagnitude), options: options, context: nil)
    let pad = points * 0.35
    let halfW = box.width / 2 + pad, halfH = box.height / 2 + pad / 2
    // Keep the text on the canvas wherever its anchor is.
    func keep(_ center: CGFloat, _ half: CGFloat, _ total: CGFloat) -> CGFloat {
      half * 2 >= total ? total / 2 : min(max(center, half), total - half)
    }
    let cx = keep(item.x * size.width, halfW, size.width)
    let cy = keep(item.y * size.height, halfH, size.height)
    if item.background {
      UIColor(white: 0, alpha: 178 / 255).setFill()
      UIBezierPath(
        roundedRect: CGRect(x: cx - halfW, y: cy - halfH, width: halfW * 2, height: halfH * 2),
        cornerRadius: points * 0.15
      ).fill()
    }
    text.draw(
      with: CGRect(x: cx - widest / 2, y: cy - box.height / 2, width: widest, height: box.height.rounded(.up)),
      options: options, context: nil)
  }
}
