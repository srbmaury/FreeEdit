/// "01:24" or "1:02:03"; [tenths] gives "00:02.4".
String timecode(int us, {bool tenths = false}) {
  final t = us < 0 ? 0 : us ~/ 100000;
  final s = t ~/ 10;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600;
  final base = '${h > 0 ? '$h:' : ''}${two(s ~/ 60 % 60)}:${two(s % 60)}';
  return tenths ? '$base.${t % 10}' : base;
}

/// Parses "ss.s", "mm:ss.s" or "h:mm:ss.s". Returns null when invalid.
int? parseTimecode(String input) {
  final parts = input.trim().split(':');
  if (parts.isEmpty || parts.length > 3) return null;
  var seconds = 0.0;
  for (var i = 0; i < parts.length; i++) {
    final v = double.tryParse(parts[i]);
    if (v == null || !v.isFinite || v < 0) return null;
    if (i > 0 && v >= 60) return null;
    if (i < parts.length - 1 && v != v.roundToDouble()) return null;
    seconds = seconds * 60 + v;
  }
  return (seconds * 1000000).round();
}

String fileSize(int bytes) {
  if (bytes < 1000) return '$bytes B';
  const units = ['KB', 'MB', 'GB'];
  var v = bytes / 1000;
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

/// The file's name without its ending. Null when it is only a number, which
/// the photo picker often gives instead of the real name.
String? readableName(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final name = (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
  return RegExp(r'^\d*$').hasMatch(name) ? null : name;
}
