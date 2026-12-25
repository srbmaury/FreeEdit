import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/analytics.dart';
import '../../services/media/media_api.g.dart' show SpeechVoice;
import '../../services/media/media_engine.dart';
import '../editor/editor_controller.dart';
import '../projects/new_project.dart';
import '../tools/tool.dart';
import 'voices.dart';

/// Turns text into speech without a project, to save it or add it to a video.
class NarrationScreen extends ConsumerStatefulWidget {
  const NarrationScreen({super.key});

  @override
  ConsumerState<NarrationScreen> createState() => _NarrationScreenState();
}

class _NarrationScreenState extends ConsumerState<NarrationScreen>
    with WidgetsBindingObserver {
  late final MediaEngine _media = ref.read(mediaProvider);
  late final StreamSubscription<PreviewState> _states;
  final _text = TextEditingController();
  List<SpeechVoice>? _voices;
  SpeechVoice? _voice;
  double _rate = 1;

  /// The speech, which this screen deletes unless a project takes it.
  Narration? _made;
  String? _savedUri;
  String? _error;
  bool _busy = false;
  bool _saving = false;
  bool _player = false;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(() => setState(() {}));
    _states = _media.previewStates.listen((s) {
      if (_player && s.playing != _playing) {
        setState(() => _playing = s.playing);
      }
    });
    ref.read(analyticsProvider).log(AppEvent.toolUsed, {'tool': 'narration'});
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_states.cancel());
    if (_busy) unawaited(_media.host.stopSpeaking());
    _closePlayer();
    _discard(_made);
    _text.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _playing) {
      unawaited(_media.host.pause());
    }
  }

  void _discard(Narration? made) {
    if (made != null) unawaited(_media.host.releaseUris([made.uri]));
  }

  void _closePlayer() {
    if (_player) unawaited(_media.host.releasePreview());
    _player = false;
    _playing = false;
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
      _voice = voices.firstOrNull;
    });
  }

  Future<void> _generate() async {
    final voice = _voice!, text = _text.text.trim(), rate = _rate;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_player) unawaited(_media.host.pause());
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final speech = await _media.host.speak(text, voice.id, rate);
      final made = Narration(
        id: ProjectId.next(),
        uri: speech.uri,
        text: text,
        voice: voice.id,
        durationUs: speech.durationUs,
        startUs: 0,
        rate: rate,
      );
      if (!mounted) return _discard(made);
      _discard(_made);
      setState(() {
        _made = made;
        _savedUri = null;
      });
      await _listen();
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

  Future<void> _listen() async {
    final made = _made!;
    // The editor's player, with the speech as the only clip.
    final doc = const EditDoc().addMedia([
      MediaSource(
        id: made.id,
        uri: made.uri,
        name: 'Narration',
        durationUs: made.durationUs,
        width: 0,
        height: 0,
        hasVideo: false,
        hasAudio: true,
      ),
    ], ProjectId.next);
    try {
      if (!_player) {
        await _media.host.createPreview();
        if (!mounted) return unawaited(_media.host.releasePreview());
        _player = true;
      }
      await _media.host.setPreview(MediaEngine.plan(doc), 0);
      await _media.host.play();
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }

  Future<void> _save() async {
    final made = _made!;
    setState(() => _saving = true);
    try {
      final uri = await _media.host.saveSpeech(
        made.uri,
        '${narrationTitle(made.text)}.wav',
      );
      if (mounted) setState(() => _savedUri = uri);
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _share() async {
    try {
      await _media.host.share(_savedUri!, 'audio/wav');
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }

  void _addToVideo() {
    if (_player) unawaited(_media.host.pause());
    startProject(
      context,
      ref,
      tool: Tool.narration,
      narration: _made,
      onOpen: () {
        // The editor uses the player and the speech from here on.
        _closePlayer();
        _made = null;
      },
    );
  }

  Future<void> _openSettings() async {
    try {
      await _media.host.openVoiceSettings();
    } on PlatformException catch (e) {
      if (mounted) showMessage(context, MediaEngine.errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Narration')),
    body: SafeArea(
      child: switch (_voices) {
        null => const Center(child: CircularProgressIndicator()),
        [] => _noVoices(),
        final voices => _form(voices),
      },
    ),
  );

  Widget _noVoices() => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        const Text(
          'This phone has no voices that work offline. Install one in the '
          'phone’s text-to-speech settings, then come back.',
        ),
        OutlinedButton(
          onPressed: _openSettings,
          child: const Text('Open voice settings'),
        ),
        OutlinedButton(onPressed: _load, child: const Text('Check again')),
      ],
    ),
  );

  Widget _form(List<SpeechVoice> voices) {
    final made = _made;
    final text = _text.text.trim();
    final current =
        !_busy &&
        made != null &&
        made.text == text &&
        made.voice == _voice!.id &&
        made.rate == _rate;
    final small = context.text.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextField(
                controller: _text,
                readOnly: _busy,
                autofocus: true,
                minLines: 3,
                maxLines: 8,
                maxLength: kMaxNarrationLength,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'What should it say?',
                ),
              ),
              const SizedBox(height: 12),
              VoiceFields(
                voices: voices,
                voice: _voice!,
                rate: _rate,
                enabled: !_busy,
                onVoice: (v) => setState(() => _voice = v),
                onRate: (r) => setState(() => _rate = r),
              ),
              Text(
                'Uses the voices on your phone. They work without the '
                'internet.',
                style: small,
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              if (_busy)
                const LinearProgressIndicator(semanticsLabel: 'Making speech'),
              if (_error case final error?)
                Text(error, style: small?.copyWith(color: context.fe.error)),
              if (!current)
                FilledButton(
                  onPressed: _busy
                      ? _stop
                      : text.isEmpty
                      ? null
                      : _generate,
                  child: Text(
                    _busy
                        ? 'Stop'
                        : made == null
                        ? 'Generate'
                        : 'Generate again',
                  ),
                )
              else ...[
                OutlinedButton.icon(
                  onPressed: _playing ? _media.host.pause : _listen,
                  icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                  label: Text(
                    _playing
                        ? 'Pause'
                        : 'Listen · ${timecode(made.durationUs, tenths: true)}',
                  ),
                ),
                if (_savedUri == null)
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: const Icon(Icons.download),
                    label: const Text('Save as audio'),
                  )
                else ...[
                  Text(
                    defaultTargetPlatform == TargetPlatform.iOS
                        ? 'Saved to the Files app, under FreeEdit.'
                        : 'Saved to Music/FreeEdit.',
                    style: small,
                  ),
                  FilledButton.icon(
                    onPressed: _share,
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('Share audio'),
                  ),
                ],
                OutlinedButton.icon(
                  onPressed: _saving ? null : _addToVideo,
                  icon: const Icon(Icons.movie_outlined),
                  label: const Text('Add to a video'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
