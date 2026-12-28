import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/drawing.dart';
import '../../../domain/format.dart';
import '../../../domain/project.dart';
import '../../../domain/timeline.dart';
import '../editor_controller.dart';
import 'controls.dart';
import 'marks_panel.dart';
import 'panel.dart';

/// Draws on the preview with a finger.
class DrawPanel extends ConsumerStatefulWidget {
  const DrawPanel(
    this.projectId, {
    super.key,
    this.item,
    required this.onClose,
  });
  final String projectId;

  /// The drawing that was tapped, if any.
  final Mark? item;
  final VoidCallback onClose;

  @override
  ConsumerState<DrawPanel> createState() => _DrawPanelState();
}

enum _Pen { pen, marker, eraser }

class _DrawPanelState extends ConsumerState<DrawPanel> {
  late final MarkEdit _edit = ref.read(markEditProvider(widget.projectId));
  late final EditorController _editor = ref.read(
    editorProvider(widget.projectId).notifier,
  );
  late final EditDoc _doc = ref.read(editorProvider(widget.projectId)).doc;
  late List<Mark> _marks = [
    for (final m in _doc.marks)
      if (m.kind == MarkKind.drawing) m,
  ];
  late String _id;
  _Pen _pen = _Pen.pen;

  /// Shapes of other tools that became part of a drawing here.
  final Set<String> _absorbed = {};

  /// Where the eraser was last, in widths of the canvas.
  Offset? _finger;

  /// The drawing as it was before the finger touched the preview.
  Mark? _before;
  int _color = 0xFFF87171;
  double _width = .012;
  bool _changed = false;

  double get _aspect => _doc.canvas.width / _doc.canvas.height;

  Mark? get _mark => _marks.where((m) => m.id == _id).firstOrNull;

  @override
  void initState() {
    super.initState();
    final at = _editor.preview.value.positionUs;
    final open =
        widget.item ??
        _marks.where((m) => at >= m.startUs && at < m.endUs).firstOrNull;
    _id = open?.id ?? ProjectId.next();
    _edit
      ..onDraw = _draw
      ..onDrawn = _drawn;
    // The preview can't be told while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (open != null && (at < open.startUs || at >= open.endUs)) {
        _editor.seek(open.startUs);
      }
      _show();
    });
  }

  @override
  void dispose() {
    _edit
      ..onDraw = null
      ..onDrawn = null;
    final edit = _edit;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (edit.onDraw == null) edit.showDrawing(null);
    });
    super.dispose();
  }

  /// A new drawing covers the whole canvas and starts at the playhead.
  Mark _blank() {
    final total = _doc.durationUs;
    final at = _editor.preview.value.positionUs.clamp(
      0,
      total > 1000000 ? total - 1000000 : 0,
    );
    return Mark(
      id: _id,
      kind: MarkKind.drawing,
      startUs: at,
      endUs: (at + 3000000).clamp(1, total),
      w: 1,
      h: 1,
    );
  }

  EditDoc get _result => _doc.copyWith(
    marks: [
      for (final m in _doc.marks)
        if (m.kind != MarkKind.drawing && !_absorbed.contains(m.id)) m,
      for (final m in _marks)
        if (m.strokes.isNotEmpty) m,
    ],
  );

  /// The app draws the open drawing itself, so lines follow the finger. Only
  /// the engine can fill it with a picture, so then it draws it in between.
  void _show() {
    final mark = _mark ?? _blank();
    final filled = mark.fillUri.isNotEmpty;
    _edit.showDrawing(mark, paint: !filled || _before != null);
    final result = _result;
    final view = result.flat.copyWith(
      marks: [
        for (final m in result.marks)
          if (m.id != _id)
            m
          else if (filled)
            (_before ?? m).copyWith(motion: MarkMotion.none),
      ],
    );
    if (_changed) {
      _editor.tryOut(result, view: view);
    } else {
      _editor.lookAt(view);
    }
  }

  void _set(Mark mark) {
    setState(() {
      _marks = [
        for (final m in _marks)
          if (m.id != mark.id) m,
        mark,
      ];
      _changed = true;
    });
    _show();
  }

  void _draw(Offset at, {required bool start}) {
    var mark = _mark;
    final now = _editor.preview.value.positionUs;
    if (mark == null || mark.strokes.isEmpty) {
      if (_pen == _Pen.eraser) return;
      // The first line may go anywhere.
      mark = (mark ?? _blank()).copyWith(x: .5, y: .5, w: 1, h: 1, rotation: 0);
    } else if (start && (now < mark.startUs || now >= mark.endUs)) {
      _editor.seek(mark.startUs);
    }
    if (start) {
      _editor.pause();
      _before = mark;
      _finger = null;
    }
    final (dx, dy) = turn(
      at.dx - mark.x,
      at.dy - mark.y,
      -mark.rotation,
      _aspect,
    );
    final x = dx / mark.w + .5, y = dy / mark.h + .5;
    if (_pen == _Pen.eraser) return _erase(mark, x, y);
    final strokes = [...mark.strokes];
    if (start) {
      if (strokes.length >= kMaxStrokes) {
        return showMessage(context, 'This drawing is full. Start another one.');
      }
      // Thickness is the same in every shape of video.
      final canvas = _doc.canvas;
      final short = canvas.width < canvas.height
          ? 1.0
          : canvas.height / canvas.width;
      strokes.add(
        Stroke(
          [x, y],
          _width * (_pen == _Pen.marker ? 4 : 1) * short / mark.w,
          _pen == _Pen.marker ? _color & 0xFFFFFF | 0x66000000 : _color,
        ),
      );
    } else {
      if (strokes.isEmpty) return;
      final last = strokes.removeLast();
      final p = last.points;
      final far =
          (x - p[p.length - 2]).abs() + (y - p[p.length - 1]).abs() > .002;
      if (!far || p.length >= kMaxStrokePoints * 2) return;
      strokes.add(Stroke([...p, x, y], last.width, last.color));
    }
    _set(mark.copyWith(strokes: strokes));
  }

  /// The finger left the preview.
  void _drawn() {
    if (_before == null) return;
    _before = null;
    final mark = _mark;
    // The box fits the lines, so that turning and growing look right.
    if (mark != null && _changed) _set(mark.tight(_aspect));
  }

  /// Removes the lines that the finger crossed on its way to a place inside the
  /// drawing.
  void _erase(Mark mark, double x, double y) {
    // Everything is measured in widths of the canvas.
    final h = mark.h / _aspect;
    Offset place(double x, double y) => Offset(x * mark.w, y * h);
    final to = place(x, y), from = _finger ?? to;
    _finger = to;
    // A quick finger is only seen here and there.
    final steps = ((to - from).distance / .01).ceil();
    final fingers = [
      for (var i = 0; i <= steps; i++)
        steps == 0 ? to : Offset.lerp(from, to, i / steps)!,
    ];
    bool touched(Stroke s, Offset finger) {
      final reach = math.max(.02, s.width * mark.w / 2 + .01);
      final p = s.points;
      var from = place(p[0], p[1]);
      if ((finger - from).distance < reach) return true;
      for (var i = 2; i < p.length; i += 2) {
        final to = place(p[i], p[i + 1]);
        final line = to - from, off = finger - from;
        final length = line.distanceSquared;
        final k = length == 0
            ? 0.0
            : ((off.dx * line.dx + off.dy * line.dy) / length).clamp(0.0, 1.0);
        if ((off - line * k).distance < reach) return true;
        from = to;
      }
      return false;
    }

    final left = [
      for (final s in mark.strokes)
        if (!fingers.any((f) => touched(s, f))) s,
    ];
    if (left.length < mark.strokes.length) _set(mark.copyWith(strokes: left));
  }

  /// Everything that can become part of the open drawing.
  List<Mark> get _others => [
    for (final m in _result.marks)
      if (m.id != _id && m.joins) m,
  ];

  void _join(Mark other) {
    try {
      final joined = _mark!.joined([other], _aspect);
      if (other.kind == MarkKind.drawing) {
        _marks = [
          for (final m in _marks)
            if (m.id != other.id) m,
        ];
      } else {
        _absorbed.add(other.id);
      }
      _set(joined);
    } on EditException catch (e) {
      showMessage(context, e.message);
    }
  }

  void _split() {
    final parts = _mark!.apart(_aspect, ProjectId.next);
    setState(() {
      _marks = [
        for (final m in _marks)
          if (m.id != _id) m,
        ...parts,
      ];
      _changed = true;
    });
    _show();
    showMessage(
      context,
      '${parts.length} separate drawings now. You are editing the first.',
    );
  }

  void _open(Mark mark) {
    setState(() => _id = mark.id);
    final at = _editor.preview.value.positionUs;
    if (at < mark.startUs || at >= mark.endUs) _editor.seek(mark.startUs);
    _show();
  }

  @override
  Widget build(BuildContext context) {
    final mark = _mark;
    final drawn = mark != null && mark.strokes.isNotEmpty;
    return ToolPanel(
      title: 'Draw',
      hint: _pen == _Pen.eraser
          ? 'Touch a line on the preview to remove it.'
          : 'Draw on the preview with your finger.',
      onClose: widget.onClose,
      unsaved: _changed,
      onApply: _changed ? () => _editor.apply(_result) : null,
      children: [
        if (_marks.length > 1)
          ChoiceRow(
            label: 'Drawing',
            options: {
              for (final (i, m) in _marks.indexed) m.id: 'Drawing ${i + 1}',
            },
            value: _id,
            onChanged: (id) => _open(_marks.firstWhere((m) => m.id == id)),
          ),
        ChoiceRow(
          label: 'Draw with',
          options: const {
            _Pen.pen: 'Pen',
            _Pen.marker: 'Highlighter',
            _Pen.eraser: 'Eraser',
          },
          value: _pen,
          onChanged: (v) => setState(() {
            _pen = v;
            if (v == _Pen.marker && _color == 0xFFF87171) _color = 0xFFFACC15;
          }),
        ),
        if (_pen != _Pen.eraser) ...[
          ColorRow(value: _color, onChanged: (v) => setState(() => _color = v)),
          LabeledSlider(
            label: 'Thickness',
            value: _width,
            min: .004,
            max: .04,
            format: (v) => '${(v * 1000).round() / 10}%',
            onChanged: (v) => setState(() => _width = v),
          ),
        ],
        if (drawn) ...[
          OutlinedButton.icon(
            onPressed: () => _set(
              mark.copyWith(
                strokes: mark.strokes.sublist(0, mark.strokes.length - 1),
              ),
            ),
            icon: const Icon(Icons.undo),
            label: const Text('Remove last line'),
          ),
          if (mark.canFill)
            FillControls(mark: mark, onChanged: _set)
          else
            Text(
              'To fill a shape, end its line where it began.',
              style: context.text.bodySmall,
            ),
          MarkLookControls(mark: mark, onChanged: _set),
          MarkMotionControls(mark: mark, onChanged: _set),
          MarkTimes(
            mark: mark,
            totalUs: _doc.durationUs,
            now: () => _editor.preview.value.positionUs,
            onChanged: _set,
          ),
          if (_others.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Group with this drawing, to move and fill them together',
                  style: context.text.bodySmall,
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final m in _others)
                      ActionChip(
                        avatar: const Icon(Icons.add, size: 18),
                        label: Text(
                          '${m.kind.label} at ${timecode(m.startUs)}',
                        ),
                        onPressed: () => _join(m),
                      ),
                  ],
                ),
              ],
            ),
          if (mark.strokes.length > 1)
            OutlinedButton.icon(
              onPressed: _split,
              icon: const Icon(Icons.call_split),
              label: const Text('Ungroup into single lines'),
            ),
          CopyButtons(
            onDuplicate: () {
              final copy = mark.copyWith(
                id: ProjectId.next(),
                x: mark.x > .8 ? mark.x - .06 : mark.x + .06,
                y: mark.y > .8 ? mark.y - .06 : mark.y + .06,
              );
              _id = copy.id;
              _set(copy);
            },
            onCopy: () {
              ref.read(copiedStyleProvider.notifier).mark(mark);
              showMessage(context, 'Style copied. Paste it on another shape.');
            },
            onPaste: switch (ref.watch(copiedStyleProvider).mark) {
              final style? when !style.kind.hides => () => _set(
                mark.styled(style),
              ),
              _ => null,
            },
          ),
          OutlinedButton.icon(
            onPressed: () {
              setState(() => _id = ProjectId.next());
              _show();
            },
            icon: const Icon(Icons.add),
            label: const Text('Start another drawing'),
          ),
          OutlinedButton.icon(
            onPressed: () => _set(mark.copyWith(strokes: const [])),
            icon: const Icon(Icons.delete_outline),
            label: const Text('Delete drawing'),
          ),
        ],
      ],
    );
  }
}

/// Shows the open drawing on the preview and lets a finger add to it.
class DrawingBoard extends StatelessWidget {
  const DrawingBoard({super.key, required this.edit, required this.editor});
  final MarkEdit edit;
  final EditorController editor;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: edit.drawing,
    builder: (context, mark, _) => mark == null
        ? const SizedBox.shrink()
        : LayoutBuilder(
            builder: (context, box) {
              Offset at(Offset p) =>
                  Offset(p.dx / box.maxWidth, p.dy / box.maxHeight);
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanDown: (d) =>
                    edit.onDraw?.call(at(d.localPosition), start: true),
                onPanUpdate: (d) =>
                    edit.onDraw?.call(at(d.localPosition), start: false),
                onPanEnd: (_) => edit.onDrawn?.call(),
                onPanCancel: () => edit.onDrawn?.call(),
                child: ValueListenableBuilder(
                  valueListenable: editor.preview,
                  builder: (context, p, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _StrokesPainter(
                      edit.paints &&
                              p.positionUs >= mark.startUs &&
                              p.positionUs < mark.endUs
                          ? mark
                          : null,
                    ),
                  ),
                ),
              );
            },
          ),
  );
}

/// Draws like the engines do.
class _StrokesPainter extends CustomPainter {
  const _StrokesPainter(this.mark);
  final Mark? mark;

  @override
  void paint(Canvas canvas, Size size) {
    final m = mark;
    if (m == null) return;
    canvas.clipRect(Offset.zero & size);
    final box = Rect.fromCenter(
      center: Offset(m.x * size.width, m.y * size.height),
      width: m.w * size.width,
      height: m.h * size.height,
    );
    canvas
      ..translate(box.center.dx, box.center.dy)
      ..rotate(m.rotation * math.pi / 180)
      ..translate(-box.center.dx, -box.center.dy);
    final faint = m.opacity < 1;
    if (faint) {
      canvas.saveLayer(
        null,
        Paint()..color = Color.fromRGBO(0, 0, 0, m.opacity),
      );
    }
    Path path(Stroke s) {
      final p = s.points;
      Offset at(int i) =>
          Offset(box.left + p[i] * box.width, box.top + p[i + 1] * box.height);
      final path = Path()..moveTo(at(0).dx, at(0).dy);
      if (p.length == 2) path.lineTo(at(0).dx + .01, at(0).dy);
      for (var i = 2; i < p.length; i += 2) {
        path.lineTo(at(i).dx, at(i).dy);
      }
      return path;
    }

    if (m.fill case final fill?) {
      var inside = Path();
      for (final s in m.strokes.where((s) => s.closed)) {
        inside = Path.combine(ui.PathOperation.union, inside, path(s)..close());
      }
      canvas.drawPath(inside, Paint()..color = Color(fill));
    }
    for (final s in m.strokes) {
      canvas.drawPath(
        path(s),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = s.width * box.width
          ..color = Color(s.color),
      );
    }
    if (faint) canvas.restore();
  }

  @override
  bool shouldRepaint(_StrokesPainter old) => old.mark != mark;
}
