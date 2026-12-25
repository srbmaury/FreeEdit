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

class _SilencePanelState extends ConsumerState<SilencePanel> {
  double _threshold = -35;
  double _minimum = .5;

  /// Sections the user chose to keep, by start time.
  final _kept = <int>{};

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorProvider(widget.projectId));
    final editor = ref.read(editorProvider(widget.projectId).notifier);
    final clip = state.doc.clips[state.selected];
    final source = state.doc.source(clip);
    if (!source.hasAudio) {
      return ToolPanel(
        title: 'Silence removal',
        hint: 'This clip has no sound. Choose another clip in the timeline.',
        action: 'Done',
        onClose: widget.onClose,
        onApply: () {},
        children: const [],
      );
    }
    final loudness = ref.watch(loudnessProvider(source.uri));
    if (loudness.hasError) {
      return ToolPanel(
        title: 'Silence removal',
        hint: MediaEngine.errorText(loudness.error!),
        action: 'Try again',
        onClose: widget.onClose,
        onApply: null,
        children: [
          OutlinedButton(
            onPressed: () => ref.invalidate(loudnessProvider(source.uri)),
            child: const Text('Try again'),
          ),
        ],
      );
    }
    final data = loudness.value;
    if (data == null) {
      return ToolPanel(
        title: 'Silence removal',
        hint: 'Listening to the recording…',
        action: 'Remove sections',
        onClose: widget.onClose,
        children: const [LinearProgressIndicator()],
      );
    }
    final found = detectSilence(
      data,
      windowUs: kLoudnessWindowUs,
      startUs: clip.inUs,
      endUs: clip.outUs,
      thresholdDb: _threshold,
      minUs: (_minimum * 1000000).round(),
    );
    final chosen = [
      for (final r in found)
        if (!_kept.contains(r.start)) r,
    ];
    final saved = chosen.fold(0, (t, r) => t + r.end - r.start);

    void listen(Range r) {
      final start = state.doc.clipStartUs(state.selected);
      editor
        ..seek(start + ((r.start - clip.inUs) / clip.speed).round() - 500000)
        ..play();
    }

    return ToolPanel(
      title: 'Silence removal',
      hint: 'Review the quiet sections before removing them.',
      action: chosen.isEmpty
          ? 'Nothing selected'
          : 'Remove ${chosen.length} section${chosen.length == 1 ? '' : 's'}',
      onClose: widget.onClose,
      onApply: chosen.isEmpty
          ? null
          : () => editor.apply(
              state.doc.removeFromClip(state.selected, chosen),
              atUs: 0,
            ),
      children: [
        SizedBox(
          height: 56,
          child: CustomPaint(
            painter: WaveformPainter(
              data: data,
              inUs: clip.inUs,
              outUs: clip.outUs,
              marked: chosen,
            ),
          ),
        ),
        LabeledSlider(
          label: 'Threshold',
          value: _threshold,
          min: -60,
          max: -15,
          divisions: 45,
          format: (v) => '${v.round()} dB',
          onChanged: (v) => setState(() {
            _threshold = v;
            _kept.clear();
          }),
        ),
        LabeledSlider(
          label: 'Minimum silence',
          value: _minimum,
          min: .3,
          max: 3,
          divisions: 27,
          format: (v) => '${v.toStringAsFixed(1)} s',
          onChanged: (v) => setState(() {
            _minimum = v;
            _kept.clear();
          }),
        ),
        Text(
          found.isEmpty
              ? 'No quiet sections found. Background noise can hide pauses: '
                    'try a higher threshold.'
              : '${found.length} found · '
                    '${timecode(saved, tenths: true)} will be removed',
          style: context.text.bodyMedium,
        ),
        if (found.isNotEmpty)
          SizedBox(
            height: (found.length * 48.0).clamp(0, 192),
            child: ListView.builder(
              itemExtent: 48,
              itemCount: found.length,
              itemBuilder: (context, i) {
                final r = found[i];
                final range =
                    '${timecode(r.start, tenths: true)} – '
                    '${timecode(r.end, tenths: true)}';
                return Row(
                  children: [
                    Checkbox(
                      semanticLabel: 'Remove $range',
                      value: !_kept.contains(r.start),
                      onChanged: (v) => setState(
                        () => v! ? _kept.remove(r.start) : _kept.add(r.start),
                      ),
                    ),
                    Expanded(child: Text(range, style: timecodeStyle)),
                    TextButton(
                      onPressed: () => listen(r),
                      child: const Text('Listen'),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}
