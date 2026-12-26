import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/widgets.dart';
import '../../../domain/project.dart';
import '../editor_controller.dart';
import 'marks_panel.dart';
import 'panel.dart';
import 'text_panels.dart';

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
  bool _marker = false;
  int _color = 0xFFF87171;
  double _width = .012;
  bool _changed = false;

  Mark? get _mark => _marks.where((m) => m.id == _id).firstOrNull;

  @override
  void initState() {
    super.initState();
    final at = _editor.preview.value.positionUs;
    final open =
        widget.item ??
        _marks.where((m) => at >= m.startUs && at < m.endUs).firstOrNull;
    _id = open?.id ?? ProjectId.next();
    _edit.onDraw = _draw;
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
    _edit.onDraw = null;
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
        if (m.kind != MarkKind.drawing) m,
      for (final m in _marks)
        if (m.strokes.isNotEmpty) m,
    ],
  );

  /// The app draws the open drawing itself, so lines follow the finger.
  void _show() {
    _edit.showDrawing(_mark ?? _blank());
    final result = _result;
    final view = result.copyWith(
      marks: [
        for (final m in result.marks)
          if (m.id != _id) m,
      ],
      zooms: const [],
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
      mark = mark ?? _blank();
    } else if (start && (now < mark.startUs || now >= mark.endUs)) {
      _editor.seek(mark.startUs);
    }
    if (start) _editor.pause();
    final x = (at.dx - mark.x + mark.w / 2) / mark.w;
    final y = (at.dy - mark.y + mark.h / 2) / mark.h;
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
          (_width * (_marker ? 4 : 1) * short / mark.w).clamp(0, 1),
          _marker ? _color & 0xFFFFFF | 0x66000000 : _color,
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

  @override
  Widget build(BuildContext context) {
    final mark = _mark;
    final drawn = mark != null && mark.strokes.isNotEmpty;
    return ToolPanel(
      title: 'Draw',
      hint: 'Draw on the preview with your finger.',
      onClose: widget.onClose,
      unsaved: _changed,
      onApply: _changed ? () => _editor.apply(_result) : null,
      children: [
        ChoiceRow(
          label: 'Draw with',
          options: const {false: 'Pen', true: 'Highlighter'},
          value: _marker,
          onChanged: (v) => setState(() {
            _marker = v;
            if (v && _color == 0xFFF87171) _color = 0xFFFACC15;
          }),
        ),
        ChoiceRow(
          label: 'Color',
          options: kMarkColors,
          value: _color,
          onChanged: (v) => setState(() => _color = v),
        ),
        LabeledSlider(
          label: 'Thickness',
          value: _width,
          min: .004,
          max: .04,
          format: (v) => '${(v * 1000).round() / 10}%',
          onChanged: (v) => setState(() => _width = v),
        ),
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
          MarkMotionControls(mark: mark, onChanged: _set),
          MarkTimes(
            mark: mark,
            totalUs: _doc.durationUs,
            now: () => _editor.preview.value.positionUs,
            onChanged: _set,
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
                child: ValueListenableBuilder(
                  valueListenable: editor.preview,
                  builder: (context, p, _) => CustomPaint(
                    size: Size.infinite,
                    painter: _StrokesPainter(
                      p.positionUs >= mark.startUs && p.positionUs < mark.endUs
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
    for (final s in m.strokes) {
      final p = s.points;
      Offset at(int i) =>
          Offset(box.left + p[i] * box.width, box.top + p[i + 1] * box.height);
      final path = Path()..moveTo(at(0).dx, at(0).dy);
      if (p.length == 2) path.lineTo(at(0).dx + .01, at(0).dy);
      for (var i = 2; i < p.length; i += 2) {
        path.lineTo(at(i).dx, at(i).dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = s.width * box.width
          ..color = Color(s.color),
      );
    }
  }

  @override
  bool shouldRepaint(_StrokesPainter old) => old.mark != mark;
}
