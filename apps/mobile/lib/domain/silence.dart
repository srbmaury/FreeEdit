import 'timeline.dart';

/// Finds quiet sections, matching the web editor's rules: audio must stay below
/// the threshold for [minUs], [paddingUs] of quiet is kept on both sides, and
/// anything shorter than 0.1 s after padding is ignored.
List<Range> detectSilence(
  List<double> peaksDb, {
  required int windowUs,
  required int startUs,
  required int endUs,
  double thresholdDb = -35,
  int minUs = 500000,
  int paddingUs = 100000,
}) {
  final result = <Range>[];
  final first = (startUs / windowUs).floor().clamp(0, peaksDb.length);
  final last = (endUs / windowUs).ceil().clamp(0, peaksDb.length);
  int? quietFrom;

  void close(int window) {
    final from = quietFrom;
    if (from == null) return;
    quietFrom = null;
    final a = (from * windowUs).clamp(startUs, endUs);
    final b = (window * windowUs).clamp(startUs, endUs);
    if (b - a >= minUs && b - a - paddingUs * 2 >= 100000) {
      result.add((start: a + paddingUs, end: b - paddingUs));
    }
  }

  for (var i = first; i < last; i++) {
    if (peaksDb[i] < thresholdDb) {
      quietFrom ??= i;
    } else {
      close(i);
    }
  }
  close(last);
  return result;
}
