import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/format.dart';
import '../../../domain/silence.dart';
import '../../../domain/timeline.dart';
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import '../timeline_view.dart';
import 'panel.dart';

class SilencePanel extends ConsumerStatefulWidget {
  const SilencePanel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;

  @override
  ConsumerState<SilencePanel> createState() => _SilencePanelState();
}

typedef _Found = ({int clip, Range range});

class _SilencePanelState extends ConsumerState<SilencePanel> {
  double _threshold = -35;
  double _minimum = .5;
  double _padding = .1;
  late bool _all =
      ref.read(editorProvider(widget.projectId)).doc.clips.length > 1;

  /// Sections the user chose to keep.
  final _kept = <_Found>{};

  static final _presets = {
    (-40.0, .8, .2): 'Careful',
    (-35.0, .5, .1): 'Balanced',
    (-30.0, .5, .15): 'More',
  };

  void _set({double? threshold, double? minimum, double? padding}) =>
      setState(() {
        _threshold = threshold ?? _threshold;
        _minimum = minimum ?? _minimum;
        _padding = padding ?? _padding;
        _kept.clear();
      });

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorProvider(widget.projectId));
    final editor = ref.read(editorProvider(widget.projectId).notifier);
    final doc = state.doc;
    final searched = [
      for (var i = 0; i < doc.clips.length; i++)
        if ((_all || i == state.selected) && doc.source(doc.clips[i]).hasAudio)
          i,
    ];
    final scope = doc.clips.length < 2
        ? null
        : ChoiceRow(
            label: 'Search in',
            options: {
              true: 'All ${doc.clips.length} clips',
              false: 'Selected clip',
            },
            value: _all,
            onChanged: (v) => setState(() {
              _all = v;
              _kept.clear();
            }),
          );
    if (searched.isEmpty) {
      return ToolPanel(
        title: 'Silence removal',
        hint: _all
            ? 'This project has no sound.'
            : 'This clip has no sound. Choose another clip in the timeline.',
        action: 'Done',
        onClose: widget.onClose,
        onApply: () {},
        children: [?scope],
      );
    }
    final uris = {for (final i in searched) doc.source(doc.clips[i]).uri};
    final loudness = {
      for (final uri in uris) uri: ref.watch(loudnessProvider(uri)),
    };
    final failed = loudness.values.where((l) => l.hasError).firstOrNull;
    if (failed != null) {
      return ToolPanel(
        title: 'Silence removal',
        hint: MediaEngine.errorText(failed.error!),
        action: 'Try again',
        onClose: widget.onClose,
        onApply: null,
        children: [
          ?scope,
          OutlinedButton(
            onPressed: () {
              for (final MapEntry(:key, :value) in loudness.entries) {
                if (value.hasError) ref.invalidate(loudnessProvider(key));
              }
            },
            child: const Text('Try again'),
          ),
        ],
      );
    }
    if (loudness.values.any((l) => l.value == null)) {
      return ToolPanel(
        title: 'Silence removal',
        hint: uris.length > 1
            ? 'Listening to the recordings…'
            : 'Listening to the recording…',
        action: 'Remove sections',
        onClose: widget.onClose,
        children: const [LinearProgressIndicator()],
      );
    }
    List<double> data(int i) => loudness[doc.source(doc.clips[i]).uri]!.value!;
    final found = <_Found>[
      for (final i in searched)
        for (final r in detectSilence(
          data(i),
          windowUs: kLoudnessWindowUs,
          startUs: doc.clips[i].inUs,
          endUs: doc.clips[i].outUs,
          thresholdDb: _threshold,
          minUs: (_minimum * 1000000).round(),
          paddingUs: (_padding * 1000000).round(),
        ))
          (clip: i, range: r),
    ];
    final chosen = [
      for (final f in found)
        if (!_kept.contains(f)) f,
    ];
    // How long they are in the project, whatever the speed of their clip.
    int length(_Found f) =>
        ((f.range.end - f.range.start) / doc.clips[f.clip].speed).round();
    final saved = chosen.fold(0, (t, f) => t + length(f));
    int from(_Found f) {
      final clip = doc.clips[f.clip];
      return doc.clipStartUs(f.clip) +
          ((f.range.start - clip.inUs) / clip.speed).round();
    }

    final ranges = <int, List<Range>>{};
    for (final f in chosen) {
      ranges.putIfAbsent(f.clip, () => []).add(f.range);
    }
    final shown = searched.contains(state.selected)
        ? state.selected
        : searched.first;
    final clip = doc.clips[shown];
    return ToolPanel(
      title: 'Silence removal',
      // At the top, so it can be seen without scrolling.
      hint: found.isEmpty
          ? 'No quiet sections found. Background noise can hide pauses: '
                'try a higher threshold.'
          : '${found.length} found · '
                '${timecode(saved, tenths: true)} will be removed',
      action: chosen.isEmpty
          ? 'Nothing selected'
          : 'Remove ${chosen.length} section${chosen.length == 1 ? '' : 's'}',
      onClose: widget.onClose,
      onApply: chosen.isEmpty
          ? null
          : () => editor.apply(doc.removeFromClips(ranges), atUs: 0),
      rows: (
        count: found.length,
        builder: (context, i) {
          final f = found[i];
          final range =
              '${timecode(from(f), tenths: true)} – '
              '${timecode(from(f) + length(f), tenths: true)}';
          return Row(
            children: [
              Checkbox(
                semanticLabel: 'Remove $range',
                value: !_kept.contains(f),
                onChanged: (v) =>
                    setState(() => v! ? _kept.remove(f) : _kept.add(f)),
              ),
              Expanded(child: Text(range, style: timecodeStyle)),
              TextButton(
                onPressed: () => editor
                  ..seek(from(f) - 500000)
                  ..play(),
                child: const Text('Listen'),
              ),
            ],
          );
        },
      ),
      children: [
        ?scope,
        SizedBox(
          height: 56,
          child: CustomPaint(
            painter: WaveformPainter(
              data: data(shown),
              inUs: clip.inUs,
              outUs: clip.outUs,
              marked: ranges[shown] ?? const [],
            ),
          ),
        ),
        ChoiceRow(
          label: 'Pauses to find',
          options: _presets,
          value: (_threshold, _minimum, _padding),
          onChanged: (v) => _set(threshold: v.$1, minimum: v.$2, padding: v.$3),
        ),
        LabeledSlider(
          label: 'Threshold',
          value: _threshold,
          min: -60,
          max: -15,
          divisions: 45,
          format: (v) => '${v.round()} dB',
          onChanged: (v) => _set(threshold: v.roundToDouble()),
        ),
        LabeledSlider(
          label: 'Minimum silence',
          value: _minimum,
          min: .3,
          max: 3,
          divisions: 27,
          format: (v) => '${v.toStringAsFixed(1)} s',
          onChanged: (v) => _set(minimum: (v * 10).round() / 10),
        ),
        LabeledSlider(
          label: 'Quiet to keep on each side',
          value: _padding,
          min: .05,
          max: 1,
          divisions: 19,
          format: (v) => '${v.toStringAsFixed(2)} s',
          onChanged: (v) => _set(padding: (v * 20).round() / 20),
        ),
      ],
    );
  }
}
