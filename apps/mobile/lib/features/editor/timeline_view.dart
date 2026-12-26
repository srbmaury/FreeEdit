import 'dart:math' as math;
import 'dart:ui' as ui show Clip;

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/media/media_engine.dart';
import '../tools/tool.dart';
import 'editor_controller.dart';

const _ruler = 24.0, _video = 56.0, _audio = 48.0, _text = 36.0, _gap = 4.0;

/// The playhead stays in the middle and the footage scrolls under it.
class TimelineView extends ConsumerStatefulWidget {
  const TimelineView({
    super.key,
    required this.projectId,
    required this.onText,
    required this.onJoin,
    required this.onNarration,
    required this.onMark,
    required this.onZoom,
    this.tool,
  });

  final String projectId;

  /// The open tool. The timeline then shows only the clips and that tool's own
  /// row, so that the tool's controls have room.
  final Tool? tool;

  bool _shows(Set<Tool> tools) => tool == null || tools.contains(tool);
  bool get _texts => _shows(const {Tool.text, Tool.subtitles});
  bool get _narrations => _shows(const {Tool.narration});
  bool get _zooms => _shows(const {Tool.zoom});
  bool _marks(bool hides) =>
      _shows(hides ? const {Tool.hide} : const {Tool.annotate, Tool.draw});
  final ValueChanged<TextItem?> onText;

  /// Called with the clip after the join that was tapped.
  final ValueChanged<int> onJoin;
  final ValueChanged<Narration> onNarration;
  final ValueChanged<Mark> onMark;
  final ValueChanged<Zoom> onZoom;

  @override
  ConsumerState<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends ConsumerState<TimelineView> {
  final _scroll = ScrollController();
  double _scale = 48; // Pixels per second.
  double _pinchStart = 48;
  bool _dragging = false;
  int _pointers = 0;
  late final EditorController _editor = ref.read(
    editorProvider(widget.projectId).notifier,
  );

  @override
  void initState() {
    super.initState();
    _editor.preview.addListener(_follow);
    // Opening and closing a tool makes a new timeline.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });
  }

  @override
  void dispose() {
    _editor.preview.removeListener(_follow);
    _scroll.dispose();
    super.dispose();
  }

  double _x(int us) => us / 1000000 * _scale;
  int _us(double x) => (x / _scale * 1000000).round();

  void _follow() {
    if (_dragging || !_scroll.hasClients) return;
    final target = _x(_editor.preview.value.positionUs)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    if ((target - _scroll.offset).abs() > .5) _scroll.jumpTo(target);
  }

  void _zoom(double scale) {
    setState(() => _scale = scale.clamp(4, 240));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _follow();
    });
  }

  bool _onScroll(ScrollNotification n) {
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _dragging = true;
      _editor.pause();
    } else if (n is ScrollUpdateNotification && _dragging) {
      _editor.seek(_us(n.metrics.pixels));
    } else if (n is ScrollEndNotification && _dragging) {
      _dragging = false;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorProvider(widget.projectId));
    final doc = state.shown;
    final height =
        _ruler +
        (doc.hasVideo ? _video + _gap : 0) +
        _audio +
        _gap +
        (widget._texts ? _text + _gap : 0) +
        (widget._narrations && doc.narrations.isNotEmpty ? _text + _gap : 0) +
        (widget._zooms && doc.zooms.isNotEmpty ? _text + _gap : 0) +
        [true, false]
                .where(
                  (hides) =>
                      widget._marks(hides) &&
                      doc.marks.any((m) => m.kind.hides == hides),
                )
                .length *
            (_text + _gap);
    return ColoredBox(
      color: context.fe.surface,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: height,
            child: LayoutBuilder(
              builder: (context, box) {
                final half = box.maxWidth / 2;
                final width = _x(doc.durationUs);
                return Listener(
                  onPointerDown: (_) => setState(() => _pointers++),
                  onPointerUp: (_) => setState(() => _pointers--),
                  onPointerCancel: (_) => setState(() => _pointers--),
                  child: GestureDetector(
                    onScaleStart: (_) => _pinchStart = _scale,
                    onScaleUpdate: (d) {
                      if (d.pointerCount > 1) _zoom(_pinchStart * d.scale);
                    },
                    child: Stack(
                      children: [
                        NotificationListener<ScrollNotification>(
                          onNotification: _onScroll,
                          child: SingleChildScrollView(
                            controller: _scroll,
                            scrollDirection: Axis.horizontal,
                            physics: _pointers > 1
                                ? const NeverScrollableScrollPhysics()
                                : const ClampingScrollPhysics(),
                            child: SizedBox(
                              width: width + half * 2,
                              height: height,
                              child: AnimatedBuilder(
                                animation: _scroll,
                                builder: (context, _) =>
                                    _tracks(context, state, half, box.maxWidth),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: half - 1,
                          top: 0,
                          bottom: 0,
                          child: IgnorePointer(
                            child: Container(width: 2, color: context.fe.text),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (widget.tool == null)
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: doc.hasVideo ? () => widget.onText(null) : null,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add text'),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Back 0.1 seconds',
                      onPressed: () => _step(-100000),
                      icon: const Icon(Icons.keyboard_arrow_left),
                    ),
                    IconButton(
                      tooltip: 'Forward 0.1 seconds',
                      onPressed: () => _step(100000),
                      icon: const Icon(Icons.keyboard_arrow_right),
                    ),
                    IconButton(
                      tooltip: 'Zoom timeline out',
                      onPressed: () => _zoom(_scale / 1.5),
                      icon: const Icon(Icons.zoom_out),
                    ),
                    IconButton(
                      tooltip: 'Zoom timeline in',
                      onPressed: () => _zoom(_scale * 1.5),
                      icon: const Icon(Icons.zoom_in),
                    ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }

  void _step(int us) {
    _editor.pause();
    _editor.seek(_editor.preview.value.positionUs + us);
  }

  Widget _tracks(
    BuildContext context,
    EditorState state,
    double half,
    double view,
  ) {
    final doc = state.shown;
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    // Only what is near the visible part is built, however long the video is.
    final from = offset - half - 80, to = offset + half + 80;
    final videoTop = _ruler;
    final audioTop = _ruler + (doc.hasVideo ? _video + _gap : 0);
    final textTop = audioTop + _audio + _gap;
    final children = <Widget>[
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: _ruler,
        child: CustomPaint(
          painter: _RulerPainter(
            origin: half,
            scale: _scale,
            from: from,
            to: to,
            maxUs: doc.durationUs,
            color: context.fe.muted,
          ),
        ),
      ),
    ];
    final joins = <Widget>[];
    for (var i = 0; i < doc.clips.length; i++) {
      final clip = doc.clips[i];
      final source = doc.source(clip);
      final left = _x(doc.clipStartUs(i)), width = _x(clip.durationUs);
      if (i > 0 && left >= from && left <= to) {
        final fade = _x(clip.fadeUs);
        // Short clips have no room for a button unless they already blend.
        if (fade > 0 || math.min(width, _x(doc.clips[i - 1].durationUs)) > 72) {
          joins.addAll(
            _join(i, half + left, fade, videoTop, textTop - videoTop - _gap),
          );
        }
      }
      if (left > to || left + width < from) continue;
      final selected = i == state.selected;
      if (source.hasVideo) {
        children.addAll(
          _thumbs(
            clip,
            source,
            half + left,
            width,
            half + from,
            half + to,
            videoTop,
          ),
        );
      }
      children.add(
        Positioned(
          left: half + left,
          width: math.max(1, width - 1),
          top: audioTop,
          height: _audio,
          child: source.hasAudio
              ? _Waveform(
                  clip: clip,
                  uri: source.uri,
                  visibleFrom: from - left,
                  visibleTo: to - left,
                )
              : ColoredBox(
                  color: context.fe.raised,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '  No sound',
                      style: context.text.bodySmall,
                      overflow: TextOverflow.clip,
                      softWrap: false,
                    ),
                  ),
                ),
        ),
      );
      children.add(
        Positioned(
          left: half + left,
          width: math.max(1, width - 1),
          top: videoTop,
          height: textTop - videoTop - _gap,
          child: Semantics(
            button: true,
            selected: selected,
            label:
                'Clip ${i + 1} of ${doc.clips.length}, '
                '${timecode(clip.durationUs, tenths: true)}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _editor.select(i),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: selected
                      ? Border.all(color: context.fe.selected, width: 2)
                      : null,
                ),
              ),
            ),
          ),
        ),
      );
    }
    children.addAll(joins);
    for (final t in widget._texts ? doc.texts : const <TextItem>[]) {
      final left = _x(t.startUs), width = _x(t.endUs - t.startUs);
      if (left > to || left + width < from) continue;
      children.add(
        Positioned(
          left: half + left,
          width: math.max(4, width - 1),
          top: textTop,
          height: _text,
          child: Material(
            color: FeColors.textTrack,
            borderRadius: BorderRadius.circular(4),
            clipBehavior: ui.Clip.hardEdge,
            child: InkWell(
              onTap: () => widget.onText(t),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Text(
                  t.text.replaceAll('\n', ' '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
          ),
        ),
      );
    }
    var top = textTop + (widget._texts ? _text + _gap : 0);
    void row<T>(
      Iterable<T> items,
      String label,
      ({int start, int end, String text}) Function(T) read,
      ValueChanged<T> onTap,
      Color color,
    ) {
      if (items.isEmpty) return;
      for (final item in items) {
        final (:start, :end, :text) = read(item);
        final left = _x(start),
            width = _x(math.min(end, doc.durationUs) - start);
        if (left > to || left + width < from) continue;
        children.add(
          Positioned(
            left: half + left,
            width: math.max(4, width - 1),
            top: top,
            height: _text,
            child: Semantics(
              label: label,
              child: Material(
                color: color,
                borderRadius: BorderRadius.circular(4),
                clipBehavior: ui.Clip.hardEdge,
                child: InkWell(
                  onTap: () => onTap(item),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 8,
                    ),
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
      top += _text + _gap;
    }

    row(
      widget._narrations ? doc.narrations : const <Narration>[],
      'Narration',
      (n) =>
          (start: n.startUs, end: n.endUs, text: n.text.replaceAll('\n', ' ')),
      widget.onNarration,
      FeColors.audioTrack,
    );
    for (final hides in [true, false].where(widget._marks)) {
      row(
        doc.marks.where((m) => m.kind.hides == hides),
        hides ? 'Hidden area' : 'Annotation',
        (m) => (start: m.startUs, end: m.endUs, text: m.kind.label),
        widget.onMark,
        FeColors.textTrack,
      );
    }
    row(
      widget._zooms ? doc.zooms : const <Zoom>[],
      'Zoom',
      (z) => (
        start: z.startUs,
        end: z.endUs,
        text: 'Zoom ${z.scale.toStringAsFixed(1)}×',
      ),
      widget.onZoom,
      FeColors.textTrack,
    );
    return Stack(clipBehavior: ui.Clip.none, children: children);
  }

  /// Shades the part where two clips blend, and opens the transition.
  Iterable<Widget> _join(
    int index,
    double left,
    double fade,
    double top,
    double height,
  ) sync* {
    if (fade > 0) {
      yield Positioned(
        left: left,
        width: fade,
        top: top,
        height: height,
        child: const IgnorePointer(child: ColoredBox(color: Color(0x66000000))),
      );
    }
    yield Positioned(
      left: left + fade / 2 - 24,
      width: 48,
      top: top + height / 2 - 24,
      height: 48,
      child: IconButton(
        tooltip: 'Transition between clips $index and ${index + 1}',
        onPressed: () => widget.onJoin(index),
        icon: DecoratedBox(
          decoration: BoxDecoration(
            color: fade > 0 ? context.fe.selected : context.fe.surface,
            shape: BoxShape.circle,
            border: Border.all(color: context.fe.muted),
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Icon(
              Icons.compare,
              size: 16,
              color: fade > 0 ? context.fe.surface : context.fe.text,
            ),
          ),
        ),
      ),
    );
  }

  Iterable<Widget> _thumbs(
    Clip clip,
    MediaSource source,
    double left,
    double width,
    double from,
    double to,
    double top,
  ) sync* {
    const steps = [500, 1000, 2000, 5000, 10000, 30000, 60000]; // ms
    const tile = 72.0;
    final perTile = tile / _scale * clip.speed * 1000;
    final step = steps.firstWhere(
      (s) => s >= perTile * .7,
      orElse: () => 60000,
    );
    final count = (width / tile).ceil();
    final first = math.max(0, ((from - left) / tile).floor());
    for (var i = first; i < count && left + i * tile < to; i++) {
      final at = clip.inUs + i * perTile * 1000;
      final time = at ~/ (step * 1000) * step * 1000;
      yield Positioned(
        left: left + i * tile,
        width: math.min(tile, math.max(1, width - 1 - i * tile)),
        top: top,
        height: _video,
        child: Consumer(
          builder: (context, ref, _) => ThumbImage(
            ref.watch(thumbProvider((uri: source.uri, timeUs: time))).value,
          ),
        ),
      );
    }
  }
}

class _Waveform extends ConsumerWidget {
  const _Waveform({
    required this.clip,
    required this.uri,
    required this.visibleFrom,
    required this.visibleTo,
  });

  final Clip clip;
  final String uri;
  final double visibleFrom, visibleTo;

  @override
  Widget build(BuildContext context, WidgetRef ref) => CustomPaint(
    painter: WaveformPainter(
      data: ref.watch(loudnessProvider(uri)).value ?? const [],
      inUs: clip.inUs,
      outUs: clip.outUs,
      volume: clip.volume,
      visibleFrom: visibleFrom,
      visibleTo: visibleTo,
    ),
  );
}

class WaveformPainter extends CustomPainter {
  const WaveformPainter({
    required this.data,
    required this.inUs,
    required this.outUs,
    this.volume = 1,
    this.visibleFrom = 0,
    this.visibleTo = double.infinity,
    this.marked = const [],
    this.markColor = const Color(0xB3121212),
  });

  final List<double> data;
  final int inUs, outUs;
  final double volume, visibleFrom, visibleTo;

  /// Sections to dim, in original-media time.
  final List<Range> marked;
  final Color markColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = FeColors.audioTrack);
    if (data.isEmpty || outUs <= inUs) return;
    final paint = Paint()
      ..color = FeColors.audioWave
      ..strokeWidth = 2;
    final usPerPx = (outUs - inUs) / size.width;
    final first = (math.max(0.0, visibleFrom) / 4).floor() * 4.0;
    final last = math.min(size.width, visibleTo);
    for (var x = first; x < last; x += 4) {
      final a = ((inUs + x * usPerPx) / kLoudnessWindowUs).floor();
      final b = math.max(
        a + 1,
        ((inUs + (x + 4) * usPerPx) / kLoudnessWindowUs).ceil(),
      );
      if (a >= data.length) break;
      var peak = -120.0;
      // Sampling keeps painting cheap when a pixel covers many windows.
      final step = math.max(1, (b - a) ~/ 24);
      for (var i = a; i < b && i < data.length; i += step) {
        peak = math.max(peak, data[i]);
      }
      final level = ((peak + 54) / 54).clamp(0.0, 1.0) * math.min(1, volume);
      final h = math.max(1.0, level * (size.height - 8) / 2);
      canvas.drawLine(
        Offset(x + 1, size.height / 2 - h),
        Offset(x + 1, size.height / 2 + h),
        paint,
      );
    }
    final dim = Paint()..color = markColor;
    for (final r in marked) {
      canvas.drawRect(
        Rect.fromLTRB(
          (r.start - inUs) / usPerPx,
          0,
          (r.end - inUs) / usPerPx,
          size.height,
        ),
        dim,
      );
    }
  }

  @override
  bool shouldRepaint(WaveformPainter old) =>
      old.data != data ||
      old.inUs != inUs ||
      old.outUs != outUs ||
      old.volume != volume ||
      old.visibleFrom != visibleFrom ||
      old.visibleTo != visibleTo ||
      old.marked != marked;
}

class _RulerPainter extends CustomPainter {
  const _RulerPainter({
    required this.origin,
    required this.scale,
    required this.from,
    required this.to,
    required this.maxUs,
    required this.color,
  });

  final double origin, scale, from, to;
  final int maxUs;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const steps = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600];
    final step = steps.firstWhere((s) => s * scale >= 64, orElse: () => 600);
    final first = math.max(0, (from / scale / step).floor() * step);
    for (var s = first; s * scale <= to && s * 1000000 <= maxUs; s += step) {
      final label = TextPainter(
        text: TextSpan(
          text: timecode(s * 1000000),
          style: timecodeStyle.copyWith(color: color, fontSize: 11),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(origin + s * scale + 3, 4));
      canvas.drawLine(
        Offset(origin + s * scale, 6),
        Offset(origin + s * scale, size.height - 2),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RulerPainter old) =>
      old.scale != scale || old.from != from || old.maxUs != maxUs;
}
