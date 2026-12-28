import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/drawing.dart';
import '../../../domain/icons.dart';
import '../../../domain/project.dart';
import '../../../domain/timeline.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
import 'controls.dart';
import 'panel.dart';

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
    range.dispose();
  }

  /// The part of the timeline that the open tool changes.
  final range = ValueNotifier<Range?>(null);

  void showRange(Range? value) {
    if (!_disposed) range.value = value;
  }

  /// Set by the open tool. Sizes are fractions of the canvas.
  void Function(double dx, double dy, {required bool resize})? onDrag;

  /// The drawing being edited, which the preview shows instead of the engine.
  final drawing = ValueNotifier<Mark?>(null);

  /// Whether the app draws [drawing] itself, so that it follows the finger.
  bool paints = true;

  /// Set by the drawing tool. Places are fractions of the canvas.
  void Function(Offset at, {required bool start})? onDraw;
  VoidCallback? onDrawn;

  void showDrawing(Mark? mark, {bool paint = true}) {
    if (_disposed) return;
    paints = paint;
    drawing.value = mark;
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

  /// What was typed last, which the text field shows already.
  String? _typed;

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
    // The preview can't be told while this is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _editor.lookAt(_flat(_doc));
      if (_marks.isEmpty) {
        _add();
      } else if (widget.item != null) {
        // Shows what was tapped, also when the playhead is somewhere else.
        _select(_id!);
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

  /// Zooms and backdrops move marks together with the picture, so they are
  /// placed without.
  static EditDoc? _flat(EditDoc doc) =>
      doc.zooms.isEmpty && doc.backdrop == null ? null : doc.flat;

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

  void _duplicate() {
    final m = _mark!;
    double beside(double v) => v > .9 ? v - .06 : v + .06;
    final copy = m.copyWith(
      id: ProjectId.next(),
      x: beside(m.x),
      y: beside(m.y),
    );
    setState(() {
      _marks = [..._marks, copy];
      _id = copy.id;
      _changed = _touched = true;
    });
    _show();
  }

  /// Turns the shape into one of the ready-made ones, where it is.
  void _ready(_Ready ready) {
    final m = _mark!;
    final steps = _marks
        .where((o) => o.id != m.id && o.text.startsWith('Step '))
        .length;
    _set(
      _as(m, ready.kind).copyWith(
        color: ready.color,
        icon: ready.icon,
        text: ready == _Ready.step ? 'Step ${steps + 1}' : ready.text,
      ),
    );
  }

  Future<void> _setKind(MarkKind kind) async {
    if (kind == MarkKind.image) return _pickImage();
    _set(_as(_mark!, kind));
  }

  Mark _as(Mark m, MarkKind kind) {
    final canvas = _doc.canvas;
    final short = math.min(canvas.width, canvas.height);
    // Round things start round.
    Mark sized(double w, double h) =>
        m.kind == kind ? m : m.copyWith(kind: kind, w: w, h: h);
    return switch (kind) {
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
      rotation: kind == MarkKind.spotlight ? 0 : null,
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
    final canvas = _doc.canvas;
    final aspect = canvas.width / canvas.height;
    final (across, along) = turn(dx, dy, -m.rotation, aspect);
    final w = (m.w + across).clamp(.02, 1.5);
    final h = (m.h + along).clamp(.02, 1.5);
    // The opposite corner stays where it is.
    final (x, y) = turn((w - m.w) / 2, (h - m.h) / 2, m.rotation, aspect);
    _set(m.copyWith(x: m.x + x, y: m.y + y, w: w, h: h));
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
          if (!widget.hides)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ready-made', style: context.text.bodySmall),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final r in _Ready.values)
                      ActionChip(
                        label: Text(r.label),
                        onPressed: () => _ready(r),
                      ),
                  ],
                ),
              ],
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
              // Also new when a ready-made text replaces what was typed.
              key: ValueKey('text ${mark.id} ${_typed == mark.text}'),
              initialValue: mark.text,
              maxLength: 120,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Text'),
              onChanged: (v) {
                _typed = v;
                _set(_mark!.copyWith(text: v));
              },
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
            ColorRow(
              value: mark.color,
              onChanged: (v) => _set(mark.copyWith(color: v)),
            ),
          if (mark.canFill) FillControls(mark: mark, onChanged: _set),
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
          if (!widget.hides) ...[
            MarkLookControls(mark: mark, onChanged: _set),
            MarkMotionControls(mark: mark, onChanged: _set),
          ],
          MarkTimes(
            mark: mark,
            totalUs: total,
            now: () => _editor.preview.value.positionUs,
            onChanged: _set,
          ),
          CopyButtons(
            onDuplicate: widget.hides && _marks.length >= kMaxHidden
                ? null
                : _duplicate,
            onCopy: () {
              ref.read(copiedStyleProvider.notifier).mark(mark);
              showMessage(
                context,
                'Style copied. Paste it on another ${noun.toLowerCase()}.',
              );
            },
            onPaste: switch (ref.watch(copiedStyleProvider).mark) {
              final style? when style.kind.hides == widget.hides => () => _set(
                mark.styled(style),
              ),
              _ => null,
            },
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

enum _Ready {
  success('Success', MarkKind.icon, 0xFF22C55E, icon: 'check'),
  warning('Warning', MarkKind.icon, 0xFFF59E0B, icon: 'warning'),
  tip('Tip', MarkKind.callout, 0xFF2563EB, text: 'Tip: click here'),
  step('Step', MarkKind.callout, 0xFF7C3AED),
  highlight('Yellow box', MarkKind.box, 0xFFFACC15);

  const _Ready(this.label, this.kind, this.color, {this.icon, this.text});
  final String label;
  final MarkKind kind;
  final int color;
  final String? icon, text;
}

/// How see-through a shape is and how it is turned.
class MarkLookControls extends StatelessWidget {
  const MarkLookControls({
    super.key,
    required this.mark,
    required this.onChanged,
  });
  final Mark mark;
  final ValueChanged<Mark> onChanged;

  @override
  Widget build(BuildContext context) {
    final spotlight = mark.kind == MarkKind.spotlight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        LabeledSlider(
          label: spotlight ? 'Darkness around it' : 'Opacity',
          value: mark.opacity,
          min: .1,
          max: 1,
          divisions: 18,
          format: (v) => '${(v * 100).round()}%',
          onChanged: (v) => onChanged(mark.copyWith(opacity: v)),
        ),
        if (!spotlight)
          LabeledSlider(
            label: 'Rotation',
            value: mark.rotation,
            min: -180,
            max: 180,
            divisions: 72,
            format: (v) => '${v.round()}°',
            onChanged: (v) => onChanged(mark.copyWith(rotation: v)),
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
        if (mark.motion == MarkMotion.fade || mark.motion == MarkMotion.slide)
          LabeledSlider(
            label: 'How long it takes',
            value: mark.easeUs.toDouble(),
            min: 0,
            max: kMaxEaseUs.toDouble(),
            divisions: 30,
            format: easeText,
            onChanged: (v) => onChanged(mark.copyWith(easeUs: v.round())),
          ),
        if (mark.motion == MarkMotion.move)
          MotionControls(
            motion: Motion(
              dx: mark.moveX,
              dy: mark.moveY,
              from: mark.zoomFrom,
              to: mark.zoomTo,
            ),
            onChanged: (m) => onChanged(
              mark.copyWith(
                moveX: m.dx,
                moveY: m.dy,
                zoomFrom: m.from,
                zoomTo: m.to,
              ),
            ),
          ),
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
              final angle = mark.rotation * math.pi / 180;
              Offset turned(Offset p, double angle) =>
                  rect.center +
                  Offset.fromDirection(
                    (p - rect.center).direction + angle,
                    (p - rect.center).distance,
                  );
              // Kept on the picture so it can always be reached.
              final far = turned(rect.bottomRight, angle);
              final corner = Offset(
                far.dx.clamp(0, box.maxWidth),
                far.dy.clamp(0, box.maxHeight),
              );
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanDown: (d) {
                  // Inside a small outline, the corner leaves room to move it.
                  final reach = rect.contains(turned(d.localPosition, -angle))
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
                  painter: _OutlinePainter(
                    rect,
                    angle,
                    corner,
                    context.fe.selected,
                  ),
                ),
              );
            },
          ),
  );
}

class _OutlinePainter extends CustomPainter {
  const _OutlinePainter(this.rect, this.angle, this.corner, this.color);
  final Rect rect;
  final double angle;
  final Offset corner;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..clipRect(Offset.zero & size)
      ..save()
      ..translate(rect.center.dx, rect.center.dy)
      ..rotate(angle)
      ..translate(-rect.center.dx, -rect.center.dy)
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
      ..restore()
      ..drawCircle(corner, 9, Paint()..color = Colors.black54)
      ..drawCircle(corner, 7, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_OutlinePainter old) =>
      old.rect != rect ||
      old.angle != angle ||
      old.corner != corner ||
      old.color != color;
}
