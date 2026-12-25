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
    );
  }

  /// Where the footage shown between two times ends up in [next].
  (int, int)? _follow(int startUs, int endUs, EditDoc next) {
    int? start, end;
    var oldStart = 0;
    for (var i = 0; i < clips.length; i++) {
      final clip = clips[i];
      // Text in a crossfade belongs to the clip that is appearing.
      final oldEnd =
          oldStart +
          clip.durationUs -
          (i + 1 < clips.length ? clips[i + 1].fadeUs : 0);
      final from = startUs > oldStart ? startUs : oldStart;
      final to = endUs < oldEnd ? endUs : oldEnd;
      if (from < to) {
        final srcFrom = clip.inUs + ((from - oldStart) * clip.speed).round();
        final srcTo = clip.inUs + ((to - oldStart) * clip.speed).round();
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
      oldStart = oldEnd;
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

  /// Removes ranges given in original-media time from one clip.
  EditDoc removeFromClip(int index, List<Range> quiet) {
    final clip = clips[index];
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
    if (pieces.isEmpty) {
      throw const EditException(
        'That would remove the whole clip. Choose fewer sections.',
      );
    }
    return _replace(index, pieces);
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
