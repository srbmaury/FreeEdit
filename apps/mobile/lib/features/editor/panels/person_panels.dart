import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/widgets.dart';
import '../../../domain/project.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import 'clip_panels.dart';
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
          ChoiceRow<int?>(
            label: 'Outline',
            options: const {null: 'None', ...backdropColors},
            value: p.outline,
            onChanged: (v) => _set(p.copyWith(outline: () => v)),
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
class BackgroundPanel extends ConsumerWidget {
  const BackgroundPanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorProvider(projectId));
    final editor = ref.read(editorProvider(projectId).notifier);
    final background = state.shown.background;
    void set(Background? b) => editor.tryOut(
      ref.read(editorProvider(projectId)).shown.copyWith(background: () => b),
    );
    Future<void> pick() async {
      final host = ref.read(mediaProvider).host;
      try {
        final file = (await host.pick(PickKind.image, false)).firstOrNull;
        if (file == null || !context.mounted) return;
        final now = ref.read(editorProvider(projectId)).shown.background;
        set(
          (now ?? const Background()).copyWith(
            mode: BackgroundMode.image,
            uri: file.uri,
          ),
        );
      } on PlatformException catch (e) {
        if (context.mounted) showMessage(context, MediaEngine.errorText(e));
      }
    }

    return ToolPanel(
      title: 'Background',
      hint:
          'Finds the person on your phone and changes what is behind them. '
          'Works best with one person facing the camera.',
      onClose: onClose,
      onApply: state.draft == null ? null : editor.applyDraft,
      children: [
        ChoiceRow<BackgroundMode?>(
          label: 'Behind the person',
          options: const {
            null: 'Keep',
            BackgroundMode.blur: 'Blur',
            BackgroundMode.color: 'Color',
            BackgroundMode.image: 'Picture',
          },
          value: background?.mode,
          onChanged: (v) {
            if (v == null) return set(null);
            final next = (background ?? const Background());
            if (v == BackgroundMode.image && next.uri.isEmpty) {
              pick();
            } else {
              set(next.copyWith(mode: v));
            }
          },
        ),
        if (background?.mode == BackgroundMode.blur)
          LabeledSlider(
            label: 'Strength',
            value: background!.blur,
            min: Background.minBlur,
            max: Background.maxBlur,
            format: (v) => '${(v / Background.maxBlur * 100).round()}%',
            onChanged: (v) => set(background.copyWith(blur: v)),
          ),
        if (background?.mode == BackgroundMode.color)
          ChoiceRow(
            label: 'Color',
            options: const {0xFFE5E7EB: 'Light gray', ...backdropColors},
            value: background!.color,
            onChanged: (v) => set(background.copyWith(color: v)),
          ),
        if (background?.mode == BackgroundMode.image)
          OutlinedButton.icon(
            onPressed: pick,
            icon: const Icon(Icons.image_outlined),
            label: const Text('Choose another picture'),
          ),
      ],
    );
  }
}
