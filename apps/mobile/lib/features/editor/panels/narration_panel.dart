import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/format.dart';
import '../../../domain/project.dart';
import '../../../services/media/media_api.g.dart' show SpeechVoice;
import '../../../services/media/media_engine.dart';
import '../editor_controller.dart';
import '../../narration/voices.dart';
import 'clip_panels.dart';
import 'panel.dart';

class NarrationPanel extends ConsumerStatefulWidget {
  const NarrationPanel(
    this.projectId, {
    super.key,
    required this.item,
    this.made,
    required this.onClose,
  });
  final String projectId;

  /// Null adds new narration at the playhead.
  final Narration? item;

  /// Speech that is ready to be added.
  final Narration? made;
  final VoidCallback onClose;

  @override
  ConsumerState<NarrationPanel> createState() => _NarrationPanelState();
}

class _NarrationPanelState extends ConsumerState<NarrationPanel> {
  late final MediaEngine _media = ref.read(mediaProvider);
  late final EditorController _editor = ref.read(
    editorProvider(widget.projectId).notifier,
  );
  late final EditDoc _doc = ref.read(editorProvider(widget.projectId)).doc;
  late final _text = TextEditingController(text: _made?.text);

  /// What Apply saves. Null until speech was made.
  late Narration? _made = widget.item ?? widget.made;
  late int _startUs = widget.item?.startUs ?? _freeStart();
  late double _rate = _made?.rate ?? 1;
  List<SpeechVoice>? _voices;
  SpeechVoice? _voice;
  bool _busy = false;
  bool _applied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    if (_busy) unawaited(_media.host.stopSpeaking());
    if (!_applied) _discard(_made);
    _text.dispose();
    super.dispose();
  }

  /// The playhead, or the end of the narration it is in.
  int _freeStart() {
    final last = math.max(0, _doc.durationUs - 1000000);
    var at = _editor.preview.value.positionUs.clamp(0, last);
    for (final n in [
      ..._doc.narrations,
    ]..sort((a, b) => a.startUs.compareTo(b.startUs))) {
      if (at >= n.startUs && at < n.endUs) at = n.endUs;
    }
    return at.clamp(0, last);
  }

  Future<void> _load() async {
    List<SpeechVoice> voices;
    try {
      voices = await _media.host.voices();
    } on PlatformException {
      voices = const [];
    }
    if (!mounted) return;
    setState(() {
      _voices = voices;
      _voice =
          voices.where((v) => v.id == _made?.voice).firstOrNull ??
          voices.firstOrNull;
    });
  }

  /// Deletes speech that was never saved in the project.
  void _discard(Narration? made) {
    if (made == null || made.uri == widget.item?.uri) return;
    unawaited(_media.host.releaseUris([made.uri]));
  }

  EditDoc _with(Narration? n) => _doc.copyWith(
    narrations: [
      for (final other in _doc.narrations)
        if (other.id != widget.item?.id) other,
      ?n,
    ]..sort((a, b) => a.startUs.compareTo(b.startUs)),
  );

  Future<void> _generate() async {
    final voice = _voice!, text = _text.text.trim(), rate = _rate;
    FocusManager.instance.primaryFocus?.unfocus();
    _editor.pause();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final speech = await _media.host.speak(text, voice.id, rate);
      final made = Narration(
        id: widget.item?.id ?? ProjectId.next(),
        uri: speech.uri,
        text: text,
        voice: voice.id,
        durationUs: speech.durationUs,
        startUs: _startUs,
        rate: rate,
        volume: _made?.volume ?? 1,
      );
      if (!mounted) return _discard(made);
      final before = _made;
      setState(() => _made = made);
      _editor.audition(_with(made), made.startUs);
      _discard(before);
    } on PlatformException catch (e) {
      if (mounted && _busy) setState(() => _error = MediaEngine.errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _stop() {
    setState(() => _busy = false);
    unawaited(_media.host.stopSpeaking());
  }

  void _set(Narration n) {
    setState(() => _made = n);
    _editor.tryOut(_with(n));
  }

  @override
  Widget build(BuildContext context) {
    final voices = _voices;
    final title = widget.item == null ? 'Narration' : 'Edit narration';
    final delete = widget.item == null
        ? null
        : OutlinedButton.icon(
            onPressed: () {
              _editor.apply(_with(null));
              widget.onClose();
            },
            icon: const Icon(Icons.delete_outline),
            label: const Text('Delete narration'),
          );
    if (voices == null) {
      return ToolPanel(
        title: title,
        onClose: widget.onClose,
        children: const [
          Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: CircularProgressIndicator(),
            ),
          ),
        ],
      );
    }
    if (voices.isEmpty) {
      return ToolPanel(
        title: title,
        hint:
            'This phone has no voices that work offline. Install one in the '
            'phone’s text-to-speech settings, then come back.',
        action: 'Done',
        onClose: widget.onClose,
        onApply: () {},
        children: [
          OutlinedButton(
            onPressed: _openSettings,
            child: const Text('Open voice settings'),
          ),
          OutlinedButton(onPressed: _load, child: const Text('Check again')),
          ?delete,
        ],
      );
    }
    final made = _made;
    final text = _text.text.trim();
    final current =
        made != null &&
        made.text == text &&
        made.voice == _voice?.id &&
        made.rate == _rate;
    final over = made == null ? 0 : made.endUs - _doc.durationUs;
    return ToolPanel(
      title: title,
      hint: 'Uses the voices on your phone. They work without the internet.',
      action: _busy
          ? 'Stop'
          : !current
          ? (made == null ? 'Generate' : 'Generate again')
          : widget.item == null
          ? 'Add to project'
          : 'Apply',
      closes: current && !_busy,
      unsaved:
          text != (widget.item?.text ?? '') || !identical(made, widget.item),
      onClose: widget.onClose,
      onApply: _busy
          ? _stop
          : !current
          ? (text.isEmpty ? null : _generate)
          : identical(made, widget.item)
          ? null
          : () {
              _editor.apply(_with(made));
              _applied = true;
            },
      children: [
        if (_busy)
          const LinearProgressIndicator(semanticsLabel: 'Making speech'),
        TextField(
          // Without a key, showing the progress would build it again and
          // bring the keyboard back.
          key: const ValueKey('text'),
          controller: _text,
          readOnly: _busy,
          autofocus: _made == null,
          minLines: 2,
          maxLines: 5,
          maxLength: kMaxNarrationLength,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'What should it say?'),
        ),
        if (_error case final error?)
          Text(
            error,
            style: context.text.bodySmall?.copyWith(color: context.fe.error),
          ),
        VoiceFields(
          voices: voices,
          voice: _voice!,
          rate: _rate,
          enabled: !_busy,
          onVoice: (v) => setState(() => _voice = v),
          onRate: (r) => setState(() => _rate = r),
        ),
        if (current && !_busy) ...[
          OutlinedButton.icon(
            onPressed: () => _editor.audition(_with(made), made.startUs),
            icon: const Icon(Icons.play_arrow),
            label: Text('Listen · ${timecode(made.durationUs, tenths: true)}'),
          ),
          if (over > 50000)
            Text(
              'The project ends ${timecode(over, tenths: true)} before the '
              'narration does, so the rest won’t be heard.',
              style: context.text.bodySmall,
            ),
          TimeField(
            label: 'Starts',
            valueUs: made.startUs,
            onChanged: (v) {
              _startUs = v.clamp(0, math.max(0, _doc.durationUs - 100000));
              _set(made.copyWith(startUs: _startUs));
            },
          ),
          LabeledSlider(
            label: 'Volume',
            value: made.volume,
            min: 0,
            max: 2,
            divisions: 40,
            format: (v) => v == 0 ? 'Muted' : '${(v * 100).round()}%',
            onChanged: (v) => _set(made.copyWith(volume: v)),
          ),
        ],
        ?delete,
      ],
    );
  }

  Future<void> _openSettings() async {
    try {
      await _media.host.openVoiceSettings();
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }
}
