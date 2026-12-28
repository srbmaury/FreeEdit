import 'dart:math' as math;

import 'project.dart';

/// The shortest change of volume, so that none of them clicks.
const int _kLeastFadeUs = 5000;

extension Levels on Clip {
  /// Adds [level] and cuts away what it covers of the others.
  Clip withLevel(Level level) => copyWith(
    levels: [
      for (final l in levels) ...[
        if (l.startUs < level.startUs)
          l.copyWith(endUs: l.endUs < level.startUs ? l.endUs : level.startUs),
        if (l.endUs > level.endUs)
          l.copyWith(
            startUs: l.startUs > level.endUs ? l.startUs : level.endUs,
          ),
      ],
      level,
    ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
  );

  /// Times in the clip as it plays and what the volume is multiplied with
  /// there, in turn. It changes evenly between them. Empty when it never does.
  List<double> get envelope {
    final used = [
      for (final l in levels)
        if (l.endUs > inUs && l.startUs < outUs) l,
    ];
    if (used.isEmpty) return const [];
    final points = <(double, double)>[(double.negativeInfinity, 1)];
    for (final (i, l) in used.indexed) {
      final fade = math.min(
        math.max(l.fadeUs, _kLeastFadeUs) * speed,
        (l.endUs - l.startUs) / 2,
      );
      // Parts that touch go straight from one volume to the other, and nothing
      // is heard before or after the clip.
      final before = i > 0 && used[i - 1].endUs == l.startUs
          ? used[i - 1].volume
          : l.startUs <= inUs
          ? l.volume
          : 1.0;
      final touches =
          l.endUs >= outUs ||
          i + 1 < used.length && used[i + 1].startUs == l.endUs;
      points
        ..add((l.startUs.toDouble(), before))
        ..add((l.startUs + fade, l.volume))
        ..add((touches ? l.endUs.toDouble() : l.endUs - fade, l.volume));
      if (!touches) points.add((l.endUs.toDouble(), 1));
    }
    points.add((
      double.infinity,
      used.last.endUs >= outUs ? used.last.volume : 1,
    ));

    double at(double us) {
      for (var i = 1; i < points.length; i++) {
        final (a, from) = points[i - 1];
        final (b, to) = points[i];
        if (us > b) continue;
        if (from == to || b <= a || a.isInfinite || b.isInfinite) {
          return us == b ? to : from;
        }
        return from + (to - from) * (us - a) / (b - a);
      }
      return 1;
    }

    return [
      0,
      at(inUs.toDouble()),
      for (final (t, v) in points)
        if (t > inUs && t < outUs) ...[(t - inUs) / speed, v],
      durationUs.toDouble(),
      at(outUs.toDouble()),
    ];
  }
}
