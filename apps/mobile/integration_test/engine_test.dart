// Exercises the real Android engine. Run with tool/device_tests.sh.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freeedit/domain/project.dart';
import 'package:freeedit/domain/silence.dart';
import 'package:freeedit/domain/timeline.dart';
import 'package:freeedit/services/media/media_api.g.dart';
import 'package:freeedit/services/media/media_engine.dart';
import 'package:integration_test/integration_test.dart';

const s = 1000000;
final _samples = Directory('${Directory.systemTemp.path}/samples');
String file(String name) => 'file://${_samples.path}/$name';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Android's media service can't read files owned by the shell.
  setUpAll(() {
    _samples.createSync(recursive: true);
    for (final f in Directory('/data/local/tmp/freeedit').listSync()) {
      (f as File).copySync('${_samples.path}/${f.uri.pathSegments.last}');
    }
  });
  final host = MediaHost();
  final engine = MediaEngine(host);
  var n = 0;
  String id() => 'x${n++}';

  Future<EditDoc> open(List<String> names) async {
    final sources = <MediaSource>[];
    for (final name in names) {
      final p = await host.probe(file(name));
      sources.add(
        MediaSource(
          id: id(),
          uri: file(name),
          name: name,
          durationUs: p.durationUs,
          width: p.width,
          height: p.height,
          hasVideo: p.hasVideo,
          hasAudio: p.hasAudio,
          sizeBytes: p.sizeBytes,
        ),
      );
    }
    return const EditDoc().addMedia(sources, id);
  }

  Future<ExportEvent> export(
    EditDoc doc, {
    bool audioOnly = false,
    int shortSide = 360,
    int bitrate = 1500000,
    void Function(ExportEvent)? onEvent,
  }) async {
    final job = 'test-${id()}';
    final done = Completer<ExportEvent>();
    final sub = engine.exportEvents.where((e) => e.jobId == job).listen((e) {
      onEvent?.call(e);
      if (e.phase.index >= ExportPhase.done.index && !done.isCompleted) {
        done.complete(e);
      }
    });
    await host.startExport(
      ExportRequest(
        jobId: job,
        projectId: 'p',
        title: 'Test',
        plan: MediaEngine.plan(doc, shortSide: shortSide),
        fileName: 'freeedit-$job.${audioOnly ? 'm4a' : 'mp4'}',
        audioOnly: audioOnly,
        maxFps: 30,
        videoBitrate: bitrate,
        expectedDurationUs: doc.durationUs,
      ),
    );
    final result = await done.future.timeout(const Duration(seconds: 90));
    await sub.cancel();
    return result;
  }

  void expectDone(ExportEvent e, EditDoc doc, {int? width, int? height}) {
    expect(e.phase, ExportPhase.done, reason: '${e.errorCode}: ${e.message}');
    expect(e.durationUs, closeTo(doc.durationUs, 150000));
    if (width != null) expect((e.width, e.height), (width, height));
  }

  testWidgets('probes rotation, missing sound and broken files', (_) async {
    final portrait = await host.probe(file('portrait.mp4'));
    expect((portrait.width, portrait.height), (360, 640));
    expect((await host.probe(file('silent.mp4'))).hasAudio, false);
    expect((await host.probe(file('voice.m4a'))).hasVideo, false);
    await expectLater(
      host.probe(file('broken.mp4')),
      throwsA(isA<PlatformException>()),
    );
    expect(await host.canRead(file('nope.mp4')), false);
  });

  testWidgets('finds the quiet section', (_) async {
    final db = await host.loudness(file('talk.mp4'), kLoudnessWindowUs);
    final quiet = detectSilence(
      db,
      windowUs: kLoudnessWindowUs,
      startUs: 0,
      endUs: 8 * s,
    );
    expect(quiet, hasLength(1));
    expect(quiet.single.start, closeTo(3.1 * s, 80000));
    expect(quiet.single.end, closeTo(4.9 * s, 80000));
  });

  testWidgets('makes thumbnails', (_) async {
    final paths = await host.thumbnails(file('talk.mp4'), [0, 4 * s], 96);
    expect(paths.where((p) => p.isNotEmpty), hasLength(2));
  });

  testWidgets('exports a trim', (_) async {
    final doc = (await open(['talk.mp4'])).trim(0, 1 * s, 3500000);
    expectDone(await export(doc), doc, width: 640, height: 360);
  });

  testWidgets('exports speed, crop, filter, volume and text', (_) async {
    var doc = (await open([
      'talk.mp4',
    ])).updateClip(0, (c) => c.copyWith(speed: 2, volume: .5, look: Look.warm));
    doc = doc.copyWith(
      ratio: CanvasRatio.vertical,
      fit: FitMode.fill,
      texts: [
        TextItem(id: 't', text: 'Hello नमस्ते', startUs: 0, endUs: 2 * s),
      ],
    );
    expectDone(await export(doc), doc, width: 360, height: 640);
  });

  testWidgets('slow motion keeps its length', (_) async {
    final doc = (await open(['talk.mp4']))
        .trim(0, 0, 2 * s)
        .updateClip(0, (c) => c.copyWith(speed: .5));
    expectDone(await export(doc), doc);
  });

  testWidgets('joins landscape, portrait and silent clips', (_) async {
    final doc = await open(['talk.mp4', 'portrait.mp4', 'silent.mp4']);
    expectDone(await export(doc), doc, width: 640, height: 360);
  });

  testWidgets('removes quiet sections', (_) async {
    final doc = (await open(['talk.mp4']))
        .removeFromClip(0, [(start: 3100000, end: 4900000)]);
    final e = await export(doc);
    expectDone(e, doc);
    final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
    final left = detectSilence(
      db,
      windowUs: kLoudnessWindowUs,
      startUs: 0,
      endUs: doc.durationUs,
    );
    expect(left, isEmpty);
  });

  testWidgets('removes background noise without changing the length', (
    _,
  ) async {
    final doc = await open(['noise.mp4']);
    Future<double> level(NoiseRemoval noise, {double speed = 1}) async {
      final edit = doc.updateClip(
        0,
        (c) => c.copyWith(noise: noise, speed: speed),
      );
      final e = await export(edit);
      expectDone(e, edit);
      final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
      // Skip the first second, while the model learns the noise.
      final rest = db.skip(50).toList();
      return rest.reduce((a, b) => a + b) / rest.length;
    }

    final before = await level(NoiseRemoval.off);
    expect(await level(NoiseRemoval.gentle), closeTo(before - 10, 3));
    expect(await level(NoiseRemoval.strongest), lessThan(before - 20));
    expect(await level(NoiseRemoval.natural, speed: 2), lessThan(before - 10));
  });

  /// Red and blue (0..255) in the middle of the keyframe nearest [timeUs].
  Future<({int red, int blue})> colour(String uri, int timeUs) async {
    final path = (await host.thumbnails(uri, [timeUs], 96)).single;
    final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    final at = (image.height ~/ 2 * image.width + image.width ~/ 2) * 4;
    return (red: data.getUint8(at), blue: data.getUint8(at + 2));
  }

  EditDoc fade(EditDoc doc, int index, int us) =>
      doc.updateClip(index, (c) => c.copyWith(fadeUs: us));

  Future<List<PreviewState>> playToEnd(EditDoc doc, List<int> seeks) async {
    await host.createPreview();
    final states = <PreviewState>[];
    final sub = engine.previewStates.listen(states.add);
    await host.setPreview(MediaEngine.plan(doc), 0);
    for (final at in seeks) {
      await host.seek(at);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    await host.play();
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (!states.any((p) => p.ended || p.error != null) &&
        DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // Playing again starts over.
    final played = states.length;
    await host.play();
    await Future<void>.delayed(const Duration(seconds: 1));
    final again = states.skip(played).toList();
    await sub.cancel();
    await host.releasePreview();
    expect(states.map((p) => p.error).nonNulls, isEmpty);
    expect(states.any((p) => p.ended), true);
    expect(states[played - 1].positionUs, closeTo(doc.durationUs, 150000));
    expect(again.any((p) => p.playing && p.positionUs < 1 * s), true);
    return states;
  }

  testWidgets('crossfades picture and sound', (_) async {
    final doc = fade(await open(['red.mp4', 'blue.mp4']), 1, 2 * s);
    expect(doc.durationUs, 6 * s);
    final e = await export(doc);
    expectDone(e, doc, width: 640, height: 360);
    final colours = [
      for (final t in [1, 3, 5]) await colour(e.outputUri!, t * s),
    ];
    final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
    double level(double t) => db[(t * s) ~/ kLoudnessWindowUs];
    expect(colours.first.red, greaterThan(200));
    expect(colours.first.blue, lessThan(40));
    expect(colours[1].red, closeTo(127, 25));
    expect(colours[1].blue, closeTo(127, 25));
    expect(colours.last.blue, greaterThan(200));
    expect(colours.last.red, lessThan(40));
    // The first clip's tone fades to nothing over the second, silent one.
    expect(level(3), closeTo(level(1) - 6, 1));
    expect(level(3.5), closeTo(level(1) - 12, 1.5));
    expect(level(5), lessThan(-60));
  });

  testWidgets('crossfades clips of every kind', (_) async {
    var doc = await open(['red.mp4', 'silent.mp4', 'portrait.mp4', 'blue.mp4']);
    doc = doc.updateClip(2, (c) => c.copyWith(speed: 2, volume: .5));
    // A cut in the middle, and a fast clip that fades at both ends.
    doc = fade(fade(doc, 1, 1 * s), 3, 700000);
    doc = doc.copyWith(
      texts: [TextItem(id: 't', text: 'Hi', startUs: 3 * s, endUs: 5 * s)],
    );
    expectDone(await export(doc), doc, width: 640, height: 360);
    expectDone(await export(doc, audioOnly: true), doc);
  });

  testWidgets('crossfades recordings that are only sound', (_) async {
    final doc = fade(await open(['voice.m4a', 'voice.m4a']), 1, 1 * s);
    expectDone(await export(doc, audioOnly: true), doc);
  });

  testWidgets('speaks and mixes narration', (_) async {
    final voices = await host.voices();
    expect(voices, isNotEmpty, reason: 'No offline voice on this device');
    expect(voices.map((v) => v.id).toSet(), hasLength(voices.length));
    debugPrint(
      'voices: ${voices.length}, first ${voices.first.id} '
      '${voices.first.languageName}',
    );
    const text = 'This is a test of narration on the phone.';
    final slow = await host.speak(text, voices.first.id, .75);
    final speech = await host.speak(text, voices.first.id, 1);
    expect(speech.durationUs, inInclusiveRange(1 * s, 6 * s));
    expect(slow.durationUs, greaterThan(speech.durationUs * 1.1));
    Narration at(int us, {double volume = 1}) => Narration(
      id: '$us',
      uri: speech.uri,
      text: text,
      voice: voices.first.id,
      durationUs: speech.durationUs,
      startUs: us,
      volume: volume,
    );

    Future<double Function(double, double)> loudness(
      EditDoc doc, {
      bool audioOnly = false,
    }) async {
      final e = await export(doc, audioOnly: audioOnly);
      expectDone(e, doc);
      final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
      return (from, to) => db
          .sublist((from * 50).round(), (to * 50).round())
          .reduce((a, b) => a > b ? a : b);
    }

    // On a video without sound, only the narration is heard.
    final silent = await open(['silent.mp4', 'silent.mp4']);
    final one = await loudness(silent.copyWith(narrations: [at(2 * s)]));
    expect(one(0, 1.9), lessThan(-60));
    expect(one(2, 4), greaterThan(-30));
    // Overlapping, quieter, and cut off by the end.
    final two = await loudness(
      silent.copyWith(
        narrations: [at(2 * s), at(3 * s, volume: .5), at(5 * s)],
      ),
    );
    expect(two(5, 5.9), greaterThan(-30));
    // It is added to the original sound, and to sound-only exports.
    final talk = await open(['talk.mp4']);
    final mixed = await loudness(
      talk.copyWith(narrations: [at(3100000)]),
      audioOnly: true,
    );
    expect(mixed(3.2, 4.8), greaterThan(-30));

    await playToEnd(silent.copyWith(narrations: [at(2 * s)]), [
      5 * s,
      1 * s,
      4 * s,
    ]);
    await host.releaseUris([speech.uri, slow.uri]);
    expect(await host.canRead(speech.uri), false);
    await expectLater(
      host.speak(text, 'no such voice', 1),
      throwsA(isA<PlatformException>()),
    );
  });

  testWidgets('saves only the sound', (_) async {
    final doc = await open(['talk.mp4']);
    expectDone(await export(doc, audioOnly: true), doc);
    final voice = await open(['voice.m4a']);
    expectDone(await export(voice, audioOnly: true), voice);
  });

  testWidgets('cancels, then exports again', (_) async {
    final doc = await open(['talk.mp4']);
    var cancelled = false;
    final e = await export(
      doc,
      onEvent: (e) {
        if (!cancelled && e.phase == ExportPhase.encoding) {
          cancelled = true;
          unawaited(host.cancelExport(e.jobId));
        }
      },
    );
    expect(e.phase, ExportPhase.cancelled);
    expectDone(await export(doc), doc);
  });

  testWidgets('remembers a finished export until it is cleared', (_) async {
    final doc = await open(['silent.mp4']);
    final e = await export(doc);
    final status = await host.exportStatus();
    expect(status!.projectId, 'p');
    expect(status.event.outputUri, e.outputUri);
    await host.clearExport();
    expect(await host.exportStatus(), null);
  });

  testWidgets('explains a missing file', (_) async {
    final doc = await open(['talk.mp4']);
    final lost = doc.copyWith(
      sources: [doc.sources.single.withUri(file('gone.mp4'))],
    );
    final e = await export(lost);
    expect(e.phase, ExportPhase.failed);
    expect(e.errorCode, 'missing');
  });

  testWidgets('previews, seeks and plays to the end', (_) async {
    final doc = (await open(['talk.mp4', 'portrait.mp4']))
        .updateAllClips((c) => c.copyWith(noise: NoiseRemoval.natural));
    await playToEnd(doc, [doc.durationUs - 1500000]);
  });

  testWidgets('previews through a crossfade', (_) async {
    final doc = fade(await open(['red.mp4', 'silent.mp4']), 1, 1 * s);
    final states = await playToEnd(doc, [
      3500000,
      1 * s,
      2500000,
      3500000,
      1 * s,
      2500000,
    ]);
    // It fades from the first clip to the second between 3 and 4 seconds.
    for (final p in states) {
      final expected = p.positionUs < 3 * s || p.positionUs >= 4 * s
          ? 0.0
          : 1 - (p.positionUs - 3 * s) / s;
      expect(p.fade, closeTo(expected, .02), reason: '${p.positionUs}');
    }
  });
}
