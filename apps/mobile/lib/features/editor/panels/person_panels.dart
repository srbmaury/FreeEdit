import 'package:flutter/material.dart' hide Clip;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/widgets.dart';
import '../../../domain/project.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
import 'controls.dart';
import 'panel.dart';
import 'view_panels.dart';

enum _Sound { main, both, presenter, none }

/// Puts a small second video on top.
class PresenterPanel extends ConsumerStatefulWidget {
  const PresenterPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  ConsumerState<PresenterPanel> createState() => _PresenterPanelState();
}

class _PresenterPanelState extends ConsumerState<PresenterPanel> with Outlined {
  @override
  String get projectId => widget.projectId;

  late EditDoc _doc = ref.read(editorProvider(projectId)).doc;

  /// Picked here, so let go of unless it is applied.
  final Set<String> _picked = {};
  late final MediaEngine _media = ref.read(mediaProvider);
  bool _changed = false;
  bool _busy = false;

  Presenter? get _presenter => _doc.presenter;

  @override
  void initState() {
    super.initState();
    later(_show);
  }

  @override
  void dispose() {
    if (_picked.isNotEmpty) _media.host.releaseUris([..._picked]);
    super.dispose();
  }

  void _show() {
    // Zooms and backdrops would move it, so it is placed without them.
    if (_changed) {
      editor.tryOut(_doc, view: _doc.flat);
    } else if (_presenter != null) {
      editor.lookAt(_doc.flat);
    }
    final p = _presenter;
    outline(p == null ? null : (x: p.x, y: p.y, w: p.w, h: p.h));
  }

  void _set(Presenter? next) {
    setState(() {
      _doc = _doc.copyWith(presenter: () => next);
      _changed = true;
    });
    _show();
  }

  @override
  void onDrag(double dx, double dy, {required bool resize}) {
    final p = _presenter;
    if (p == null) return;
    if (!resize) return _set(p.copyWith(x: p.x + dx, y: p.y + dy));
    // The opposite corner stays where it is.
    final left = p.x - p.w / 2, top = p.y - p.h / 2;
    final canvas = _doc.canvas;
    var w = (p.w + dx).clamp(Presenter.minSize, 1 - left).toDouble();
    var h = (p.h + dy).clamp(Presenter.minSize, 1 - top).toDouble();
    if (p.shape == PresenterShape.circle) {
      (w, h) = _square((w * canvas.width).clamp(0, (1 - top) * canvas.height));
    }
    _set(p.copyWith(x: left + w / 2, y: top + h / 2, w: w, h: h));
  }

  /// A square with sides of this many pixels.
  (double, double) _square(num side) {
    final canvas = _doc.canvas;
    final w = side / canvas.width, h = side / canvas.height;
    final least = Presenter.minSize / (w < h ? w : h);
    return least > 1 ? (w * least, h * least) : (w, h);
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final result = await _media.import(PickKind.video, multiple: false);
      final source = result.sources.firstOrNull;
      if (!mounted) {
        if (source != null) await _media.host.releaseUris([source.uri]);
        return;
      }
      if (result.problems.isNotEmpty) {
        showMessage(context, result.problems.join('\n'));
      }
      if (source == null) return;
      _picked.add(source.uri);
      final canvas = _doc.canvas;
      final old = _presenter;
      // A quarter of the width, with the shape of the recording.
      final aspect = source.height == 0 ? 1.0 : source.width / source.height;
      var w = .28, h = w * canvas.width / aspect / canvas.height;
      if (h > .4) (w, h) = (w * .4 / h, .4);
      final at = editor.preview.value.positionUs;
      final total = _doc.durationUs;
      final next = Presenter(
        sourceId: source.id,
        startUs: old?.startUs ?? (at < total - 500000 ? at : 0),
        inUs: 0,
        outUs: source.durationUs,
        x: 0,
        y: 0,
        w: w,
        h: h,
        shape: old?.shape ?? PresenterShape.rounded,
        outline: old?.outline,
        effect: old?.effect ?? PresenterEffect.original,
        motion: old?.motion ?? Motion.none,
        volume: source.hasAudio ? 1 : 0,
        muteMain: source.hasAudio && (old?.muteMain ?? false),
      );
      _doc = _doc.copyWith(
        sources: [
          for (final s in _doc.sources)
            if (!_picked.contains(s.uri) || s.uri == source.uri) s,
          source,
        ],
      );
      // At the bottom right, where most recordings have room.
      _set(
        next.copyWith(
          x: old?.x ?? 1 - w / 2 - .03,
          y: old?.y ?? 1 - h / 2 - .03 * canvas.width / canvas.height,
        ),
      );
    } catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _apply() {
    _picked.removeAll(_doc.uris);
    editor.apply(_doc);
  }

  @override
  Widget build(BuildContext context) {
    final p = _presenter;
    final source = _doc.presenterSource;
    return ToolPanel(
      title: 'Presenter',
      hint: p == null
          ? 'Shows a second video, such as one of you talking, in a corner. '
                'Cut the main video first: later cuts don’t shorten this one.'
          : 'On the preview, drag to move and drag the corner to resize.',
      onClose: widget.onClose,
      onApply: _changed ? _apply : null,
      children: [
        if (p == null || source == null)
          FilledButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.video_call_outlined),
            label: const Text('Choose a video'),
          )
        else ...[
          ChoiceRow(
            label: 'Shape',
            options: const {
              PresenterShape.box: 'Square corners',
              PresenterShape.rounded: 'Rounded',
              PresenterShape.circle: 'Circle',
            },
            value: p.shape,
            onChanged: (v) {
              var (w, h) = (p.w, p.h);
              if (v == PresenterShape.circle) {
                final canvas = _doc.canvas;
                final across = w * canvas.width, along = h * canvas.height;
                (w, h) = _square(across < along ? across : along);
              }
              _set(p.copyWith(shape: v, w: w, h: h));
            },
          ),
          ChoiceRow(
            label: 'Behind the person',
            options: const {
              PresenterEffect.original: 'Keep',
              PresenterEffect.blur: 'Blur',
              PresenterEffect.remove: 'Remove',
            },
            value: p.effect,
            onChanged: (v) => _set(p.copyWith(effect: v)),
          ),
          ColorRow(
            label: 'Outline',
            options: backdropColors,
            value: p.outline,
            onNone: () => _set(p.copyWith(outline: () => null)),
            onChanged: (v) => _set(p.copyWith(outline: () => v)),
          ),
          MotionSwitch(
            key: ValueKey('motion ${p.sourceId}'),
            motion: p.motion,
            onChanged: (v) => _set(p.copyWith(motion: v)),
          ),
          if (source.hasAudio) ...[
            ChoiceRow(
              label: 'Sound',
              options: const {
                _Sound.both: 'Both videos',
                _Sound.main: 'Main video',
                _Sound.presenter: 'Presenter',
                _Sound.none: 'Neither',
              },
              value: p.muteMain
                  ? (p.volume > 0 ? _Sound.presenter : _Sound.none)
                  : (p.volume > 0 ? _Sound.both : _Sound.main),
              onChanged: (v) {
                final heard = v == _Sound.both || v == _Sound.presenter;
                _set(
                  p.copyWith(
                    muteMain: v == _Sound.presenter || v == _Sound.none,
                    volume: !heard ? 0 : (p.volume > 0 ? p.volume : 1),
                  ),
                );
              },
            ),
            if (p.volume > 0)
              LabeledSlider(
                label: 'Presenter’s volume',
                value: p.volume,
                min: .05,
                max: Presenter.maxVolume,
                format: (v) => '${(v * 100).round()}%',
                onChanged: (v) => _set(p.copyWith(volume: v)),
              ),
          ],
          TimeField(
            key: const ValueKey('presenter from'),
            label: 'Appears',
            valueUs: p.startUs,
            onChanged: (v) =>
                _set(p.copyWith(startUs: v.clamp(0, _doc.durationUs - 100000))),
          ),
          TimeField(
            key: const ValueKey('presenter in'),
            label: 'Start in its recording',
            valueUs: p.inUs,
            onChanged: (v) =>
                _set(p.copyWith(inUs: v.clamp(0, p.outUs - 100000))),
          ),
          TimeField(
            key: const ValueKey('presenter out'),
            label: 'End in its recording',
            valueUs: p.outUs,
            onChanged: (v) => _set(
              p.copyWith(outUs: v.clamp(p.inUs + 100000, source.durationUs)),
            ),
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.swap_horiz),
            label: const Text('Choose another video'),
          ),
          OutlinedButton.icon(
            onPressed: () => _set(null),
            icon: const Icon(Icons.delete_outline),
            label: const Text('Remove the presenter'),
          ),
        ],
      ],
    );
  }
}

/// Blurs or replaces what is behind people.
class BackgroundPanel extends ConsumerStatefulWidget {
  const BackgroundPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  ConsumerState<BackgroundPanel> createState() => _BackgroundPanelState();
}

class _BackgroundPanelState extends ConsumerState<BackgroundPanel>
    with Outlined {
  @override
  String get projectId => widget.projectId;

  /// Where most recordings of a screen show the camera.
  static const _corner = Crop(2 / 3, 2 / 3, 1 / 3, 1 / 3);

  late final EditDoc _doc = ref.read(editorProvider(projectId)).doc;
  late Background? _background = _doc.background;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    later(_show);
  }

  void _show() {
    final result = _doc.copyWith(background: () => _background);
    final area = _background?.area;
    // Zooms and backdrops would move the area, so it is chosen without them.
    final view = area == null ? null : result.flat;
    if (_changed) {
      editor.tryOut(result, view: view);
    } else {
      editor.lookAt(view);
    }
    outline(
      area == null
          ? null
          : (
              x: area.x + area.w / 2,
              y: area.y + area.h / 2,
              w: area.w,
              h: area.h,
            ),
    );
  }

  void _set(Background? next) {
    setState(() {
      _background = next;
      _changed = true;
    });
    _show();
  }

  void _setArea(double x, double y, double w, double h) {
    final width = w.clamp(Crop.min, 1.0).toDouble();
    final height = h.clamp(Crop.min, 1.0).toDouble();
    final area = Crop(
      x.clamp(0.0, 1 - width).toDouble(),
      y.clamp(0.0, 1 - height).toDouble(),
      width,
      height,
    );
    _set(_background!.copyWith(area: () => area));
  }

  @override
  void onDrag(double dx, double dy, {required bool resize}) {
    final a = _background?.area;
    if (a == null) return;
    if (!resize) return _setArea(a.x + dx, a.y + dy, a.w, a.h);
    // The opposite corner stays where it is.
    _setArea(
      a.x,
      a.y,
      (a.w + dx).clamp(Crop.min, 1 - a.x),
      (a.h + dy).clamp(Crop.min, 1 - a.y),
    );
  }

  Future<void> _pick() async {
    final picture = await pickPicture(context, ref);
    if (picture == null || !mounted) return;
    _set(
      (_background ?? const Background()).copyWith(
        mode: BackgroundMode.image,
        uri: picture.uri,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = _background;
    final area = b?.area;
    return ToolPanel(
      title: 'Background',
      hint: area == null
          ? 'Finds the person on your phone and changes what is behind them. '
                'Works best with one person facing the camera.'
          : 'On the preview, drag the frame over the camera’s picture and drag '
                'the corner to resize. Nothing outside it changes.',
      onClose: widget.onClose,
      onApply: _changed
          ? () => editor.apply(_doc.copyWith(background: () => _background))
          : null,
      children: [
        ChoiceRow<BackgroundMode?>(
          label: 'Behind the person',
          options: const {
            null: 'Keep',
            BackgroundMode.blur: 'Blur',
            BackgroundMode.color: 'Color',
            BackgroundMode.image: 'Picture',
          },
          value: b?.mode,
          onChanged: (v) {
            if (v == null) return _set(null);
            final next = b ?? const Background();
            _set(
              next.copyWith(
                mode: v,
                uri: v == BackgroundMode.image && next.uri.isEmpty
                    ? kStudioUri
                    : null,
              ),
            );
          },
        ),
        if (b?.mode == BackgroundMode.blur)
          LabeledSlider(
            label: 'Strength',
            value: b!.blur,
            min: Background.minBlur,
            max: Background.maxBlur,
            format: (v) => '${(v / Background.maxBlur * 100).round()}%',
            onChanged: (v) => _set(b.copyWith(blur: v)),
          ),
        if (b?.mode == BackgroundMode.color)
          ColorRow(
            options: const {0xFFE5E7EB: 'Light gray', ...backdropColors},
            value: b!.color,
            onChanged: (v) => _set(b.copyWith(color: v)),
          ),
        if (b?.mode == BackgroundMode.image) ...[
          ChoiceRow(
            label: 'Picture',
            options: {...kBuiltInPictures, '': 'Your own'},
            value: b!.ownsPicture ? '' : b.uri,
            onChanged: (v) => v.isEmpty ? _pick() : _set(b.copyWith(uri: v)),
          ),
          if (b.ownsPicture)
            OutlinedButton.icon(
              onPressed: _pick,
              icon: const Icon(Icons.image_outlined),
              label: const Text('Choose another picture'),
            ),
        ],
        if (b != null)
          ChoiceRow(
            label: 'Where the camera’s picture is',
            options: const {false: 'Everywhere', true: 'In one part'},
            value: area != null,
            onChanged: (v) =>
                _set(b.copyWith(area: () => v ? area ?? _corner : null)),
          ),
        if (area != null) ...[
          LabeledSlider(
            label: 'Width',
            value: area.w,
            min: Crop.min,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _setArea(area.x, area.y, v, area.h),
          ),
          LabeledSlider(
            label: 'Height',
            value: area.h,
            min: Crop.min,
            max: 1,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => _setArea(area.x, area.y, area.w, v),
          ),
        ],
      ],
    );
  }
}
