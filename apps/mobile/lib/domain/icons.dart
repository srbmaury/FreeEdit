import 'dart:math' as math;

import 'project.dart';

/// The web editor's icons as lines, so every phone draws them the same way.
const kIcons = {
  'check': 'Done',
  'warning': 'Warning',
  'star': 'Star',
  'info': 'Information',
  'lightbulb': 'Idea',
  'heart': 'Heart',
};

/// White lines for a disc as large as the icon. On a 24 by 24 grid.
List<Stroke> iconStrokes(String name, int color) => [
  for (final line in _lines[name] ?? _lines['check']!)
    Stroke(
      [for (final p in line) .5 + (p / 24 - .5) * .61],
      2.2 / 24 * .61,
      color,
    ),
];

final Map<String, List<List<double>>> _lines = {
  'check': const [
    [5, 12, 9, 16, 19, 6],
  ],
  'warning': const [
    [12, 3, 2, 21, 22, 21, 12, 3],
    [12, 9, 12, 14],
    [12, 17, 12, 17],
  ],
  'star': const [
    [
      12, 2, 15.1, 8.3, 22.1, 9.29, 17.1, 14.19, 18.3, 21.09, 12, 17.8, //
      5.8, 21.1, 7, 14.2, 2, 9.3, 9, 8.31, 12, 2,
    ],
  ],
  'info': [
    _arc(12, 12, 9, 0, 360),
    const [12, 10, 12, 16],
    const [12, 7, 12, 7],
  ],
  'lightbulb': [
    const [9, 17, 15, 17],
    const [10, 20, 14, 20],
    // The bulb closes at the neck.
    [..._arc(12, 7.68, 7, 115, 425), 14, 17, 10, 17, 9, 14],
  ],
  'heart': [
    [
      ..._curve(20, 9, 20, 14, 12, 20, 12, 20),
      ..._curve(12, 20, 12, 20, 4, 14, 4, 9),
      ..._arc(8.25, 8.6, 4.25, 175, 338),
      ..._arc(15.75, 8.6, 4.25, 202, 365),
      20, 9, //
    ],
  ],
};

/// Degrees run clockwise from the right.
List<double> _arc(double x, double y, double r, int from, int to) => [
  for (var a = from; a <= to; a += 10) ...[
    x + r * math.cos(a * math.pi / 180),
    y + r * math.sin(a * math.pi / 180),
  ],
];

List<double> _curve(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double dx,
  double dy,
) {
  double at(double t, double a, double b, double c, double d) {
    final s = 1 - t;
    return s * s * s * a +
        3 * s * s * t * b +
        3 * s * t * t * c +
        t * t * t * d;
  }

  return [
    for (var i = 0; i <= 12; i++) ...[
      at(i / 12, ax, bx, cx, dx),
      at(i / 12, ay, by, cy, dy),
    ],
  ];
}
