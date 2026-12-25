typedef Cue = ({int startUs, int endUs, String text});

final _timing = RegExp(
  r'(?:(\d{1,3}):)?(\d{1,2}):(\d{2})[,.](\d{1,3})\s*-->\s*'
  r'(?:(\d{1,3}):)?(\d{1,2}):(\d{2})[,.](\d{1,3})',
);

/// Reads SubRip captions. Throws [FormatException] if no usable cue is found.
List<Cue> parseSrt(String input) {
  final text = input
      .replaceFirst('\uFEFF', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final cues = <Cue>[];
  for (final block in text.split(RegExp(r'\n[ \t]*\n'))) {
    final lines = block.split('\n');
    final at = lines.indexWhere(_timing.hasMatch);
    if (at < 0) continue;
    final m = _timing.firstMatch(lines[at])!;
    final start = _us(m, 1);
    final end = _us(m, 5);
    final body = lines
        .skip(at + 1)
        .join('\n')
        .replaceAll(RegExp(r'<[^>]*>|\{\\[^}]*\}'), '')
        .trim();
    if (end > start && body.isNotEmpty) {
      cues.add((startUs: start, endUs: end, text: body));
    }
  }
  if (cues.isEmpty) {
    throw const FormatException('No captions were found in this file.');
  }
  return cues..sort((a, b) => a.startUs.compareTo(b.startUs));
}

int _us(RegExpMatch m, int g) =>
    ((int.parse(m[g] ?? '0') * 3600 +
                int.parse(m[g + 1]!) * 60 +
                int.parse(m[g + 2]!)) *
            1000 +
        int.parse(m[g + 3]!.padRight(3, '0'))) *
    1000;
