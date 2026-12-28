import 'dart:math' as math;

import 'package:flutter/material.dart' hide Clip;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/format.dart';
import '../../../domain/levels.dart';
import '../../../domain/project.dart';
import '../../../domain/timeline.dart';
import '../editor_controller.dart';
import 'controls.dart';
import 'marks_panel.dart';
import 'panel.dart';

abstract class _Panel extends ConsumerStatefulWidget {
  const _Panel(this.projectId, {super.key, required this.onClose});
  final String projectId;
  final VoidCallback onClose;
}

mixin _Editing<T extends _Panel> on ConsumerState<T> {
  EditorState get state => ref.watch(editorProvider(widget.projectId));
  EditorController get editor =>
      ref.read(editorProvider(widget.projectId).notifier);

  /// Changes one clip, or all of them, starting from the saved edit.
  void change(Clip Function(Clip) f, {bool all = false}) {
    final s = ref.read(editorProvider(widget.projectId));
    try {
      editor.tryOut(
        all ? s.doc.updateAllClips(f) : s.doc.updateClip(s.selected, f),
      );
    } on EditException catch (e) {
      showMessage(context, e.message);
    }
  }
}

class _AllClips extends StatelessWidget {
  const _AllClips({
    required this.count,
    required this.value,
    required this.onChanged,
  });
  final int count;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => count < 2
      ? const SizedBox.shrink()
      : SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Apply to all $count clips'),
          value: value,
          onChanged: onChanged,
        );
}

class TrimPanel extends _Panel {
  const TrimPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<TrimPanel> createState() => _TrimPanelState();
}

class _TrimPanelState extends ConsumerState<TrimPanel> with _Editing {
  late int _in, _out;
  int? _clip;

  @override
  Widget build(BuildContext context) {
    final s = state;
    final clip = s.doc.clips[s.selected];
    final max = s.doc.source(clip).durationUs;
    if (_clip != s.selected) {
      _clip = s.selected;
      _in = clip.inUs;
      _out = clip.outUs;
    }
    void set({int? start, int? end}) {
      setState(() {
        if (start != null) _in = start.clamp(0, _out - kMinClipUs);
        if (end != null) _out = end.clamp(_in + kMinClipUs, max);
      });
      final doc = s.doc.trim(s.selected, _in, _out);
      editor.tryOut(doc);
      // Show the edge being changed.
      final from = doc.clipStartUs(s.selected);
      editor.seek(
        start != null ? from : from + doc.clips[s.selected].durationUs - 40000,
      );
    }

    return ToolPanel(
      title: 'Trim',
      hint: s.doc.clips.length > 1
          ? 'Clip ${s.selected + 1}. Tap another clip in the timeline to trim it.'
          : 'Adjust the start and end of the clip.',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        if (max > kMinClipUs)
          RangeSlider(
            values: RangeValues(_in.toDouble(), _out.toDouble()),
            max: max.toDouble(),
            labels: RangeLabels(timecode(_in), timecode(_out)),
            semanticFormatterCallback: (v) => timecode(v.round(), tenths: true),
            onChanged: (v) {
              final start = v.start.round(), end = v.end.round();
              if (start != _in) set(start: start);
              if (end != _out) set(end: end);
            },
          ),
        TimeField(
          label: 'Start',
          valueUs: _in,
          onChanged: (v) => set(start: v),
        ),
        TimeField(
          label: 'End',
          valueUs: _out,
          onChanged: (v) => set(end: v),
        ),
      ],
    );
  }
}

/// Time input with 0.1 second steps, the precise alternative to dragging.
class TimeField extends StatefulWidget {
  const TimeField({
    super.key,
    required this.label,
    required this.valueUs,
    required this.onChanged,
  });
  final String label;
  final int valueUs;
  final ValueChanged<int> onChanged;

  @override
  State<TimeField> createState() => _TimeFieldState();
}

class _TimeFieldState extends State<TimeField> {
  late final _text = TextEditingController(text: _format());
  final _focus = FocusNode();
  String? _error;

  String _format() => timecode(widget.valueUs, tenths: true);

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _submit();
    });
  }

  @override
  void didUpdateWidget(TimeField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && old.valueUs != widget.valueUs) {
      _text.text = _format();
      _error = null;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_text.text == _format()) return;
    final v = parseTimecode(_text.text);
    setState(() => _error = v == null ? 'Use minutes:seconds' : null);
    if (v == null) return;
    widget.onChanged(v);
    // Shows what was used, which can differ when the time was out of range.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _text.text = _format();
    });
  }

  /// Used while typing, so that no button can miss a time just typed.
  void _typed(String text) {
    if (parseTimecode(text) case final v?) widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      IconButton(
        tooltip: '${widget.label}: 0.1 seconds earlier',
        onPressed: () => widget.onChanged(widget.valueUs - 100000),
        icon: const Icon(Icons.remove),
      ),
      Expanded(
        child: TextField(
          controller: _text,
          focusNode: _focus,
          keyboardType: TextInputType.datetime,
          textAlign: TextAlign.center,
          style: timecodeStyle.copyWith(fontSize: 16),
          decoration: InputDecoration(
            labelText: widget.label,
            errorText: _error,
          ),
          onChanged: _typed,
          onSubmitted: (_) => _submit(),
        ),
      ),
      IconButton(
        tooltip: '${widget.label}: 0.1 seconds later',
        onPressed: () => widget.onChanged(widget.valueUs + 100000),
        icon: const Icon(Icons.add),
      ),
    ],
  );
}

/// Lets a tool change a part of a clip instead of all of it. The part is kept
/// in the time of the recording, which stays the same when the speed changes.
mixin _Parts<T extends _Panel> on _Editing<T> {
  late final MarkEdit _edit;
  bool part = false;
  int _from = 0, _to = 0;
  int? _partOf;

  EditDoc get _saved => ref.read(editorProvider(widget.projectId)).doc;
  int get _index => ref.read(editorProvider(widget.projectId)).selected;
  Clip get _whole => _saved.clips[_index];

  /// Shows the change to the chosen part.
  void showPart();

  @override
  void initState() {
    super.initState();
    _edit = ref.read(markEditProvider(widget.projectId));
  }

  @override
  void dispose() {
    final edit = _edit;
    WidgetsBinding.instance.addPostFrameCallback((_) => edit.showRange(null));
    super.dispose();
  }

  int _projectUs(int sourceUs) =>
      _saved.clipStartUs(_index) +
      ((sourceUs - _whole.inUs) / _whole.speed).round();
  int _sourceUs(int projectUs) =>
      _whole.inUs +
      ((projectUs - _saved.clipStartUs(_index)) * _whole.speed).round();

  /// When a moment of the recording plays in what is shown now.
  int _shownUs(int sourceUs) {
    final shown = ref.read(editorProvider(widget.projectId)).shown;
    for (final (i, c) in shown.clips.indexed) {
      final own = c.id == _whole.id || c.id.startsWith('${_whole.id}/');
      if (own && sourceUs >= c.inUs && sourceUs <= c.outUs) {
        return shown.clipStartUs(i) + ((sourceUs - c.inUs) / c.speed).round();
      }
    }
    return shown.clipStartUs(_index);
  }

  /// The playhead in the saved project.
  int _now() {
    final at = editor.preview.value.positionUs;
    final shown = ref.read(editorProvider(widget.projectId)).shown;
    final content = shown.contentAt(at);
    if (content == null) return at;
    final own =
        content.clip.id == _whole.id ||
        content.clip.id.startsWith('${_whole.id}/');
    return own ? _projectUs(content.sourceUs) : at;
  }

  /// Starts with two seconds from the playhead.
  void _choosePart() {
    final clip = _whole;
    _partOf = _index;
    final int at = _sourceUs(_now())
        .clamp(clip.inUs, math.max(clip.inUs, clip.outUs - 500000));
    _from = at;
    _to = math.min(clip.outUs, at + (2000000 * clip.speed).round());
  }

  void _mark() => _edit.showRange(
    part ? (start: _shownUs(_from), end: _shownUs(_to)) : null,
  );

  void _showPart() {
    showPart();
    _mark();
  }

  /// Goes back to the whole clip when another one is chosen.
  void watchClip() => ref.listen(
    editorProvider(widget.projectId).select((s) => s.selected),
    (_, now) {
      if (!part || now == _partOf) return;
      editor.discardDraft();
      setState(_choosePart);
      _mark();
    },
  );

  List<Widget> partControls(String whole) {
    final start = _saved.clipStartUs(_index);
    return [
      ChoiceRow(
        label: 'Change',
        options: {false: whole, true: 'A part of it'},
        value: part,
        onChanged: (v) {
          if (v == part) return;
          editor.discardDraft();
          setState(() {
            part = v;
            if (v) _choosePart();
          });
          _mark();
        },
      ),
      if (part)
        PartFields(
          startUs: _projectUs(_from),
          endUs: _projectUs(_to),
          minUs: start,
          maxUs: start + _whole.durationUs,
          now: _now,
          onChanged: (from, to, {required atEnd}) {
            setState(() {
              _from = _sourceUs(from).clamp(_whole.inUs, _whole.outUs);
              _to = _sourceUs(to).clamp(_whole.inUs, _whole.outUs);
            });
            _showPart();
            editor.seek(atEnd ? _shownUs(_to) - 40000 : _shownUs(_from));
          },
        ),
    ];
  }
}

class SpeedPanel extends _Panel {
  const SpeedPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<SpeedPanel> createState() => _SpeedPanelState();
}

class _SpeedPanelState extends ConsumerState<SpeedPanel> with _Editing, _Parts {
  bool _all = false;
  double _speed = 1;

  static String _label(double v) =>
      '${v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×';

  @override
  void showPart() {
    if (_speed == _whole.speed) return editor.discardDraft();
    try {
      editor.tryOut(_saved.withPartSpeed(_index, _from, _to, _speed));
    } on EditException catch (e) {
      editor.discardDraft();
      showMessage(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    watchClip();
    final s = state;
    final speed = part ? _speed : s.clip.speed;
    void set(double v) {
      if (!part) return change((c) => c.copyWith(speed: v), all: _all);
      setState(() => _speed = v);
      _showPart();
    }

    return ToolPanel(
      title: 'Speed',
      hint: 'Voices keep their natural pitch.',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        ...partControls('The whole clip'),
        ChoiceRow(
          label: 'Common speeds',
          options: {
            for (final v in [.25, .5, 1.0, 1.5, 2.0, 4.0]) v: _label(v),
          },
          value: speed,
          onChanged: set,
        ),
        LabeledSlider(
          label: 'Speed',
          value: speed,
          min: .25,
          max: 4,
          divisions: 75,
          format: _label,
          onChanged: set,
        ),
        if (!part)
          _AllClips(
            count: s.doc.clips.length,
            value: _all,
            onChanged: (v) {
              setState(() => _all = v);
              set(speed);
            },
          ),
      ],
    );
  }
}

class VolumePanel extends _Panel {
  const VolumePanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<VolumePanel> createState() => _VolumePanelState();
}

class _VolumePanelState extends ConsumerState<VolumePanel>
    with _Editing, _Parts {
  bool _all = false;

  /// Multiplies the clip's volume in the chosen part.
  double _volume = .5;
  int _fadeUs = 50000;

  static String _label(double v) => v == 0 ? 'Muted' : '${(v * 100).round()}%';

  @override
  void showPart() => change(
    (c) => c.withLevel(
      Level(startUs: _from, endUs: _to, volume: _volume, fadeUs: _fadeUs),
    ),
  );

  @override
  Widget build(BuildContext context) {
    watchClip();
    final s = state;
    final volume = part ? _volume : s.clip.volume;
    void set(double v) {
      if (!part) return change((c) => c.copyWith(volume: v), all: _all);
      setState(() => _volume = v);
      _showPart();
    }

    final saved = _whole;
    return ToolPanel(
      title: 'Volume',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        ...partControls('The whole clip'),
        LabeledSlider(
          label: part ? 'Volume of this part' : 'Volume',
          value: volume,
          min: 0,
          max: 2,
          divisions: 40,
          format: _label,
          onChanged: set,
        ),
        if (volume > 1)
          Text(
            'Loud parts may distort above 100%.',
            style: context.text.bodySmall,
          ),
        if (part)
          LabeledSlider(
            label: 'Fade at its edges',
            value: _fadeUs.toDouble(),
            min: 0,
            max: kMaxLevelFadeUs.toDouble(),
            divisions: 25,
            format: easeText,
            onChanged: (v) {
              setState(() => _fadeUs = v.round());
              _showPart();
            },
          ),
        OutlinedButton.icon(
          onPressed: () => set(volume == 0 ? 1 : 0),
          icon: Icon(volume == 0 ? Icons.volume_up : Icons.volume_off),
          label: Text(volume == 0 ? 'Unmute' : 'Mute'),
        ),
        if (!part && saved.levels.isNotEmpty) ...[
          Text('Parts with their own volume', style: context.text.bodySmall),
          for (final l in s.clip.levels)
            if (l.endUs > saved.inUs && l.startUs < saved.outUs)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${timecode(_projectUs(math.max(l.startUs, saved.inUs)), tenths: true)}'
                      ' – '
                      '${timecode(_projectUs(math.min(l.endUs, saved.outUs)), tenths: true)}'
                      ' · ${_label(l.volume)}',
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove this change',
                    onPressed: () {
                      final left = [
                        for (final o in s.clip.levels)
                          if (o != l) o,
                      ];
                      final volume = s.clip.volume;
                      change((c) => c.copyWith(levels: left, volume: volume));
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
        ],
        if (!part)
          _AllClips(
            count: s.doc.clips.length,
            value: _all,
            onChanged: (v) {
              setState(() => _all = v);
              set(volume);
            },
          ),
      ],
    );
  }
}

/// Takes a part out of the project in one step, also across clips.
class CutPanel extends _Panel {
  const CutPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<CutPanel> createState() => _CutPanelState();
}

class _CutPanelState extends ConsumerState<CutPanel> with _Editing {
  late final MarkEdit _edit;
  late final EditDoc _doc = ref.read(editorProvider(widget.projectId)).doc;
  late int _start, _end;
  bool _result = false;

  @override
  void initState() {
    super.initState();
    _edit = ref.read(markEditProvider(widget.projectId));
    final total = _doc.durationUs;
    _start = editor.preview.value.positionUs.clamp(
      0,
      math.max(0, total - 500000),
    );
    _end = math.min(total, _start + 2000000);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _show();
    });
  }

  @override
  void dispose() {
    final edit = _edit;
    WidgetsBinding.instance.addPostFrameCallback((_) => edit.showRange(null));
    super.dispose();
  }

  void _show() {
    _edit.showRange(_result ? null : (start: _start, end: _end));
    if (!_result) return editor.discardDraft();
    try {
      editor.tryOut(_doc.withoutRange(_start, _end));
    } on EditException catch (e) {
      setState(() => _result = false);
      _edit.showRange((start: _start, end: _end));
      showMessage(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) => ToolPanel(
    title: 'Cut a part',
    hint: _result
        ? 'This is how it plays without the part.'
        : 'Removes the part marked in the timeline. What follows moves up.',
    action: 'Cut ${timecode(_end - _start, tenths: true)}',
    onClose: widget.onClose,
    onApply: () {
      final next = _doc.withoutRange(_start, _end);
      editor.apply(next, atUs: math.min(_start, next.durationUs - 1));
    },
    children: [
      ChoiceRow(
        label: 'Preview',
        options: const {false: 'Choose the part', true: 'Result'},
        value: _result,
        onChanged: (v) {
          setState(() => _result = v);
          _show();
          if (v) editor.seek(math.max(0, _start - 1000000));
        },
      ),
      if (!_result)
        PartFields(
          startUs: _start,
          endUs: _end,
          minUs: 0,
          maxUs: _doc.durationUs,
          now: () => editor.preview.value.positionUs,
          onChanged: (start, end, {required atEnd}) {
            setState(() {
              _start = start;
              _end = end;
            });
            _show();
            editor.seek(atEnd ? end : start);
          },
        ),
    ],
  );
}

class SoundPanel extends _Panel {
  const SoundPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<SoundPanel> createState() => _SoundPanelState();
}

class _SoundPanelState extends ConsumerState<SoundPanel> with _Editing {
  @override
  Widget build(BuildContext context) {
    final s = state;
    final doc = s.shown;
    String seconds(double v) =>
        v == 0 ? 'Off' : '${(v / 1000000).toStringAsFixed(1)} s';
    return ToolPanel(
      title: 'Level & fades',
      hint: 'These change the sound of the whole project.',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Even out speech'),
          subtitle: const Text(
            'Makes quiet voices louder and loud ones quieter.',
          ),
          value: doc.levelSpeech,
          onChanged: (v) => editor.tryOut(doc.copyWith(levelSpeech: v)),
        ),
        LabeledSlider(
          label: 'Fade in',
          value: doc.fadeInUs.toDouble(),
          min: 0,
          max: kMaxSoundFadeUs.toDouble(),
          divisions: 50,
          format: seconds,
          onChanged: (v) => editor.tryOut(doc.copyWith(fadeInUs: v.round())),
        ),
        LabeledSlider(
          label: 'Fade out',
          value: doc.fadeOutUs.toDouble(),
          min: 0,
          max: kMaxSoundFadeUs.toDouble(),
          divisions: 50,
          format: seconds,
          onChanged: (v) => editor.tryOut(doc.copyWith(fadeOutUs: v.round())),
        ),
      ],
    );
  }
}

class NoisePanel extends _Panel {
  const NoisePanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<NoisePanel> createState() => _NoisePanelState();
}

class _NoisePanelState extends ConsumerState<NoisePanel> with _Editing {
  late NoiseRemoval _level;
  bool _original = false;
  bool _all = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(editorProvider(widget.projectId));
    final now = s.clip.noise;
    _level = now == NoiseRemoval.off ? NoiseRemoval.natural : now;
    // Let the first press of play demonstrate the suggestion.
    if (_level != now && s.doc.source(s.clip).hasAudio) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _show();
      });
    }
  }

  void _show() => change(
    (c) => c.copyWith(noise: _original ? NoiseRemoval.off : _level),
    all: _all,
  );

  @override
  Widget build(BuildContext context) {
    final s = state;
    final saved = s.doc.clips[s.selected].noise;
    if (!s.doc.source(s.clip).hasAudio) {
      return ToolPanel(
        title: 'Noise removal',
        hint: 'This clip has no sound. Choose another clip in the timeline.',
        action: 'Done',
        onClose: widget.onClose,
        onApply: () {},
        children: const [],
      );
    }
    return ToolPanel(
      title: 'Noise removal',
      hint: 'Best for speech. It can thin out music.',
      onClose: widget.onClose,
      onApply: _level == saved && !_all
          ? null
          : () {
              _original = false;
              _show();
              editor.applyDraft();
            },
      children: [
        ChoiceRow(
          label: 'Strength',
          options: {for (final n in NoiseRemoval.values) n: n.label},
          value: _level,
          onChanged: (v) {
            setState(() {
              _level = v;
              _original = false;
            });
            _show();
          },
        ),
        if (_level != NoiseRemoval.off)
          ChoiceRow(
            label: 'Listen to',
            options: const {true: 'Original', false: 'Cleaned'},
            value: _original,
            onChanged: (v) {
              setState(() => _original = v);
              _show();
            },
          ),
        _AllClips(
          count: s.doc.clips.length,
          value: _all,
          onChanged: (v) {
            setState(() => _all = v);
            _show();
          },
        ),
      ],
    );
  }
}

class FilterPanel extends _Panel {
  const FilterPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<FilterPanel> createState() => _FilterPanelState();
}

class _FilterPanelState extends ConsumerState<FilterPanel> with _Editing {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final s = state;
    void set({Look? look, double? strength}) {
      final l = look ?? s.clip.look;
      final k = strength ?? s.clip.lookIntensity;
      change(
        (c) => c.copyWith(look: l, lookIntensity: k),
        all: _all,
      );
    }

    return ToolPanel(
      title: 'Filters',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        ChoiceRow(
          label: 'Preset',
          options: {for (final l in Look.values) l: l.label},
          value: s.clip.look,
          onChanged: (v) => set(look: v),
        ),
        if (s.clip.look != Look.original)
          LabeledSlider(
            label: 'Intensity',
            value: s.clip.lookIntensity,
            min: 0,
            max: 1,
            divisions: 20,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (v) => set(strength: v),
          ),
        _AllClips(
          count: s.doc.clips.length,
          value: _all,
          onChanged: (v) {
            setState(() => _all = v);
            set();
          },
        ),
      ],
    );
  }
}

class MergePanel extends _Panel {
  const MergePanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<MergePanel> createState() => _MergePanelState();
}

class _MergePanelState extends ConsumerState<MergePanel> with _Editing {
  bool _adding = false;

  Future<void> _add() async {
    setState(() => _adding = true);
    try {
      final problems = await editor.addMedia();
      if (mounted && problems.isNotEmpty) {
        showMessage(context, problems.join('\n'));
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = state.doc;
    final last = doc.clips.length - 1;
    return ToolPanel(
      title: 'Clips',
      hint: 'Arrange clips in playback order. Drag a handle or use the arrows.',
      action: 'Done',
      onClose: widget.onClose,
      onApply: () {},
      children: [
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: doc.clips.length,
          onReorderItem: (from, to) =>
              editor.apply(doc.moveClip(from, to), select: to),
          itemBuilder: (context, i) {
            final clip = doc.clips[i];
            final source = doc.source(clip);
            return Padding(
              key: ValueKey(clip.id),
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 64,
                    height: 40,
                    child: source.hasVideo
                        ? ThumbImage(
                            ref
                                .watch(
                                  thumbProvider((
                                    uri: source.uri,
                                    timeUs: clip.inUs,
                                  )),
                                )
                                .value,
                          )
                        : const ThumbImage(null, audio: true),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          doc.sourceLabel(source),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          timecode(clip.durationUs, tenths: true),
                          style: context.text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Move clip ${i + 1} earlier',
                    onPressed: i == 0
                        ? null
                        : () => editor.apply(
                            doc.moveClip(i, i - 1),
                            select: i - 1,
                          ),
                    icon: const Icon(Icons.arrow_upward),
                  ),
                  IconButton(
                    tooltip: 'Move clip ${i + 1} later',
                    onPressed: i == last
                        ? null
                        : () => editor.apply(
                            doc.moveClip(i, i + 1),
                            select: i + 1,
                          ),
                    icon: const Icon(Icons.arrow_downward),
                  ),
                  ReorderableDragStartListener(
                    index: i,
                    child: const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(Icons.drag_handle),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        OutlinedButton.icon(
          onPressed: _adding ? null : _add,
          icon: const Icon(Icons.add),
          label: Text(_adding ? 'Adding…' : 'Add clips'),
        ),
      ],
    );
  }
}

class TransitionsPanel extends _Panel {
  const TransitionsPanel(super.projectId, {super.key, required super.onClose});
  @override
  ConsumerState<TransitionsPanel> createState() => _TransitionsPanelState();
}

class _TransitionsPanelState extends ConsumerState<TransitionsPanel>
    with _Editing {
  bool _all = false;

  void _set(int fadeUs) {
    final s = ref.read(editorProvider(widget.projectId));
    final join = math.max(1, s.selected);
    var clips = s.doc;
    for (var i = 1; i < clips.clips.length; i++) {
      if (_all || i == join) {
        final fits = math.min(fadeUs, EditDoc.maxFadeUs(clips.clips, i));
        clips = clips.updateClip(i, (c) => c.copyWith(fadeUs: fits));
      }
    }
    // Pressing play then shows the change.
    editor
      ..seek(math.max(0, clips.clipStartUs(join) - 1000000))
      ..tryOut(clips);
  }

  @override
  Widget build(BuildContext context) {
    final s = state;
    final clips = s.shown.clips;
    if (clips.length < 2) {
      return ToolPanel(
        title: 'Transitions',
        hint: 'Transitions go between clips. Add another clip first.',
        action: 'Done',
        onClose: widget.onClose,
        onApply: () {},
        children: const [],
      );
    }
    final join = math.max(1, s.selected);
    final fade = clips[join].fadeUs;
    // Whole tenths, so the slider can reach its end.
    final max = EditDoc.maxFadeUs(s.doc.clips, join) ~/ 100000 * 100000;
    return ToolPanel(
      title: 'Transitions',
      hint: max == 0
          ? 'Clips $join and ${join + 1} are too short to blend.'
          : 'From clip $join to clip ${join + 1}. '
                'Blending overlaps them, so the video gets shorter.',
      onClose: widget.onClose,
      onApply: s.draft == null ? null : editor.applyDraft,
      children: [
        if (max > 0)
          ChoiceRow(
            label: 'Type',
            options: const {false: 'Cut', true: 'Dissolve'},
            value: fade > 0,
            onChanged: (v) => _set(v ? math.min(500000, max) : 0),
          ),
        if (fade > 0 && max > kMinFadeUs)
          LabeledSlider(
            label: 'Duration',
            value: math.min(fade, max) / 1000000,
            min: kMinFadeUs / 1000000,
            max: max / 1000000,
            divisions: (max - kMinFadeUs) ~/ 100000,
            format: (v) => '${v.toStringAsFixed(1)} s',
            onChanged: (v) => _set((v * 10).round() * 100000),
          ),
        if (clips.length > 2)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Apply to all ${clips.length - 1} joins'),
            value: _all,
            onChanged: (v) {
              setState(() => _all = v);
              _set(fade);
            },
          ),
      ],
    );
  }
}
