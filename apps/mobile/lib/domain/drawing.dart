import 'dart:math' as math;

import 'project.dart';
import 'timeline.dart';

/// Turning shapes into lines and back. A canvas is given by its width divided
/// by its height, because turning something needs its real shape.
extension Drawing on Mark {
  /// Lines with points in fractions of the canvas, and widths in fractions of
  /// its width.
  List<Stroke> _lines(double aspect, {bool turned = false}) {
    final line = .012 * (aspect > 1 ? 1 / aspect : 1);
    final own = switch (kind) {
      MarkKind.box => [
        Stroke(const [0, 0, 1, 0, 1, 1, 0, 1, 0, 0], line / w, color),
      ],
      MarkKind.circle => [
        Stroke(
          [
            for (var i = 0; i <= 64; i++) ...[
              .5 + math.cos(i / 32 * math.pi) / 2,
              .5 + math.sin(i / 32 * math.pi) / 2,
            ],
          ],
          line / w,
          color,
        ),
      ],
      _ => strokes,
    };
    return [
      for (final s in own)
        Stroke(
          [
            for (var i = 0; i < s.points.length; i += 2)
              ...() {
                final px = x - w / 2 + s.points[i] * w;
                final py = y - h / 2 + s.points[i + 1] * h;
                final (tx, ty) = turned
                    ? turn(px - x, py - y, rotation, aspect)
                    : (px - x, py - y);
                return [x + tx, y + ty];
              }(),
          ],
          s.width * w,
          turned ? _faded(s.color) : s.color,
        ),
    ];
  }

  int _faded(int argb) =>
      ((argb >> 24 & 255) * opacity).round() << 24 | argb & 0xFFFFFF;

  /// The same drawing with a box that fits [lines], which are in fractions of
  /// the canvas and not turned yet.
  Mark _around(List<Stroke> lines, double aspect) {
    var left = double.infinity, top = double.infinity;
    var right = -double.infinity, bottom = -double.infinity;
    for (final s in lines) {
      final padX = s.width / 2 + .0005, padY = padX * aspect;
      for (var i = 0; i < s.points.length; i += 2) {
        left = math.min(left, s.points[i] - padX);
        right = math.max(right, s.points[i] + padX);
        top = math.min(top, s.points[i + 1] - padY);
        bottom = math.max(bottom, s.points[i + 1] + padY);
      }
    }
    final nw = right - left, nh = bottom - top;
    // It turns around its middle, which is somewhere else now.
    final (dx, dy) = turn(
      (left + right) / 2 - x,
      (top + bottom) / 2 - y,
      rotation,
      aspect,
    );
    return copyWith(
      kind: MarkKind.drawing,
      x: x + dx,
      y: y + dy,
      w: nw,
      h: nh,
      strokes: [
        for (final s in lines)
          Stroke(
            [
              for (var i = 0; i < s.points.length; i += 2) ...[
                (s.points[i] - left) / nw,
                (s.points[i + 1] - top) / nh,
              ],
            ],
            math.min(1, s.width / nw),
            s.color,
          ),
      ],
    );
  }

  /// A drawing whose box is as large as its lines.
  Mark tight(double aspect) =>
      strokes.isEmpty ? this : _around(_lines(aspect), aspect);

  /// Whether it can become part of a drawing.
  bool get joins =>
      kind == MarkKind.box ||
      kind == MarkKind.circle ||
      kind == MarkKind.drawing;

  /// This drawing with the lines of [others], for as long as any of them shows.
  /// Its animation is used for all.
  Mark joined(List<Mark> others, double aspect) {
    final lines = [
      for (final m in [this, ...others]) ...m._lines(aspect, turned: true),
    ];
    if (lines.length > kMaxStrokes) {
      throw const EditException('This drawing would have too many lines.');
    }
    final all = [this, ...others];
    final filled = all.where((m) => m.fill != null || m.fillUri.isNotEmpty);
    return copyWith(
      rotation: 0,
      opacity: 1,
      startUs: all.map((m) => m.startUs).reduce(math.min),
      endUs: all.map((m) => m.endUs).reduce(math.max),
      fill: () => filled.firstOrNull?.fill,
      fillUri: filled.firstOrNull?.fillUri ?? '',
    )._around(lines, aspect);
  }

  /// One drawing for every line.
  List<Mark> apart(double aspect, String Function() newId) => [
    for (final (i, s) in _lines(aspect).indexed)
      _around([s], aspect).copyWith(id: i == 0 ? id : newId()),
  ];
}

/// Turns a distance on the canvas clockwise by [degrees].
(double, double) turn(double dx, double dy, double degrees, double aspect) {
  if (degrees == 0) return (dx, dy);
  final a = degrees * math.pi / 180, px = dx * aspect;
  return (
    (px * math.cos(a) - dy * math.sin(a)) / aspect,
    px * math.sin(a) + dy * math.cos(a),
  );
}
