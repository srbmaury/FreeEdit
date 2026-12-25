import 'package:flutter/material.dart';

import '../../design/widgets.dart';
import '../../services/media/media_api.g.dart' show SpeechVoice;

const int kMaxNarrationLength = 1000;

/// For voices that the phone only knows by a code.
const _names = [
  'Robin', 'Kiran', 'Sage', 'River', 'Noor', 'Quinn', 'Wren', 'Ellis', //
  'Rowan', 'Sky', 'Jules', 'Ari', 'Ash', 'Remy', 'Kai', 'Jude',
];

/// A name for each voice, different within its language. It depends on the
/// voices' ids and not on their order, which changes with the phone's settings.
Map<String, String> voiceNames(List<SpeechVoice> voices) {
  final names = <String, String>{};
  for (final language in {for (final v in voices) v.language}) {
    final used = <String>{};
    final same = [
      for (final v in voices)
        if (v.language == language) v,
    ]..sort((a, b) => a.id.compareTo(b.id));
    for (final (i, v) in same.indexed) {
      final base = v.name ?? _names[i % _names.length];
      var name = base;
      for (var n = 2; !used.add(name); n++) {
        name = '$base $n';
      }
      names[v.id] = name;
    }
  }
  return names;
}

/// A file name from the first sentence, so saved files can be told apart.
String narrationTitle(String text) {
  final sentences = text.trim().split(RegExp(r'[.!?।]+(?=\s)|\n'));
  // "Hi. Today we cook" would say little as "Hi".
  final first = sentences.first.trim().contains(RegExp(r'\s'))
      ? sentences.first
      : text;
  final words = first
      .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), ' ')
      .trim()
      .split(RegExp(r'\s+'));
  var title = '';
  for (final word in words.take(8)) {
    if (title.isNotEmpty && title.length + word.length >= 40) break;
    title = '$title $word'.trim();
  }
  title = title.characters
      .take(40)
      .string
      .replaceAll(RegExp(r'^[.\s]+|[.,;!।\s]+$'), '');
  return title.isEmpty ? 'Narration' : title;
}

/// Language, voice and speed.
class VoiceFields extends StatelessWidget {
  const VoiceFields({
    super.key,
    required this.voices,
    required this.voice,
    required this.rate,
    required this.enabled,
    required this.onVoice,
    required this.onRate,
  });
  final List<SpeechVoice> voices;
  final SpeechVoice voice;
  final double rate;
  final bool enabled;
  final ValueChanged<SpeechVoice> onVoice;
  final ValueChanged<double> onRate;

  @override
  Widget build(BuildContext context) {
    final languages = {for (final v in voices) v.language: v.languageName};
    final names = voiceNames(voices);
    final same = [
      for (final v in voices)
        if (v.language == voice.language) v,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (languages.length > 1)
          DropdownButtonFormField<String>(
            initialValue: voice.language,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Language'),
            items: [
              for (final MapEntry(:key, :value) in languages.entries)
                DropdownMenuItem(value: key, child: Text(value)),
            ],
            onChanged: enabled
                ? (l) => onVoice(voices.firstWhere((v) => v.language == l))
                : null,
          ),
        if (same.length > 1)
          ChoiceRow(
            label: 'Voice',
            options: {for (final v in same) v.id: names[v.id]!},
            value: voice.id,
            onChanged: (id) {
              if (enabled) onVoice(same.firstWhere((v) => v.id == id));
            },
          ),
        LabeledSlider(
          label: 'Speaking speed',
          value: rate,
          min: .75,
          max: 1.25,
          divisions: 10,
          format: (v) => '${v.toStringAsFixed(2)}×',
          onChanged: (v) {
            if (enabled) onRate((v * 20).round() / 20);
          },
        ),
      ],
    );
  }
}
