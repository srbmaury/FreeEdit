import 'dart:math' as math;

import 'project.dart';

typedef Range = ({int start, int end});

/// Where a moment on the timeline comes from in the original media.
typedef Content = ({int index, Clip clip, int sourceUs});

class EditException implements Exception {
  const EditException(this.message);
  final String message;
  @override
  String toString() => message;
}

extension Timeline on EditDoc {
  int clipStartUs(int index) =>
      clips.take(index).fold(0, (total, c) => total + c.durationUs - c.fadeUs) -
      (index < clips.length ? clips[index].fadeUs : 0);

  /// During a crossfade, the clip that is appearing.
  int clipIndexAt(int timeUs) {
    var next = 0;
    for (var i = 0; i < clips.length - 1; i++) {
      next += clips[i].durationUs - clips[i + 1].fadeUs;
      if (timeUs < next) return i;
    }
    return clips.length - 1;
  }

  Content? contentAt(int timeUs) {
    if (clips.isEmpty) return null;
    final index = clipIndexAt(timeUs);
    final clip = clips[index];
    final offset = (timeUs - clipStartUs(index)).clamp(0, clip.durationUs);
    return (
      index: index,
      clip: clip,
      sourceUs: clip.inUs + (offset * clip.speed).round(),
    );
  }

  /// Replaces clips and keeps every text and narration attached to the footage
  /// it covered. If all of that footage is removed, it is removed too.
  EditDoc withClips(List<Clip> next) {
    if (next.isEmpty) {
      throw const EditException('A project needs at least one clip.');
    }
    final result = copyWith(clips: EditDoc.fitFades(next));
    return result.copyWith(
      texts: [
        for (final t in texts)
          if (_follow(t.startUs, t.endUs, result) case (final start, final end))
            t.copyWith(startUs: start, endUs: end),
      ],
      narrations: [
        for (final n in narrations)
          if (_follow(n.startUs, n.endUs, result) case (final start, _))
            n.copyWith(startUs: start),
      ],
      marks: [
        for (final m in marks)
          if (_follow(m.startUs, m.endUs, result, hides: m.kind.hides) case (
            final start,
            final end,
          ))
            _onFootage(m, result).copyWith(startUs: start, endUs: end),
      ],
      zooms: [
        for (final z in zooms)
          if (_follow(z.startUs, z.endUs, result) case (final start, final end))
            z.copyWith(startUs: start, endUs: end),
      ],
      // Like speech, it stays with the moment where it starts.
      presenter: () => switch (presenter) {
        final p? => p.copyWith(
          startUs:
              _follow(p.startUs, p.startUs + p.outUs - p.inUs, result)?.$1 ?? 0,
        ),
        null => null,
      },
    );
  }

  /// Changes the shape of the picture. Marks stay on the footage under them.
  EditDoc withCanvas({CanvasRatio? ratio, FitMode? fit}) {
    final next = copyWith(ratio: ratio, fit: fit);
    return next.copyWith(marks: [for (final m in marks) _onFootage(m, next)]);
  }

  /// Shows other parts of the recordings. Marks stay on the footage under them.
  EditDoc withCrop(Crop crop, {int? only}) => withClips([
    for (final (i, c) in clips.indexed)
      only == null || only == i ? c.copyWith(crop: crop) : c,
  ]);

  /// Where a clip's whole picture lies on the canvas, in fractions of the
  /// canvas. Parts that are cropped away can lie outside it.
  ({double x, double y, double w, double h})? picture(Clip clip) {
    final c = canvas, s = source(clip);
    if (c.width == 0 || c.height == 0 || s.width == 0 || s.height == 0) {
      return null;
    }
    final crop = clip.crop;
    final across = c.width / (s.width * crop.w);
    final along = c.height / (s.height * crop.h);
    final k = (fit == FitMode.fit) == (across < along) ? across : along;
    final w = s.width * k / c.width, h = s.height * k / c.height;
    return (
      x: .5 - (crop.x + crop.w / 2) * w,
      y: .5 - (crop.y + crop.h / 2) * h,
      w: w,
      h: h,
    );
  }

  /// Moves [mark] with the footage under it when the canvas changes. A mark over
  /// clips that move differently grows to cover all of them.
  Mark _onFootage(Mark mark, EditDoc next) {
    double? left, top, right, bottom;
    var moved = false;
    for (var i = 0; i < clips.length; i++) {
      final start = clipStartUs(i);
      if (mark.startUs >= start + clips[i].durationUs || mark.endUs <= start) {
        continue;
      }
      final after = next.clips
          .where((c) => _sameFootage(clips[i], c))
          .firstOrNull;
      final a = picture(clips[i]), b = next.picture(after ?? clips[i]);
      if (a == null || b == null) continue;
      if (a != b) moved = true;
      final l = b.x + (mark.x - mark.w / 2 - a.x) / a.w * b.w;
      final t = b.y + (mark.y - mark.h / 2 - a.y) / a.h * b.h;
      final r = l + mark.w / a.w * b.w, d = t + mark.h / a.h * b.h;
      left = left == null ? l : math.min(left, l);
      top = top == null ? t : math.min(top, t);
      right = right == null ? r : math.max(right, r);
      bottom = bottom == null ? d : math.max(bottom, d);
      if (!mark.kind.hides) break;
    }
    if (!moved ||
        left == null ||
        top == null ||
        right == null ||
        bottom == null) {
      return mark;
    }
    return mark.copyWith(
      x: (left + right) / 2,
      y: (top + bottom) / 2,
      w: right - left,
      h: bottom - top,
      moveX: mark.w > 0 ? mark.moveX * (right - left) / mark.w : 0,
      moveY: mark.h > 0 ? mark.moveY * (bottom - top) / mark.h : 0,
    );
  }

  /// Where the footage shown between two times ends up in [next].
  ///
  /// With [hides], both clips of a crossfade count, and an area hidden up to the
  /// edge of a clip stays hidden when more of that clip is shown.
  (int, int)? _follow(
    int startUs,
    int endUs,
    EditDoc next, {
    bool hides = false,
  }) {
    int? start, end;
    var oldStart = 0;
    for (var i = 0; i < clips.length; i++) {
      final clip = clips[i];
      // Text in a crossfade belongs to the clip that is appearing.
      final nextStart =
          oldStart +
          clip.durationUs -
          (i + 1 < clips.length ? clips[i + 1].fadeUs : 0);
      final oldEnd = hides ? oldStart + clip.durationUs : nextStart;
      final from = startUs > oldStart ? startUs : oldStart;
      final to = endUs < oldEnd ? endUs : oldEnd;
      if (from < to) {
        final srcFrom = hides && from == oldStart
            ? 0
            : clip.inUs + ((from - oldStart) * clip.speed).round();
        final srcTo = hides && to == oldEnd
            ? source(clip).durationUs
            : clip.inUs + ((to - oldStart) * clip.speed).round();
        var newStart = 0;
        for (final other in next.clips) {
          newStart -= other.fadeUs;
          if (_sameFootage(clip, other)) {
            final a = srcFrom > other.inUs ? srcFrom : other.inUs;
            final b = srcTo < other.outUs ? srcTo : other.outUs;
            if (a < b) {
              final s = newStart + ((a - other.inUs) / other.speed).round();
              final e = newStart + ((b - other.inUs) / other.speed).round();
              if (start == null || s < start) start = s;
              if (end == null || e > end) end = e;
            }
          }
          newStart += other.durationUs;
        }
      }
      oldStart = nextStart;
    }
    if (start == null || end == null || end <= start) return null;
    return (start, end);
  }

  /// Pieces cut from a clip keep its id as a prefix ("a", "a/1", "a/2").
  static bool _sameFootage(Clip a, Clip b) =>
      a.sourceId == b.sourceId &&
      (a.id == b.id ||
          b.id.startsWith('${a.id}/') ||
          a.id.startsWith('${b.id}/'));

  EditDoc _replace(int index, List<Clip> pieces) =>
      withClips([...clips.take(index), ...pieces, ...clips.skip(index + 1)]);

  EditDoc splitAt(int timeUs) {
    final content = contentAt(timeUs);
    if (content == null) {
      throw const EditException('There is nothing to split.');
    }
    final clip = content.clip;
    if (content.sourceUs - clip.inUs < kMinClipUs ||
        clip.outUs - content.sourceUs < kMinClipUs) {
      throw const EditException(
        'Move the playhead further from the edge of the clip to split it.',
      );
    }
    final into = timeUs - clipStartUs(content.index);
    final next = content.index + 1 < clips.length
        ? clips[content.index + 1].fadeUs
        : 0;
    if ((clip.fadeUs > 0 && into < clip.fadeUs + kMinClipUs) ||
        (next > 0 && into > clip.durationUs - next - kMinClipUs)) {
      throw const EditException(
        'Move the playhead away from the crossfade to split the clip.',
      );
    }
    return _replace(content.index, [
      clip.copyWith(id: _piece(clip, 1), outUs: content.sourceUs),
      clip.copyWith(id: _piece(clip, 2), inUs: content.sourceUs, fadeUs: 0),
    ]);
  }

  String _piece(Clip clip, int n) {
    var id = '${clip.id}/$n';
    while (clips.any((c) => c.id == id)) {
      id = '$id/$n';
    }
    return id;
  }

  /// [inUs] and [outUs] are positions in the original recording.
  EditDoc trim(int index, int inUs, int outUs) {
    final clip = clips[index];
    final start = inUs.clamp(0, source(clip).durationUs);
    final end = outUs.clamp(0, source(clip).durationUs);
    if (end - start < kMinClipUs) {
      throw const EditException('A clip must be at least 0.1 seconds long.');
    }
    return _replace(index, [clip.copyWith(inUs: start, outUs: end)]);
  }

  EditDoc deleteClip(int index) =>
      withClips([...clips.take(index), ...clips.skip(index + 1)]);

  EditDoc moveClip(int from, int to) {
    final next = [...clips];
    next.insert(to, next.removeAt(from));
    return withClips(next);
  }

  EditDoc updateClip(int index, Clip Function(Clip) change) =>
      _replace(index, [change(clips[index])]);

  EditDoc updateAllClips(Clip Function(Clip) change) =>
      withClips([for (final c in clips) change(c)]);

  /// Gives a part of a clip, in original-media time, another speed by cutting
  /// the clip around it. Pieces too short to be a clip join the part.
  EditDoc withPartSpeed(int index, int startUs, int endUs, double speed) {
    final clip = clips[index];
    var start = startUs.clamp(clip.inUs, clip.outUs);
    var end = endUs.clamp(clip.inUs, clip.outUs);
    bool short(int from, int to) =>
        (to - from) / clip.speed < kMinClipUs || to - from < kMinClipUs;
    if (short(clip.inUs, start)) start = clip.inUs;
    if (short(end, clip.outUs)) end = clip.outUs;
    if ((end - start) / speed < kMinClipUs) {
      throw const EditException('This part is too short to change its speed.');
    }
    final pieces = <Clip>[];
    void piece(int from, int to, double speed) {
      if (to <= from) return;
      pieces.add(
        clip.copyWith(
          id: _piece(clip, pieces.length + 1),
          inUs: from,
          outUs: to,
          speed: speed,
          fadeUs: pieces.isEmpty ? clip.fadeUs : 0,
        ),
      );
    }

    piece(clip.inUs, start, clip.speed);
    piece(start, end, speed);
    piece(end, clip.outUs, clip.speed);
    return _replace(
      index,
      pieces.length == 1 ? [clip.copyWith(speed: speed)] : pieces,
    );
  }

  /// Cuts out what plays between two times of the project.
  EditDoc withoutRange(int startUs, int endUs) => removeFromClips({
    for (var i = 0; i < clips.length; i++)
      if (startUs < clipStartUs(i) + clips[i].durationUs &&
          endUs > clipStartUs(i))
        i: [
          (
            start:
                clips[i].inUs +
                ((startUs - clipStartUs(i)) * clips[i].speed).round(),
            end:
                clips[i].inUs +
                ((endUs - clipStartUs(i)) * clips[i].speed).round(),
          ),
        ],
  });

  /// Removes ranges given in original-media time from one clip.
  EditDoc removeFromClip(int index, List<Range> quiet) {
    final pieces = _without(clips[index], quiet);
    if (pieces.isEmpty) {
      throw const EditException(
        'That would remove the whole clip. Choose fewer sections.',
      );
    }
    return _replace(index, pieces);
  }

  /// Removes ranges given in original-media time from several clips.
  EditDoc removeFromClips(Map<int, List<Range>> ranges) {
    final next = [
      for (final (i, c) in clips.indexed)
        if (ranges[i] case final r? when r.isNotEmpty) ..._without(c, r) else c,
    ];
    if (next.isEmpty) {
      throw const EditException(
        'That would remove everything. Choose a shorter part.',
      );
    }
    return withClips(next);
  }

  List<Clip> _without(Clip clip, List<Range> quiet) {
    final pieces = <Clip>[];
    var from = clip.inUs;
    void keep(int a, int b) {
      if (b - a >= kMinClipUs) {
        pieces.add(
          clip.copyWith(
            id: _piece(clip, pieces.length + 1),
            inUs: a,
            outUs: b,
            fadeUs: pieces.isEmpty ? clip.fadeUs : 0,
          ),
        );
      }
    }

    final sorted = [...quiet]..sort((a, b) => a.start.compareTo(b.start));
    for (final r in sorted) {
      final start = r.start.clamp(clip.inUs, clip.outUs);
      final end = r.end.clamp(clip.inUs, clip.outUs);
      if (end <= from) continue;
      keep(from, start);
      from = end;
    }
    keep(from, clip.outUs);
    return pieces;
  }

  EditDoc addMedia(List<MediaSource> added, String Function() newId) {
    final kinds = {
      for (final s in [...sources, ...added]) s.hasVideo,
    };
    if (kinds.length > 1) {
      throw const EditException(
        'Video and audio-only files can’t be combined in one project yet.',
      );
    }
    return copyWith(
      sources: [...sources, ...added],
      clips: [
        ...clips,
        for (final s in added)
          Clip(id: newId(), sourceId: s.id, inUs: 0, outUs: s.durationUs),
      ],
    );
  }
}
