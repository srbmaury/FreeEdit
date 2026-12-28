import 'dart:math' as math;
import 'dart:ui' as ui show Clip;

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';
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
import 'panels/marks_panel.dart';

typedef _Span = ({String id, int start, int end});

const _maxLanes = 4;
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
  _Held? _held;
  late final MarkEdit _edit = ref.read(markEditProvider(widget.projectId));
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
        // Where the first text goes is clear when there is none yet.
        (widget._texts ? math.max(1, _lanes(_textSpans(doc)).count) : 0) *
            (_text + _gap) +
        [
              if (widget._narrations) _narrationSpans(doc),
              for (final hides in [true, false])
                if (widget._marks(hides)) _markSpans(doc, hides),
              if (widget._zooms) _zoomSpans(doc),
            ].fold(0, (rows, spans) => rows + _lanes(spans).count) *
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

  static List<_Span> _textSpans(EditDoc doc) => [
    for (final t in doc.texts) (id: t.id, start: t.startUs, end: t.endUs),
  ];
  static List<_Span> _narrationSpans(EditDoc doc) => [
    for (final n in doc.narrations) (id: n.id, start: n.startUs, end: n.endUs),
  ];
  static List<_Span> _markSpans(EditDoc doc, bool hides) => [
    for (final m in doc.marks)
      if (m.kind.hides == hides) (id: m.id, start: m.startUs, end: m.endUs),
  ];
  static List<_Span> _zoomSpans(EditDoc doc) => [
    for (final z in doc.zooms) (id: z.id, start: z.startUs, end: z.endUs),
  ];

  /// Puts things that show at the same time below each other, so that none of
  /// them is covered. An open tool needs the room itself.
  ({int count, Map<String, int> of}) _lanes(List<_Span> spans) {
    if (spans.isEmpty) return (count: 0, of: const {});
    if (widget.tool != null) return (count: 1, of: const {});
    final ends = <int>[], of = <String, int>{};
    for (final s in [...spans]..sort((a, b) => a.start.compareTo(b.start))) {
      var lane = ends.indexWhere((end) => end <= s.start);
      if (lane < 0 && ends.length < _maxLanes) {
        ends.add(0);
        lane = ends.length - 1;
      }
      if (lane < 0) lane = _maxLanes - 1;
      ends[lane] = math.max(ends[lane], s.end);
      of[s.id] = lane;
    }
    return (count: ends.length, of: of);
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
      final selected = state.selects(clip);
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
    void item(
      Object value,
      String id,
      double top,
      int start,
      int end,
      String text,
      Color color,
      VoidCallback onTap, {
      String? label,
      bool resizes = true,
    }) {
      final held = _held?.id == id ? _held : null;
      final from0 = held?.start ?? start;
      final to0 = held?.end ?? math.min(end, doc.durationUs);
      final left = _x(from0), width = _x(to0 - from0);
      if (held == null && (left > to || left + width < from)) return;
      // An open tool holds changes of its own.
      final edits = widget.tool == null;
      children.add(
        Positioned(
          key: ValueKey(id),
          left: half + left,
          width: math.max(4, width - 1),
          top: top,
          height: _text,
          child: Semantics(
            label: label,
            child: _Item(
              text: text,
              color: color,
              held: held != null,
              onTap: onTap,
              // Short ones leave no room for a finger between the handles.
              onHold: edits
                  ? (edge) => _hold(value, id, start, end, edge)
                  : null,
              edges:
                  edits &&
                  resizes &&
                  (width >= 56 || held != null && held.edge != _Edge.none),
              onMove: (dx) => _drag(doc, dx),
              onDone: _drop,
            ),
          ),
        ),
      );
    }

    final textLanes = _lanes(_textSpans(doc));
    for (final t in widget._texts ? doc.texts : const <TextItem>[]) {
      item(
        t,
        t.id,
        textTop + (textLanes.of[t.id] ?? 0) * (_text + _gap),
        t.startUs,
        t.endUs,
        t.text.replaceAll('\n', ' '),
        FeColors.textTrack,
        () => widget.onText(t),
      );
    }
    var top =
        textTop +
        (widget._texts ? math.max(1, textLanes.count) : 0) * (_text + _gap);
    void row<T extends Object>(
      Iterable<T> items,
      String label,
      ({String id, int start, int end, String text}) Function(T) read,
      ValueChanged<T> onTap,
      Color color, {
      bool resizes = true,
    }) {
      final lanes = _lanes([
        for (final value in items)
          if (read(value) case (:final id, :final start, :final end, text: _))
            (id: id, start: start, end: end),
      ]);
      for (final value in items) {
        final (:id, :start, :end, :text) = read(value);
        item(
          value,
          id,
          top + (lanes.of[id] ?? 0) * (_text + _gap),
          start,
          end,
          text,
          color,
          () => onTap(value),
          label: label,
          resizes: resizes,
        );
      }
      top += lanes.count * (_text + _gap);
    }

    row(
      widget._narrations ? doc.narrations : const <Narration>[],
      'Narration',
      (n) => (
        id: n.id,
        start: n.startUs,
        end: n.endUs,
        text: n.text.replaceAll('\n', ' '),
      ),
      widget.onNarration,
      FeColors.audioTrack,
      resizes: false,
    );
    for (final hides in [true, false].where(widget._marks)) {
      row(
        doc.marks.where((m) => m.kind.hides == hides),
        hides ? 'Hidden area' : 'Annotation',
        (m) => (id: m.id, start: m.startUs, end: m.endUs, text: m.kind.label),
        widget.onMark,
        FeColors.textTrack,
      );
    }
    row(
      widget._zooms ? doc.zooms : const <Zoom>[],
      'Zoom',
      (z) => (
        id: z.id,
        start: z.startUs,
        end: z.endUs,
        text: 'Zoom ${z.scale.toStringAsFixed(1)}×',
      ),
      widget.onZoom,
      FeColors.textTrack,
    );
    children.add(
      ValueListenableBuilder(
        valueListenable: _edit.range,
        builder: (context, range, _) => range == null
            ? const SizedBox.shrink()
            : Positioned(
                left: half + _x(range.start),
                width: math.max(2, _x(range.end - range.start)),
                top: videoTop,
                height: textTop - videoTop - _gap,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0x66000000),
                      border: Border.symmetric(
                        vertical: BorderSide(
                          color: context.fe.selected,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
    return Stack(clipBehavior: ui.Clip.none, children: children);
  }

  void _hold(Object value, String id, int start, int end, _Edge edge) {
    _editor.pause();
    HapticFeedback.selectionClick();
    final total = ref.read(editorProvider(widget.projectId)).doc.durationUs;
    setState(() => _held = _Held(value, id, edge, start, math.min(end, total)));
  }

  /// Follows a finger that is [dx] pixels from where it went down.
  void _drag(EditDoc doc, double dx) {
    final held = _held;
    if (held == null) return;
    final by = _us(dx), length = held.wasEnd - held.wasStart;
    final (least, most) = _room(doc, held);
    int? snapped;
    // Moments close to the finger attract it.
    int snap(int us) {
      final near = _us(8);
      int? best;
      for (final p in [
        0,
        doc.durationUs,
        _editor.preview.value.positionUs,
        for (var i = 1; i < doc.clips.length; i++) doc.clipStartUs(i),
      ]) {
        final off = (p - us).abs();
        if (off <= near && (best == null || off < (best - us).abs())) best = p;
      }
      snapped = best ?? snapped;
      return best ?? us;
    }

    int start = held.wasStart, end = held.wasEnd;
    switch (held.edge) {
      case _Edge.start:
        start = snap(start + by).clamp(least, math.max(least, end - _least));
      case _Edge.end:
        end = snap(end + by).clamp(math.min(most, start + _least), most);
      case _Edge.none:
        final from = start + by;
        start = snap(from);
        if (start == from) start = snap(from + length) - length;
        start = start.clamp(least, math.max(least, most - length));
        end = start + length;
    }
    if (snapped != null && snapped != held.snapped) {
      HapticFeedback.selectionClick();
    }
    setState(
      () => held
        ..start = start
        ..end = end
        ..snapped = snapped,
    );
  }

  /// Between which times it can be. Zooms and captions can't overlap.
  (int, int) _room(EditDoc doc, _Held held) {
    final others = switch (held.value) {
      Zoom() => [for (final z in doc.zooms) (z.id, z.startUs, z.endUs)],
      TextItem(isCaption: true) => [
        for (final t in doc.texts)
          if (t.isCaption) (t.id, t.startUs, t.endUs),
      ],
      _ => const <(String, int, int)>[],
    };
    var least = 0, most = math.max(doc.durationUs, held.wasEnd);
    for (final (id, start, end) in others) {
      if (id == held.id) continue;
      if (end <= held.wasStart) least = math.max(least, end);
      if (start >= held.wasEnd) most = math.min(most, start);
    }
    return (least, most);
  }

  void _drop() {
    final held = _held;
    if (held == null) return;
    setState(() => _held = null);
    if (held.start == held.wasStart && held.end == held.wasEnd) return;
    final doc = ref.read(editorProvider(widget.projectId)).doc;
    final id = held.id, start = held.start, end = held.end;
    _editor.apply(switch (held.value) {
      TextItem() => doc.copyWith(
        texts: [
          for (final t in doc.texts)
            t.id == id ? t.copyWith(startUs: start, endUs: end) : t,
        ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
      ),
      Mark() => doc.copyWith(
        marks: [
          for (final m in doc.marks)
            m.id == id ? m.copyWith(startUs: start, endUs: end) : m,
        ],
      ),
      Zoom() => doc.copyWith(
        zooms: [
          for (final z in doc.zooms)
            z.id == id ? z.copyWith(startUs: start, endUs: end) : z,
        ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
      ),
      _ => doc.copyWith(
        narrations: [
          for (final n in doc.narrations)
            n.id == id ? n.copyWith(startUs: start) : n,
        ],
      ),
    });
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

enum _Edge { none, start, end }

/// The shortest a text or a shape can become by dragging.
const _least = 100000;

/// Something on the timeline under a finger.
class _Held {
  _Held(this.value, this.id, this.edge, this.wasStart, this.wasEnd)
    : start = wasStart,
      end = wasEnd;
  final Object value;
  final String id;
  final _Edge edge;
  final int wasStart, wasEnd;
  int start, end;

  /// The moment it stuck to last.
  int? snapped;
}

/// A text, shape, zoom or narration. Hold it to move it, or drag an edge.
class _Item extends StatefulWidget {
  const _Item({
    required this.text,
    required this.color,
    required this.held,
    required this.edges,
    required this.onTap,
    required this.onHold,
    required this.onMove,
    required this.onDone,
  });
  final String text;
  final Color color;
  final bool held, edges;
  final VoidCallback onTap, onDone;

  /// Null when it can't be changed now.
  final ValueChanged<_Edge>? onHold;

  /// Called with the distance from where the finger went down.
  final ValueChanged<double> onMove;

  @override
  State<_Item> createState() => _ItemState();
}

class _ItemState extends State<_Item> {
  double _from = 0;

  Widget _grip(_Edge edge) => Positioned(
    left: edge == _Edge.start ? 0 : null,
    right: edge == _Edge.end ? 0 : null,
    top: 0,
    bottom: 0,
    width: 20,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragDown: (d) => _from = d.globalPosition.dx,
      onHorizontalDragStart: (_) => widget.onHold!(edge),
      onHorizontalDragUpdate: (d) => widget.onMove(d.globalPosition.dx - _from),
      onHorizontalDragEnd: (_) => widget.onDone(),
      onHorizontalDragCancel: widget.onDone,
      child: Align(
        alignment: edge == _Edge.start
            ? Alignment.centerLeft
            : Alignment.centerRight,
        child: Container(
          width: 3,
          height: 18,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: Colors.white70,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final holds = widget.onHold != null;
    final edges = widget.edges || widget.held;
    return GestureDetector(
      onLongPressStart: holds ? (_) => widget.onHold!(_Edge.none) : null,
      onLongPressMoveUpdate: holds
          ? (d) => widget.onMove(d.offsetFromOrigin.dx)
          : null,
      onLongPressEnd: holds ? (_) => widget.onDone() : null,
      onLongPressCancel: holds ? widget.onDone : null,
      child: Material(
        color: widget.color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(4),
          side: widget.held
              ? BorderSide(color: context.fe.selected, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: ui.Clip.hardEdge,
        child: Stack(
          children: [
            Positioned.fill(
              child: InkWell(
                onTap: widget.onTap,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: edges ? 14 : 6,
                    vertical: 8,
                  ),
                  child: Text(
                    widget.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
            ),
            if (holds && widget.edges) ...[
              _grip(_Edge.start),
              _grip(_Edge.end),
            ],
          ],
        ),
      ),
    );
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
      levels: clip.levels,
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
    this.levels = const [],
    this.visibleFrom = 0,
    this.visibleTo = double.infinity,
    this.marked = const [],
    this.markColor = const Color(0xB3121212),
  });

  final List<double> data;
  final int inUs, outUs;
  final double volume, visibleFrom, visibleTo;

  /// Parts with a volume of their own.
  final List<Level> levels;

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
      final us = inUs + x * usPerPx;
      final own = levels
          .where((l) => us >= l.startUs && us < l.endUs)
          .firstOrNull;
      final level =
          ((peak + 54) / 54).clamp(0.0, 1.0) *
          math.min(1, volume * (own?.volume ?? 1));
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
      old.levels != levels ||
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
