import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/widgets.dart';
import '../../../domain/project.dart';
import '../../../domain/timeline.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
import 'controls.dart';
import 'marks_panel.dart';
import 'panel.dart';

/// Shares the outline on the preview, which panels move and resize.
mixin Outlined<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  String get projectId;
  late final MarkEdit _edit = ref.read(markEditProvider(projectId));
  late final EditorController editor = ref.read(
    editorProvider(projectId).notifier,
  );

  void onDrag(double dx, double dy, {required bool resize});

  /// The preview can't be told while a panel is being built.
  void later(VoidCallback action) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) action();
      });

  @override
  void initState() {
    super.initState();
    _edit.onDrag = onDrag;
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

  void outline(({double x, double y, double w, double h})? area) => _edit.show(
    area == null
        ? null
        : Mark(
            id: 'area',
            kind: MarkKind.box,
            startUs: 0,
            endUs: 1,
            x: area.x,
            y: area.y,
            w: area.w,
            h: area.h,
          ),
  );
}

class CropPanel extends ConsumerStatefulWidget {
  const CropPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  ConsumerState<CropPanel> createState() => _CropPanelState();
}

class _CropPanelState extends ConsumerState<CropPanel> with Outlined {
  @override
  String get projectId => widget.projectId;

  late final EditDoc _doc = ref.read(editorProvider(projectId)).doc;
  late final List<Crop> _crops = [for (final c in _doc.clips) c.crop];
  late CanvasRatio _ratio = _doc.ratio;
  late FitMode _fit = _doc.fit;
  bool _choosing = false;
  bool _all = false;
  bool _changed = false;

  int get _selected => ref.read(editorProvider(projectId)).selected;

  EditDoc get _result => _doc
      .withClips([
        for (final (i, c) in _doc.clips.indexed) c.copyWith(crop: _crops[i]),
      ])
      .withCanvas(ratio: _ratio, fit: _fit);

  /// The clip's whole picture, to choose a part of.
  EditDoc get _whole => _doc.flat.copyWith(
    clips: [for (final c in _doc.clips) c.copyWith(crop: Crop.none)],
    ratio: CanvasRatio.original,
    fit: FitMode.fit,
    texts: const [],
    marks: const [],
    presenter: () => null,
    background: () => null,
  );

  void _show() {
    final whole = _choosing ? _whole : null;
    if (_changed) {
      editor.tryOut(_result, view: whole);
    } else {
      editor.lookAt(whole);
    }
    final p = whole?.picture(whole.clips[_selected]);
    final crop = _crops[_selected];
    outline(
      p == null
          ? null
          : (
              x: p.x + (crop.x + crop.w / 2) * p.w,
              y: p.y + (crop.y + crop.h / 2) * p.h,
              w: crop.w * p.w,
              h: crop.h * p.h,
            ),
    );
  }

  void _setCrop({double? x, double? y, double? w, double? h}) {
    final old = _crops[_selected];
    final nw = (w ?? old.w).clamp(Crop.min, 1.0).toDouble();
    final nh = (h ?? old.h).clamp(Crop.min, 1.0).toDouble();
    final crop = Crop(
      (x ?? old.x).clamp(0.0, 1 - nw).toDouble(),
      (y ?? old.y).clamp(0.0, 1 - nh).toDouble(),
      nw,
      nh,
    );
    setState(() {
      for (var i = 0; i < _crops.length; i++) {
        if (_all || i == _selected) _crops[i] = crop;
      }
      _changed = true;
    });
    _show();
  }

  @override
  void onDrag(double dx, double dy, {required bool resize}) {
    final whole = _whole;
    final p = whole.picture(whole.clips[_selected]);
    if (!_choosing || p == null) return;
    final crop = _crops[_selected];
    final x = dx / p.w, y = dy / p.h;
    if (resize) {
      // The opposite corner stays where it is.
      _setCrop(
        w: (crop.w + x).clamp(Crop.min, 1 - crop.x),
        h: (crop.h + y).clamp(Crop.min, 1 - crop.y),
      );
    } else {
      _setCrop(x: crop.x + x, y: crop.y + y);
    }
  }

  void _choose(bool value) {
    setState(() => _choosing = value);
    if (value) {
      // The outline belongs to the selected clip, so show that one.
      final at = editor.preview.value.positionUs;
      if (_doc.clipIndexAt(at) != _selected) {
        editor.seek(_doc.clipStartUs(_selected) + _doc.clips[_selected].fadeUs);
      }
    }
    _show();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      editorProvider(projectId).select((s) => s.selected),
      (_, _) => later(() => _choosing ? _choose(true) : setState(() {})),
    );
    final crop =
        _crops[ref.watch(editorProvider(projectId).select((s) => s.selected))];
    return ToolPanel(
      title: 'Crop',
      hint: _choosing
          ? 'On the preview, drag to move and drag the corner to resize.'
          : 'Choose a shape for the whole project, or a part of each clip.',
      onClose: widget.onClose,
      onApply: _changed ? () => editor.apply(_result) : null,
      children: [
        if (_choosing) ...[
          LabeledSlider(
            label: 'Width',
            value: crop.w,
            min: Crop.min,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _setCrop(w: v),
          ),
          LabeledSlider(
            label: 'Height',
            value: crop.h,
            min: Crop.min,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _setCrop(h: v),
          ),
          if (_doc.clips.length > 1)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Apply to all ${_doc.clips.length} clips'),
              value: _all,
              onChanged: (v) {
                _all = v;
                if (v) {
                  _setCrop();
                } else {
                  setState(() {});
                }
              },
            ),
          OutlinedButton.icon(
            onPressed: () => _choose(false),
            icon: const Icon(Icons.check),
            label: const Text('See the result'),
          ),
        ] else ...[
          ChoiceRow(
            label: 'Ratio',
            options: {for (final r in CanvasRatio.values) r: r.label},
            value: _ratio,
            onChanged: (v) {
              setState(() {
                _ratio = v;
                _changed = true;
              });
              _show();
            },
          ),
          ChoiceRow(
            label: 'When the shape is different',
            options: const {
              FitMode.fit: 'Fit, with bars',
              FitMode.fill: 'Fill, cut edges',
            },
            value: _fit,
            onChanged: (v) {
              setState(() {
                _fit = v;
                _changed = true;
              });
              _show();
            },
          ),
          OutlinedButton.icon(
            onPressed: () => _choose(true),
            icon: const Icon(Icons.crop_free),
            label: Text(
              crop == Crop.none ? 'Choose a part to keep' : 'Change the part',
            ),
          ),
        ],
        if (crop != Crop.none)
          OutlinedButton.icon(
            onPressed: () => _setCrop(x: 0, y: 0, w: 1, h: 1),
            icon: const Icon(Icons.crop_original),
            label: const Text('Keep the whole picture'),
          ),
      ],
    );
  }
}

/// Moves closer to parts of the picture. All changes are applied together.
class ZoomPanel extends ConsumerStatefulWidget {
  const ZoomPanel(
    this.projectId, {
    super.key,
    this.item,
    required this.onClose,
  });
  final String projectId;

  /// The zoom that was tapped, if any.
  final Zoom? item;
  final VoidCallback onClose;

  @override
  ConsumerState<ZoomPanel> createState() => _ZoomPanelState();
}

class _ZoomPanelState extends ConsumerState<ZoomPanel> with Outlined {
  @override
  String get projectId => widget.projectId;

  late final EditDoc _doc = ref.read(editorProvider(projectId)).doc;
  late final int _total = _doc.durationUs;
  late List<Zoom> _zooms = [..._doc.zooms]
    ..sort((a, b) => a.startUs.compareTo(b.startUs));
  String? _id;
  bool _choosing = true;
  bool _changed = false;
  bool _touched = false;

  Zoom? get _zoom => _zooms.where((z) => z.id == _id).firstOrNull;
  EditDoc get _result => _doc.copyWith(zooms: _zooms);

  @override
  void initState() {
    super.initState();
    final at = editor.preview.value.positionUs;
    _id =
        (widget.item ??
                _zooms
                    .where((z) => at >= z.startUs && at < z.endUs)
                    .firstOrNull)
            ?.id;
    later(() {
      if (_id != null) return _select(_id!);
      if (_free(at) != null) return _add();
      if (_zooms.isNotEmpty) _select(_zooms.first.id);
    });
  }

  /// The time without a zoom around [us], or null when there is too little.
  ({int start, int end})? _free(int us) {
    var start = 0, end = _total;
    for (final z in _zooms) {
      if (z.endUs <= us) start = z.endUs;
      if (z.startUs > us && z.startUs < end) end = z.startUs;
      if (us >= z.startUs && us < z.endUs) return null;
    }
    return end - start < 500000 ? null : (start: start, end: end);
  }

  void _show() {
    final result = _result;
    final view = _choosing ? result.flat : null;
    if (_changed) {
      editor.tryOut(result, view: view);
    } else {
      editor.lookAt(view);
    }
    final z = _choosing ? _zoom : null;
    outline(
      z == null ? null : (x: z.x, y: z.y, w: 1 / z.scale, h: 1 / z.scale),
    );
  }

  void _set(Zoom zoom) {
    setState(() {
      _zooms = [for (final z in _zooms) z.id == zoom.id ? zoom : z];
      _changed = _touched = true;
    });
    _show();
  }

  void _select(String id) {
    setState(() => _id = id);
    final z = _zoom!;
    final at = editor.preview.value.positionUs;
    if (at < z.startUs || at >= z.endUs) editor.seek(z.startUs);
    _show();
  }

  void _add() {
    final at = editor.preview.value.positionUs;
    final free = _free(at);
    if (free == null) {
      return showMessage(
        context,
        'Move the playhead to a moment without a zoom to add one.',
      );
    }
    final start = at.clamp(free.start, free.end - 500000);
    final zoom = Zoom(
      id: ProjectId.next(),
      startUs: start,
      endUs: (start + 3000000).clamp(start + 500000, free.end),
    );
    setState(() {
      _zooms = [..._zooms, zoom]
        ..sort((a, b) => a.startUs.compareTo(b.startUs));
      _id = zoom.id;
      _changed = true;
    });
    _show();
  }

  /// The time for a copy right after the open zoom, or null without room.
  ({int start, int end})? get _after {
    final z = _zoom;
    final free = z == null ? null : _free(z.endUs);
    if (z == null || free == null) return null;
    final end = (z.endUs * 2 - z.startUs).clamp(0, free.end);
    return end - z.endUs < 500000 ? null : (start: z.endUs, end: end);
  }

  void _duplicate() {
    final place = _after!;
    final copy = _zoom!.copyWith(
      id: ProjectId.next(),
      startUs: place.start,
      endUs: place.end,
    );
    setState(() {
      _zooms = [..._zooms, copy]
        ..sort((a, b) => a.startUs.compareTo(b.startUs));
      _changed = _touched = true;
    });
    _select(copy.id);
  }

  void _delete() {
    setState(() {
      _zooms = [
        for (final z in _zooms)
          if (z.id != _id) z,
      ];
      _id = _zooms.firstOrNull?.id;
      _changed = _touched = true;
    });
    _show();
  }

  @override
  void onDrag(double dx, double dy, {required bool resize}) {
    final z = _zoom;
    if (z == null || !_choosing) return;
    if (!resize) return _set(z.copyWith(x: z.x + dx, y: z.y + dy));
    // The opposite corner stays where it is, and the shape stays the same.
    final size = (1 / z.scale + (dx + dy) / 2).clamp(
      1 / kMaxZoom,
      1 / kMinZoom,
    );
    final grown = size - 1 / z.scale;
    _set(z.copyWith(scale: 1 / size, x: z.x + grown / 2, y: z.y + grown / 2));
  }

  @override
  Widget build(BuildContext context) {
    final z = _zoom;
    final index = z == null ? -1 : _zooms.indexWhere((o) => o.id == z.id);
    final before = index > 0 ? _zooms[index - 1].endUs : 0;
    final after = index >= 0 && index + 1 < _zooms.length
        ? _zooms[index + 1].startUs
        : _total;
    return ToolPanel(
      title: 'Zoom',
      hint: z == null
          ? null
          : _choosing
          ? 'On the preview, drag the frame to what should fill the picture.'
          : 'Press Play to see the zoom.',
      onClose: widget.onClose,
      unsaved: _touched,
      onApply: _changed ? () => editor.apply(_result) : null,
      children: [
        if (_zooms.length > 1)
          ChoiceRow(
            label: 'Zoom',
            options: {
              for (final (i, o) in _zooms.indexed) o.id: 'Zoom ${i + 1}',
            },
            value: _id,
            onChanged: (id) => _select(id!),
          ),
        if (z != null) ...[
          ChoiceRow(
            label: 'Preview',
            options: const {true: 'Choose area', false: 'Result'},
            value: _choosing,
            onChanged: (v) {
              setState(() => _choosing = v);
              _show();
            },
          ),
          LabeledSlider(
            label: 'Zoom',
            value: z.scale,
            min: kMinZoom,
            max: kMaxZoom,
            format: (v) => '${v.toStringAsFixed(1)}×',
            onChanged: (v) => _set(z.copyWith(scale: v)),
          ),
          LabeledSlider(
            label: 'Time to move closer and back',
            value: z.easeUs.toDouble(),
            min: 0,
            max: kMaxEaseUs.toDouble(),
            divisions: 30,
            format: easeText,
            onChanged: (v) => _set(z.copyWith(easeUs: v.round())),
          ),
          if (_zooms.length == 1)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Zoom for the whole video'),
              value: z.startUs == 0 && z.endUs >= _total,
              onChanged: (v) {
                if (v) return _set(z.copyWith(startUs: 0, endUs: _total));
                final at = editor.preview.value.positionUs.clamp(
                  0,
                  _total > 1000000 ? _total - 1000000 : 0,
                );
                _set(
                  z.copyWith(
                    startUs: at,
                    endUs: (at + 3000000).clamp(1, _total),
                  ),
                );
              },
            ),
          if (z.startUs != 0 || z.endUs < _total) ...[
            TimeField(
              key: ValueKey('from ${z.id}'),
              label: 'Starts',
              valueUs: z.startUs,
              onChanged: (v) =>
                  _set(z.copyWith(startUs: v.clamp(before, z.endUs - 100000))),
            ),
            TimeField(
              key: ValueKey('to ${z.id}'),
              label: 'Ends',
              valueUs: z.endUs,
              onChanged: (v) =>
                  _set(z.copyWith(endUs: v.clamp(z.startUs + 100000, after))),
            ),
          ],
        ],
        if (z != null)
          CopyButtons(onDuplicate: _after == null ? null : _duplicate),
        OutlinedButton.icon(
          onPressed: _add,
          icon: const Icon(Icons.add),
          label: Text(_zooms.isEmpty ? 'Add zoom' : 'Add another zoom'),
        ),
        if (z != null)
          OutlinedButton.icon(
            onPressed: _delete,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Delete zoom'),
          ),
      ],
    );
  }
}

const backdropColors = {
  0xFF243047: 'Navy',
  0xFFFFFFFF: 'White',
  0xFF171717: 'Black',
  0xFF9CA3AF: 'Gray',
  0xFF2563EB: 'Blue',
  0xFF15803D: 'Green',
  0xFFE7D8C0: 'Sand',
};

/// Puts the finished picture on a color or a picture.
class BackdropPanel extends ConsumerWidget {
  const BackdropPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorProvider(projectId));
    final editor = ref.read(editorProvider(projectId).notifier);
    final backdrop = state.shown.backdrop;
    void set(Backdrop? b) => editor.tryOut(
      ref.read(editorProvider(projectId)).shown.copyWith(backdrop: () => b),
    );
    Widget share(
      String label,
      double value,
      double max,
      Backdrop Function(double) next,
    ) => LabeledSlider(
      label: label,
      value: value,
      min: 0,
      max: max,
      format: (v) => '${(v * 100).round()}%',
      onChanged: (v) => set(next(v)),
    );
    Future<void> pick() async {
      final host = ref.read(mediaProvider).host;
      try {
        final file = (await host.pick(PickKind.image, false)).firstOrNull;
        if (file == null || !context.mounted) return;
        final now = ref.read(editorProvider(projectId)).shown.backdrop;
        set((now ?? const Backdrop()).copyWith(uri: file.uri));
      } on PlatformException catch (e) {
        if (context.mounted) showMessage(context, MediaEngine.errorText(e));
      }
    }

    return ToolPanel(
      title: 'Backdrop',
      onClose: onClose,
      onApply: state.draft == null ? null : editor.applyDraft,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Put the video on a backdrop'),
          subtitle: const Text(
            'Adds space, rounded corners and a shadow around it.',
          ),
          value: backdrop != null,
          onChanged: (v) => set(v ? const Backdrop() : null),
        ),
        if (backdrop != null) ...[
          ChoiceRow(
            label: 'Shape',
            options: {for (final r in CanvasRatio.values) r: r.label},
            value: backdrop.ratio,
            onChanged: (v) => set(backdrop.copyWith(ratio: v)),
          ),
          if (backdrop.uri.isEmpty)
            ColorRow(
              options: backdropColors,
              value: backdrop.color,
              onChanged: (v) => set(backdrop.copyWith(color: v)),
            ),
          OutlinedButton.icon(
            onPressed: pick,
            icon: const Icon(Icons.image_outlined),
            label: Text(
              backdrop.uri.isEmpty ? 'Use a picture' : 'Choose another picture',
            ),
          ),
          if (backdrop.uri.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => set(backdrop.copyWith(uri: '')),
              icon: const Icon(Icons.format_color_fill),
              label: const Text('Use a color instead'),
            ),
          share(
            'Space',
            backdrop.padding,
            Backdrop.maxPadding,
            (v) => backdrop.copyWith(padding: v),
          ),
          share(
            'Rounded corners',
            backdrop.radius,
            Backdrop.maxRadius,
            (v) => backdrop.copyWith(radius: v),
          ),
          share(
            'Shadow',
            backdrop.shadow,
            Backdrop.maxShadow,
            (v) => backdrop.copyWith(shadow: v),
          ),
        ],
      ],
    );
  }
}
