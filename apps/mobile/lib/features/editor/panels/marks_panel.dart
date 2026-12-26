import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/icons.dart';
import '../../../domain/project.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
import 'panel.dart';
import 'text_panels.dart';

/// Links the open tool with the outline on the preview.
class MarkEdit {
  /// The mark being edited, or null when no tool for marks is open.
  final active = ValueNotifier<Mark?>(null);
  bool _disposed = false;

  void show(Mark? mark) {
    if (!_disposed) active.value = mark;
  }

  void dispose() {
    _disposed = true;
    active.dispose();
    drawing.dispose();
  }

  /// Set by the open tool. Sizes are fractions of the canvas.
  void Function(double dx, double dy, {required bool resize})? onDrag;

  /// The drawing being edited, which the preview shows instead of the engine.
  final drawing = ValueNotifier<Mark?>(null);

  /// Set by the drawing tool. Places are fractions of the canvas.
  void Function(Offset at, {required bool start})? onDraw;

  void showDrawing(Mark? mark) {
    if (!_disposed) drawing.value = mark;
  }
}

final markEditProvider = Provider.autoDispose.family<MarkEdit, String>((
  ref,
  projectId,
) {
  final edit = MarkEdit();
  ref.onDispose(edit.dispose);
  return edit;
});

/// Hides areas or draws shapes. All changes are applied together.
class MarksPanel extends ConsumerStatefulWidget {
  const MarksPanel(
    this.projectId, {
    super.key,
    required this.hides,
    required this.item,
    this.opened = 0,
    required this.onClose,
  });
  final String projectId;

  /// Whether this is the tool for hiding areas or the one for shapes.
  final bool hides;

  /// The mark that was tapped, if any.
  final Mark? item;

  /// Changes with every tap, also when it is on the same mark.
  final int opened;
  final VoidCallback onClose;

  @override
  ConsumerState<MarksPanel> createState() => _MarksPanelState();
}

class _MarksPanelState extends ConsumerState<MarksPanel> {
  late final MarkEdit _edit = ref.read(markEditProvider(widget.projectId));
  late final EditorController _editor = ref.read(
    editorProvider(widget.projectId).notifier,
  );
  late final EditDoc _doc = ref.read(editorProvider(widget.projectId)).doc;
  late List<Mark> _marks = [
    for (final m in _doc.marks)
      if (_mine(m)) m,
  ];
  String? _id;
  bool _changed = false;

  /// Unlike [_changed], false for the mark that a new tool starts with.
  bool _touched = false;

  bool _mine(Mark m) =>
      m.kind.hides == widget.hides && m.kind != MarkKind.drawing;

  Mark? get _mark => _marks.where((m) => m.id == _id).firstOrNull;

  @override
  void initState() {
    super.initState();
    final at = _editor.preview.value.positionUs;
    _id =
        (widget.item ??
                _marks
                    .where((m) => at >= m.startUs && at < m.endUs)
                    .firstOrNull ??
                _marks.firstOrNull)
            ?.id;
    _edit.onDrag = _drag;
    final zoomed = _doc.zooms.isNotEmpty;
    // The preview can't be told while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (zoomed) _editor.lookAt(_flat(_doc));
      if (_marks.isEmpty) {
        _add();
      } else {
        _edit.show(_mark);
      }
    });
  }

  @override
  void didUpdateWidget(MarksPanel old) {
    super.didUpdateWidget(old);
    final id = widget.item?.id;
    if (old.opened == widget.opened || !_marks.any((m) => m.id == id)) return;
    _id = id;
    // The preview can't be told while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _mark != null) _select(_id!);
    });
  }

  @override
  void dispose() {
    _edit.onDrag = null;
    final edit = _edit;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (edit.onDrag == null) edit.show(null);
    });
    super.dispose();
  }

  EditDoc get _result => _doc.copyWith(
    marks: [
      for (final m in _doc.marks)
        if (!_mine(m)) m,
      ..._marks,
    ],
  );

  /// Zooming moves marks together with the picture, so they are placed without.
  static EditDoc? _flat(EditDoc doc) =>
      doc.zooms.isEmpty ? null : doc.copyWith(zooms: const []);

  void _show() {
    _edit.show(_mark);
    final result = _result;
    _editor.tryOut(result, view: _flat(result));
  }

  void _set(Mark mark) {
    setState(() {
      _marks = [for (final m in _marks) m.id == mark.id ? mark : m];
      _changed = _touched = true;
    });
    _show();
  }

  void _select(String id) {
    setState(() => _id = id);
    final mark = _mark!;
    _edit.show(mark);
    final at = _editor.preview.value.positionUs;
    if (at < mark.startUs || at >= mark.endUs) _editor.seek(mark.startUs);
  }

  void _add() {
    final total = _doc.durationUs;
    final at = _editor.preview.value.positionUs.clamp(
      0,
      total > 1000000 ? total - 1000000 : 0,
    );
    // Hiding too much is safer than hiding too little.
    final mark = widget.hides
        ? Mark(
            id: ProjectId.next(),
            kind: MarkKind.blur,
            startUs: 0,
            endUs: total,
          )
        : Mark(
            id: ProjectId.next(),
            kind: MarkKind.arrow,
            startUs: at,
            endUs: (at + 3000000).clamp(1, total),
            w: .3,
          );
    setState(() {
      _marks = [..._marks, mark];
      _id = mark.id;
      _changed = true;
    });
    _show();
  }

  Future<void> _setKind(MarkKind kind) async {
    final m = _mark!;
    final canvas = _doc.canvas;
    final short = math.min(canvas.width, canvas.height);
    // Round things start round.
    Mark sized(double w, double h) =>
        m.kind == kind ? m : m.copyWith(kind: kind, w: w, h: h);
    if (kind == MarkKind.image) return _pickImage();
    _set(
      switch (kind) {
        MarkKind.icon || MarkKind.click => sized(
          .2 * short / canvas.width,
          .2 * short / canvas.height,
        ),
        MarkKind.callout => sized(
          math.min(.9, .6 * short / canvas.width),
          .2 * short / canvas.height,
        ).copyWith(text: m.text.isEmpty ? 'Tap here' : null),
        MarkKind.highlight => m.copyWith(
          kind: kind,
          color: m.kind == kind ? null : 0xFFFACC15,
        ),
        _ => m.copyWith(kind: kind),
      }.copyWith(
        motion: kind == MarkKind.spotlight && m.motion != MarkMotion.none
            ? MarkMotion.fade
            : null,
      ),
    );
  }

  Future<void> _pickImage() async {
    final host = ref.read(mediaProvider).host;
    final m = _mark!;
    try {
      final file = (await host.pick(PickKind.image, false)).firstOrNull;
      if (file == null || !mounted || _mark?.id != m.id) return;
      final canvas = _doc.canvas;
      final w = (file.width ?? 1) / canvas.width;
      final h = (file.height ?? 1) / canvas.height;
      final k = .35 / math.max(w, h);
      _set(m.copyWith(kind: MarkKind.image, uri: file.uri, w: w * k, h: h * k));
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }

  void _delete() {
    setState(() {
      _marks = [
        for (final m in _marks)
          if (m.id != _id) m,
      ];
      _id = _marks.firstOrNull?.id;
      _changed = _touched = true;
    });
    _show();
  }

  void _drag(double dx, double dy, {required bool resize}) {
    final m = _mark;
    if (m == null) return;
    if (!resize) {
      _set(m.copyWith(x: (m.x + dx).clamp(0, 1), y: (m.y + dy).clamp(0, 1)));
      return;
    }
    // The opposite corner stays where it is.
    final w = (m.w + dx).clamp(.02, 1.5), h = (m.h + dy).clamp(.02, 1.5);
    _set(
      m.copyWith(x: m.x + (w - m.w) / 2, y: m.y + (h - m.h) / 2, w: w, h: h),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mark = _mark;
    final total = _doc.durationUs;
    final noun = widget.hides ? 'Area' : 'Shape';
    return ToolPanel(
      title: widget.hides ? 'Hide an area' : 'Annotate',
      hint: mark == null
          ? null
          : 'On the preview, drag to move and drag the corner to resize.',
      onClose: widget.onClose,
      unsaved: _touched,
      onApply: _changed ? () => _editor.apply(_result) : null,
      children: [
        if (_marks.length > 1)
          ChoiceRow(
            label: noun,
            options: {
              for (final (i, m) in _marks.indexed)
                m.id: widget.hides
                    ? '$noun ${i + 1}'
                    : '${i + 1}. ${m.kind.label}',
            },
            value: _id,
            onChanged: (id) => _select(id!),
          ),
        if (mark != null) ...[
          ChoiceRow(
            label: widget.hides ? 'Cover with' : 'Type',
            options: {
              for (final k in MarkKind.values)
                if (k.hides == widget.hides && k != MarkKind.drawing)
                  k: k.label,
            },
            value: mark.kind,
            onChanged: _setKind,
          ),
          if (widget.hides)
            Text(
              mark.kind == MarkKind.black
                  ? 'Nothing can be recovered from a black area.'
                  : 'For passwords or names, use Black. Blurred or pixelated '
                        'text can sometimes be worked out.',
              style: context.text.bodySmall,
            ),
          if (mark.kind == MarkKind.arrow)
            ChoiceRow(
              label: 'Points to',
              options: const {
                (false, false): '↗',
                (false, true): '↘',
                (true, true): '↙',
                (true, false): '↖',
              },
              value: (mark.left, mark.down),
              onChanged: (v) => _set(mark.copyWith(left: v.$1, down: v.$2)),
            ),
          if (mark.kind == MarkKind.icon)
            ChoiceRow(
              label: 'Icon',
              options: kIcons,
              value: mark.icon,
              onChanged: (v) => _set(mark.copyWith(icon: v)),
            ),
          if (mark.kind == MarkKind.callout)
            TextFormField(
              key: ValueKey('text ${mark.id}'),
              initialValue: mark.text,
              maxLength: 120,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Text'),
              onChanged: (v) => _set(_mark!.copyWith(text: v)),
            ),
          if (mark.kind == MarkKind.image)
            OutlinedButton.icon(
              onPressed: _pickImage,
              icon: const Icon(Icons.image_outlined),
              label: const Text('Choose another picture'),
            ),
          if (!widget.hides &&
              mark.kind != MarkKind.spotlight &&
              mark.kind != MarkKind.image)
            ChoiceRow(
              label: 'Color',
              options: kMarkColors,
              value: mark.color,
              onChanged: (v) => _set(mark.copyWith(color: v)),
            ),
          LabeledSlider(
            label: 'Width',
            value: mark.w,
            min: .02,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _set(mark.copyWith(w: v)),
          ),
          LabeledSlider(
            label: 'Height',
            value: mark.h,
            min: .02,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _set(mark.copyWith(h: v)),
          ),
          if (!widget.hides) MarkMotionControls(mark: mark, onChanged: _set),
          MarkTimes(
            mark: mark,
            totalUs: total,
            now: () => _editor.preview.value.positionUs,
            onChanged: _set,
          ),
        ],
        if (widget.hides && _marks.length >= kMaxHidden)
          Text(
            'You can hide up to $kMaxHidden areas in one project.',
            style: context.text.bodySmall,
          )
        else
          OutlinedButton.icon(
            onPressed: () {
              _touched = true;
              _add();
            },
            icon: const Icon(Icons.add),
            label: Text(
              _marks.isEmpty
                  ? 'Add ${noun.toLowerCase()}'
                  : 'Add another ${noun.toLowerCase()}',
            ),
          ),
        if (mark != null)
          OutlinedButton.icon(
            onPressed: _delete,
            icon: const Icon(Icons.delete_outline),
            label: Text('Delete ${noun.toLowerCase()}'),
          ),
      ],
    );
  }
}

/// When a mark is shown.
class MarkTimes extends StatelessWidget {
  const MarkTimes({
    super.key,
    required this.mark,
    required this.totalUs,
    required this.now,
    required this.onChanged,
  });
  final Mark mark;
  final int totalUs;
  final int Function() now;
  final ValueChanged<Mark> onChanged;

  @override
  Widget build(BuildContext context) {
    final total = totalUs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Show for the whole video'),
          value: mark.startUs == 0 && mark.endUs >= total,
          onChanged: (v) {
            final at = now().clamp(0, total > 1000000 ? total - 1000000 : 0);
            onChanged(
              v
                  ? mark.copyWith(startUs: 0, endUs: total)
                  : mark.copyWith(
                      startUs: at,
                      endUs: (at + 3000000).clamp(1, total),
                    ),
            );
          },
        ),
        if (mark.startUs != 0 || mark.endUs < total) ...[
          TimeField(
            key: ValueKey('from ${mark.id}'),
            label: 'Appears',
            valueUs: mark.startUs,
            onChanged: (v) => onChanged(
              mark.copyWith(startUs: v.clamp(0, mark.endUs - 100000)),
            ),
          ),
          TimeField(
            key: ValueKey('to ${mark.id}'),
            label: 'Disappears',
            valueUs: mark.endUs,
            onChanged: (v) => onChanged(
              mark.copyWith(endUs: v.clamp(mark.startUs + 100000, total)),
            ),
          ),
        ],
      ],
    );
  }
}

/// How a mark appears and moves.
class MarkMotionControls extends StatelessWidget {
  const MarkMotionControls({
    super.key,
    required this.mark,
    required this.onChanged,
  });
  final Mark mark;
  final ValueChanged<Mark> onChanged;

  @override
  Widget build(BuildContext context) {
    String share(double v) => '${(v * 100).round()}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ChoiceRow(
          label: 'Animation',
          options: {
            for (final m in MarkMotion.values)
              // The dark part around a spotlight can't move.
              if (mark.kind != MarkKind.spotlight ||
                  m == MarkMotion.none ||
                  m == MarkMotion.fade)
                m: m.label,
          },
          value: mark.motion,
          onChanged: (m) => onChanged(
            mark.copyWith(
              motion: m,
              moveX: m == MarkMotion.move && mark.moveX == 0 && mark.moveY == 0
                  ? .2
                  : null,
            ),
          ),
        ),
        if (mark.motion == MarkMotion.move) ...[
          LabeledSlider(
            label: 'Move right (left if negative)',
            value: mark.moveX.clamp(-1, 1),
            min: -1,
            max: 1,
            format: share,
            onChanged: (v) => onChanged(mark.copyWith(moveX: v)),
          ),
          LabeledSlider(
            label: 'Move down (up if negative)',
            value: mark.moveY.clamp(-1, 1),
            min: -1,
            max: 1,
            format: share,
            onChanged: (v) => onChanged(mark.copyWith(moveY: v)),
          ),
        ],
      ],
    );
  }
}

/// Outline of the mark being edited, with a corner to resize it.
class MarkOutline extends StatefulWidget {
  const MarkOutline({super.key, required this.edit});
  final MarkEdit edit;

  @override
  State<MarkOutline> createState() => _MarkOutlineState();
}

class _MarkOutlineState extends State<MarkOutline> {
  bool _resize = false;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.edit.active,
    builder: (context, mark, _) => mark == null
        ? const SizedBox.shrink()
        : LayoutBuilder(
            builder: (context, box) {
              final rect = Rect.fromCenter(
                center: Offset(mark.x * box.maxWidth, mark.y * box.maxHeight),
                width: mark.w * box.maxWidth,
                height: mark.h * box.maxHeight,
              );
              // Kept on the picture so it can always be reached.
              final corner = Offset(
                rect.right.clamp(0, box.maxWidth),
                rect.bottom.clamp(0, box.maxHeight),
              );
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanDown: (d) {
                  // Inside a small outline, the corner leaves room to move it.
                  final reach = rect.contains(d.localPosition)
                      ? (rect.shortestSide / 3).clamp(10, 28)
                      : 28;
                  _resize = (d.localPosition - corner).distance < reach;
                },
                onPanUpdate: (d) => widget.edit.onDrag?.call(
                  d.delta.dx / box.maxWidth,
                  d.delta.dy / box.maxHeight,
                  resize: _resize,
                ),
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _OutlinePainter(rect, corner, context.fe.selected),
                ),
              );
            },
          ),
  );
}

class _OutlinePainter extends CustomPainter {
  const _OutlinePainter(this.rect, this.corner, this.color);
  final Rect rect;
  final Offset corner;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..clipRect(Offset.zero & size)
      ..drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = Colors.black54,
      )
      ..drawRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color,
      )
      ..drawCircle(corner, 9, Paint()..color = Colors.black54)
      ..drawCircle(corner, 7, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_OutlinePainter old) =>
      old.rect != rect || old.corner != corner || old.color != color;
}
