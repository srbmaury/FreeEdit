// Exercises the real engine. Run with tool/device_tests.sh, or
// tool/ios_tests.sh on an iPhone simulator.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show decodeImageFromList;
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

Future<ExportStatus> _running(MediaHost host) async {
  while (true) {
    final status = await host.exportStatus();
    if (status != null) return status;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Android's media service can't read files owned by the shell.
  setUpAll(() {
    _samples.createSync(recursive: true);
    for (final f in Directory(
      const String.fromEnvironment(
        'SAMPLES',
        defaultValue: '/data/local/tmp/freeedit',
      ),
    ).listSync()) {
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
    bool wav = false,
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
        fileName:
            'freeedit-$job.${wav
                ? 'wav'
                : audioOnly
                ? 'm4a'
                : 'mp4'}',
        audioOnly: audioOnly,
        wav: wav,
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

  testWidgets('makes a picture sharp enough to fill a page', (_) async {
    final path = (await host.thumbnails(file('talk.mp4'), [0], 1280)).single;
    final image = await decodeImageFromList(File(path).readAsBytesSync());
    expect(image.height, greaterThanOrEqualTo(360));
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

  testWidgets('fades the sound and evens out speech', (_) async {
    final doc = await open(['voice.m4a']);
    Future<List<double>> levels(EditDoc edit) async {
      final e = await export(edit, audioOnly: true);
      expectDone(e, edit);
      return host.loudness(e.outputUri!, kLoudnessWindowUs);
    }

    double at(List<double> db, int us) => db[us ~/ kLoudnessWindowUs];
    final plain = await levels(doc);
    // The fades go on through a cut, and through speech at another speed.
    final faded = await levels(
      doc
          .splitAt(1 * s)
          .updateClip(1, (c) => c.copyWith(speed: 2))
          .copyWith(fadeInUs: 1500000, fadeOutUs: 1000000),
    );
    final normal = at(plain, 2 * s);
    expect(at(faded, 750000), closeTo(normal - 6, 1.5));
    expect(at(faded, 1250000), closeTo(normal - 1.6, 1.5));
    expect(at(faded, 1700000), closeTo(normal, 1.5));
    expect(at(faded, 2500000), closeTo(normal - 6, 1.5));

    // Quiet and loud speech end up closer together, and nothing clips.
    Future<double> level(double volume) async {
      final quiet = await export(
        doc.updateClip(0, (c) => c.copyWith(volume: volume)),
        audioOnly: true,
      );
      final p = await host.probe(quiet.outputUri!);
      final source = MediaSource(
        id: id(),
        uri: quiet.outputUri!,
        name: 'level',
        durationUs: p.durationUs,
        width: 0,
        height: 0,
        hasVideo: false,
        hasAudio: true,
        sizeBytes: p.sizeBytes,
      );
      return at(
        await levels(
          const EditDoc().addMedia([source], id).copyWith(levelSpeech: true),
        ),
        2 * s,
      );
    }

    // The sample has peaks at -18 dB.
    final quiet = await level(.5), loud = await level(2);
    expect(quiet, closeTo(normal - 6 + 6, 1.5));
    expect(loud - quiet, closeTo(8, 1.5));
  });

  final stills = <(String, int), String>{};

  /// A picture of exactly the frame at [timeUs]. Phones make thumbnails from a
  /// keyframe near the time, sometimes a second off, so the frame is first made
  /// the start of a new clip.
  Future<String> still(String exported, int timeUs, int height) async {
    final clip = stills[(exported, timeUs)] ??= await () async {
      var uri = exported;
      const own = 'freeedit://exports/';
      if (uri.startsWith(own)) {
        // An iPhone keeps only the last export.
        final copy = File('${_samples.path}/${uri.hashCode}.mp4');
        if (!copy.existsSync()) {
          final path = Uri.decodeComponent(uri.substring(own.length));
          final app = Directory.systemTemp.parent.path;
          File('$app/Library/Caches/exports/$path').copySync(copy.path);
        }
        uri = 'file://${copy.path}';
      }
      final p = await host.probe(uri);
      final source = MediaSource(
        id: id(),
        uri: uri,
        name: 'still',
        durationUs: p.durationUs,
        width: p.width,
        height: p.height,
        hasVideo: p.hasVideo,
        hasAudio: p.hasAudio,
        sizeBytes: p.sizeBytes,
      );
      final doc = const EditDoc()
          .addMedia([source], id)
          .trim(0, timeUs, timeUs + 300000);
      final e = await export(doc, bitrate: 6000000);
      expectDone(e, doc);
      return e.outputUri!;
    }();
    return (await host.thumbnails(clip, [0], height)).single;
  }

  /// Red and blue (0..255) in the middle of the frame at [timeUs].
  Future<({int red, int blue})> colour(String uri, int timeUs) async {
    final path = await still(uri, timeUs, 96);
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
    final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
    double level(double t) => db[(t * s) ~/ kLoudnessWindowUs];
    final colours = [
      for (final t in [1, 3, 5]) await colour(e.outputUri!, t * s),
    ];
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
    final e = await export(doc, audioOnly: true);
    expectDone(e, doc);
    // Nothing but the sound, at no more than 200 kbps, and its index.
    final size = (await host.probe(e.outputUri!)).sizeBytes;
    expect(size, lessThan(25000 * doc.durationUs / s + 30000));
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
    for (var i = 0; i < 2; i++) {
      // The second one must not replace the first.
      final copy = await host.saveSpeech(
        speech.uri,
        'freeedit-test-speech.wav',
      );
      final saved = await host.probe(copy);
      expect(saved.name, startsWith('freeedit-test-speech'));
      expect(saved.name, endsWith('.wav'));
      expect(saved.durationUs, closeTo(speech.durationUs, 50000));
    }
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

  Future<({int width, int height, ByteData data})> picture(
    String uri,
    int timeUs,
  ) async {
    final path = await still(uri, timeUs, 180);
    final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
    final image = (await codec.getNextFrame()).image;
    return (
      width: image.width,
      height: image.height,
      data: (await image.toByteData())!,
    );
  }

  /// Red, green and blue at a place given in fractions of the picture.
  Future<(int, int, int)> rgb(
    String uri,
    int timeUs,
    double x,
    double y,
  ) async {
    final p = await picture(uri, timeUs);
    final at = ((y * p.height).floor() * p.width + (x * p.width).floor()) * 4;
    return (
      p.data.getUint8(at),
      p.data.getUint8(at + 1),
      p.data.getUint8(at + 2),
    );
  }

  /// How sharply neighbouring pixels differ inside or outside the middle half.
  Future<double> detail(String uri, int timeUs, {required bool inside}) async {
    final p = await picture(uri, timeUs);
    var total = 0, count = 0;
    for (var y = 4; y < p.height - 4; y++) {
      for (var x = 4; x < p.width - 4; x++) {
        final fx = x / p.width, fy = y / p.height;
        final within = fx > .28 && fx < .72 && fy > .28 && fy < .72;
        final out = fx < .22 || fx > .78 || fy < .22 || fy > .78;
        if (inside ? !within : !out) continue;
        final at = (y * p.width + x) * 4;
        for (var c = 0; c < 3; c++) {
          final step = p.data.getUint8(at + c) - p.data.getUint8(at + 4 + c);
          total += step * step;
          count++;
        }
      }
    }
    return total / count;
  }

  Mark mark(
    MarkKind kind, {
    int from = 0,
    required int to,
    double x = .5,
    double y = .5,
    double w = .5,
    double h = .5,
    bool left = false,
  }) => Mark(
    id: id(),
    kind: kind,
    startUs: from,
    endUs: to,
    x: x,
    y: y,
    w: w,
    h: h,
    color: 0xFFFFFFFF,
    left: left,
  );

  testWidgets('hides areas, also through a crossfade', (_) async {
    final doc = fade(await open(['red.mp4', 'blue.mp4']), 1, 2 * s);
    final edit = doc.copyWith(
      marks: [
        mark(MarkKind.black, to: 6 * s, x: .25, y: .25, w: .2, h: .2),
        mark(MarkKind.black, from: 2 * s, to: 4 * s, x: .75, w: .2, h: .2),
      ],
    );
    final e = await export(edit);
    expectDone(e, edit, width: 640, height: 360);
    for (final t in [0, 1, 3, 5]) {
      final (r, g, b) = await rgb(e.outputUri!, t * s, .25, .25);
      expect(r + g + b, lessThan(40), reason: '$t s');
      final (r2, g2, b2) = await rgb(e.outputUri!, t * s, .75, .5);
      expect(r2 + g2 + b2 < 40, t == 3, reason: '$t s');
      final (r3, _, b3) = await rgb(e.outputUri!, t * s, .5, .8);
      expect(r3 + b3, greaterThan(190), reason: '$t s');
    }
    await playToEnd(edit, [3 * s, 1 * s]);
  });

  testWidgets('blur and pixels remove detail only where asked', (_) async {
    final doc = await open(['talk.mp4']);
    final plain = await export(doc, bitrate: 6000000);
    final was = await detail(plain.outputUri!, 2 * s, inside: true);
    final around = await detail(plain.outputUri!, 2 * s, inside: false);
    for (final kind in [MarkKind.blur, MarkKind.pixels]) {
      final edit = doc.copyWith(marks: [mark(kind, to: 8 * s)]);
      final e = await export(edit, bitrate: 6000000);
      expectDone(e, edit, width: 640, height: 360);
      expect(
        await detail(e.outputUri!, 2 * s, inside: true),
        lessThan(was * .6),
        reason: kind.name,
      );
      expect(
        await detail(e.outputUri!, 2 * s, inside: false),
        closeTo(around, around * .1),
        reason: kind.name,
      );
    }
  });

  testWidgets('draws shapes', (_) async {
    final doc = await open(['blue.mp4']);
    Future<String> draw(Mark m) async {
      final e = await export(doc.copyWith(marks: [m]));
      expectDone(e, doc, width: 640, height: 360);
      return e.outputUri!;
    }

    // White lines on blue: red shows where they are.
    Future<int> red(String uri, double x, double y) async =>
        (await rgb(uri, 1 * s, x, y)).$1;
    final box = await draw(mark(MarkKind.box, to: 4 * s));
    expect(await red(box, .25, .5), greaterThan(120));
    expect(await red(box, .5, .5), lessThan(40));
    final arrow = await draw(mark(MarkKind.arrow, to: 4 * s, left: true));
    expect(await red(arrow, .4, .4), greaterThan(120));
    expect(await red(arrow, .6, .4), lessThan(40));
    final glow = await draw(mark(MarkKind.highlight, to: 4 * s));
    expect(await red(glow, .5, .5), closeTo(90, 30));
    expect(await red(glow, .1, .1), lessThan(40));
    final spot = await draw(mark(MarkKind.spotlight, to: 4 * s));
    final (_, _, middle) = await rgb(spot, 1 * s, .5, .5);
    final (_, _, edge) = await rgb(spot, 1 * s, .05, .05);
    expect(middle, greaterThan(200));
    expect(edge, closeTo(middle * .45, 30));
    final late = await draw(mark(MarkKind.box, from: 2 * s, to: 4 * s));
    expect(await red(late, .25, .5), lessThan(40));
  });

  testWidgets('crops, and zooms without uncovering hidden areas', (_) async {
    final doc = await open(['blue.mp4']);
    // Covers the top left quarter.
    final hidden = doc.copyWith(
      marks: [
        Mark(
          id: 'm',
          kind: MarkKind.black,
          startUs: 0,
          endUs: 4 * s,
          x: .25,
          y: .25,
          w: .5,
          h: .5,
        ),
      ],
    );
    Future<int> blue(String uri, int at, double x, double y) async =>
        (await rgb(uri, at, x, y)).$3;
    // The right half of the picture has the covered part only on its left.
    final cropped = hidden.withCrop(const Crop(.25, 0, .75, 1));
    final a = await export(cropped);
    expectDone(a, cropped);
    expect(await blue(a.outputUri!, 1 * s, .15, .2), lessThan(40));
    expect(await blue(a.outputUri!, 1 * s, .6, .2), greaterThan(200));

    final zoomed = hidden.copyWith(
      zooms: [
        const Zoom(
          id: 'z',
          startUs: 1 * s,
          endUs: 3 * s,
        ).copyWith(scale: 2, x: .25, y: .25),
      ],
    );
    final b = await export(zoomed);
    expectDone(b, zoomed);
    // Before the zoom a corner is covered, during it everything is.
    expect(await blue(b.outputUri!, 300000, .8, .8), greaterThan(200));
    expect(await blue(b.outputUri!, 2 * s, .8, .8), lessThan(40));
    expect(await blue(b.outputUri!, 2 * s, .1, .1), lessThan(40));
    expect(await blue(b.outputUri!, 3700000, .8, .8), greaterThan(200));
  });

  testWidgets('draws pictures, callouts, icons and lines that move', (_) async {
    // The left half is red and the right half is see-through.
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(
      const ui.Rect.fromLTWH(0, 0, 50, 100),
      ui.Paint()..color = const ui.Color(0xFFFF0000),
    );
    final image = await recorder.endRecording().toImage(100, 100);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final logo = File('${_samples.path}/logo.png')
      ..writeAsBytesSync(png!.buffer.asUint8List());
    final doc = await open(['blue.mp4']);
    Mark mark(MarkKind kind, double x, double y) => Mark(
      id: id(),
      kind: kind,
      startUs: 0,
      endUs: 4 * s,
      x: x,
      y: y,
      w: .2,
      h: .3,
      color: 0xFFFF0000,
    );
    Future<String> made(List<Mark> marks) async {
      final edit = doc.copyWith(marks: marks);
      final e = await export(edit);
      expectDone(e, edit);
      return e.outputUri!;
    }

    Future<int> red(String uri, int at, double x, double y) async =>
        (await rgb(uri, at, x, y)).$1;
    final still = await made([
      mark(MarkKind.image, .2, .25).copyWith(uri: 'file://${logo.path}'),
      mark(MarkKind.callout, .5, .25).copyWith(text: ' '),
      mark(MarkKind.icon, .8, .25),
      mark(MarkKind.click, .2, .75),
      mark(MarkKind.drawing, .5, .75).copyWith(
        strokes: const [
          Stroke([0, .5, 1, .5], .2, 0xFFFF0000),
        ],
      ),
    ]);
    expect(await red(still, 1 * s, .16, .25), greaterThan(200));
    expect(await red(still, 1 * s, .24, .25), lessThan(40));
    expect(await red(still, 1 * s, .5, .22), greaterThan(200));
    expect(await red(still, 1 * s, .8, .13), greaterThan(200));
    expect(await red(still, 1 * s, .2, .75), greaterThan(200));
    expect(await red(still, 1 * s, .22, .8), inInclusiveRange(20, 90));
    expect(await red(still, 1 * s, .5, .75), greaterThan(200));
    expect(await red(still, 1 * s, .5, .85), lessThan(40));

    final moving = await made([
      mark(
        MarkKind.callout,
        .2,
        .3,
      ).copyWith(text: ' ', motion: MarkMotion.move, moveX: .6, moveY: .4),
      mark(
        MarkKind.callout,
        .8,
        .2,
      ).copyWith(text: ' ', motion: MarkMotion.fade, startUs: 1 * s),
    ]);
    expect(await red(moving, 0, .2, .28), greaterThan(200));
    expect(await red(moving, 2 * s, .5, .48), greaterThan(200));
    expect(await red(moving, 2 * s, .2, .28), lessThan(40));
    expect(await red(moving, 1 * s + 166667, .8, .18), closeTo(122, 45));
    expect(await red(moving, 2 * s, .8, .18), greaterThan(200));

    // Two clips that blend show a moving shape in one place.
    final both = fade(await open(['blue.mp4', 'blue.mp4']), 1, 1 * s);
    final edit = both.copyWith(
      marks: [
        mark(MarkKind.callout, .2, .3).copyWith(
          text: ' ',
          motion: MarkMotion.move,
          moveX: .6,
          endUs: both.durationUs,
        ),
      ],
    );
    final e = await export(edit);
    expectDone(e, edit);
    await playToEnd(edit, [3 * s + 200000]);
  });

  testWidgets('puts the picture on a backdrop', (_) async {
    final doc = (await open(['blue.mp4'])).copyWith(
      backdrop: () => const Backdrop(
        ratio: CanvasRatio.square,
        padding: .1,
        radius: .25,
        shadow: .1,
        color: 0xFFFF0000,
      ),
      marks: [
        Mark(
          id: id(),
          kind: MarkKind.black,
          startUs: 0,
          endUs: 4 * s,
          x: .25,
          y: .5,
          w: .5,
          h: 1,
        ),
      ],
    );
    final e = await export(doc);
    expectDone(e, doc, width: 360, height: 360);
    Future<(int, int, int)> at(double x, double y) =>
        rgb(e.outputUri!, 1 * s, x, y);
    // The picture is 80% wide and 45% high, in the middle.
    final (cornerRed, _, cornerBlue) = await at(.02, .02);
    expect(cornerRed, greaterThan(200));
    expect(cornerBlue, lessThan(40));
    expect((await at(.75, .5)).$3, greaterThan(200));
    final (hiddenRed, _, hiddenBlue) = await at(.25, .5);
    expect([hiddenRed, hiddenBlue], everyElement(lessThan(40)));
    // Rounded corners show what is behind, darkened by the shadow.
    expect((await at(.89, .285)).$3, lessThan(60));
    expect((await at(.5, .75)).$1, inInclusiveRange(100, 220));
    expect((await at(.5, .97)).$1, greaterThan(215));
    await playToEnd(doc, [2 * s]);
  });

  testWidgets('saves a project file and opens it', (_) async {
    final target = '${_samples.path}/trip.freeedit';
    final uris = [file('talk.mp4'), file('voice.m4a')];
    const header = '{"name":"Trip é"}';
    expect(await host.saveProject('x', header, uris, 'file://$target'), true);
    // Opening can use up the picked copy, so each time gets its own.
    var n = 0;
    Future<OpenedProject> read(List<int> bytes) {
      final copy = File('$target${n++}')..writeAsBytesSync(bytes);
      return host.openProject('file://${copy.path}');
    }

    final whole = File(target).readAsBytesSync();
    final opened = await read(whole);
    expect(opened.header, header);
    for (final (i, uri) in opened.uris.indexed) {
      final was = await host.probe(uris[i]), now = await host.probe(uri);
      expect((now.durationUs, now.sizeBytes), (was.durationUs, was.sizeBytes));
    }
    await host.releaseUris(opened.uris);
    expect(await host.canRead(opened.uris.first), false);
    for (final bad in [
      whole.sublist(0, whole.length - 2),
      whole.sublist(0, whole.length ~/ 2),
      [1, 2, 3],
      File('${_samples.path}/broken.mp4').readAsBytesSync(),
    ]) {
      await expectLater(read(bad), throwsA(isA<PlatformException>()));
    }
  });

  testWidgets('puts a second video on top, with its sound', (_) async {
    final main = await open(['blue.mp4']);
    final second = (await open(['red.mp4'])).sources.single;
    final portrait = (await open(['portrait.mp4'])).sources.single;
    EditDoc add(MediaSource source, Presenter Function(Presenter)? change) {
      final p = Presenter(
        sourceId: source.id,
        startUs: 1 * s,
        inUs: 1 * s,
        outUs: 3 * s,
        x: .75,
        y: .75,
        w: .3,
        h: .4,
        shape: PresenterShape.box,
      );
      return main.copyWith(
        sources: [...main.sources, source],
        presenter: () => change?.call(p) ?? p,
      );
    }

    final doc = add(
      second,
      (p) =>
          p.copyWith(shape: PresenterShape.rounded, outline: () => 0xFFFFFFFF),
    );
    final e = await export(doc);
    expectDone(e, doc);
    final uri = e.outputUri!;
    // Read first, because an iPhone keeps only the last export.
    final db = await host.loudness(uri, kLoudnessWindowUs);
    Future<int> red(int at, double x, double y) async =>
        (await rgb(uri, at, x, y)).$1;
    expect(await red(500000, .75, .75), lessThan(60));
    expect(await red(2 * s, .75, .75), greaterThan(200));
    expect(await red(2 * s, .5, .75), lessThan(60));
    expect(await red(2 * s, .605, .56), lessThan(110), reason: 'round corner');
    final (_, green, _) = await rgb(uri, 2 * s, .75, .557);
    expect(green, greaterThan(150), reason: 'white outline');
    expect(await red(3500000, .75, .75), lessThan(60));
    // Only the second recording has sound.
    double at(int us) => db[us ~/ kLoudnessWindowUs];
    expect(at(500000), lessThan(-50));
    expect(at(2 * s), greaterThan(-30));
    expect(at(3500000), lessThan(-50));

    // A turned recording is shown upright and fills its place. Its bars lie
    // one above the other, and the second row of the picture is hidden too.
    final turned = add(portrait, (p) => p.copyWith(w: .25, h: .8, y: .5))
        .copyWith(
          marks: [
            Mark(
              id: id(),
              kind: MarkKind.black,
              startUs: 0,
              endUs: 4 * s,
              x: .75,
              y: .5,
              w: .5,
              h: .1,
            ),
          ],
        );
    final f = await export(turned);
    expectDone(f, turned);
    final (left, right) = (
      await rgb(f.outputUri!, 2 * s, .66, .2),
      await rgb(f.outputUri!, 2 * s, .84, .2),
    );
    expect((left.$1 - right.$1).abs(), lessThan(40), reason: '$left $right');
    expect((await rgb(f.outputUri!, 2 * s, .75, .5)).$2, lessThan(40));
    await playToEnd(turned, [2 * s, 1200000, 0]);
  });

  testWidgets('replaces what is behind a person', (_) async {
    // A drawn person in front of a gray wall, as a square video.
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)..scale(2);
    void oval(double x, double y, double w, double h, int color) =>
        canvas.drawOval(
          ui.Rect.fromCenter(center: ui.Offset(x, y), width: w, height: h),
          ui.Paint()..color = ui.Color(color),
        );
    canvas.drawColor(const ui.Color(0xFF789678), ui.BlendMode.src);
    oval(128, 270, 190, 190, 0xFF3C5096);
    canvas.drawRect(
      const ui.Rect.fromLTRB(112, 150, 144, 185),
      ui.Paint()..color = const ui.Color(0xFFCDA087),
    );
    oval(128, 105, 104, 116, 0xFF3C281E);
    oval(128, 118, 84, 108, 0xFFDEB296);
    for (final x in [110.0, 146.0]) {
      oval(x, 98, 18, 4, 0xFF3C281E);
      oval(x, 110, 16, 10, 0xFFFFFFFF);
      oval(x, 110, 8, 8, 0xFF322319);
    }
    oval(128, 130, 10, 20, 0xFFC8967D);
    oval(128, 152, 32, 9, 0xFFB45050);
    final image = await recorder.endRecording().toImage(512, 512);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final drawn = File('${_samples.path}/person.png')
      ..writeAsBytesSync(png!.buffer.asUint8List());
    final scene = (await open(['blue.mp4'])).copyWith(
      ratio: CanvasRatio.square,
      marks: [
        Mark(
          id: id(),
          kind: MarkKind.image,
          startUs: 0,
          endUs: 4 * s,
          x: .5,
          y: .5,
          w: 1,
          h: 1,
          uri: 'file://${drawn.path}',
        ),
      ],
    );
    final made = await export(scene, bitrate: 6000000);
    expectDone(made, scene);
    var uri = made.outputUri!;
    // An iPhone keeps only the last export.
    const own = 'freeedit://exports/';
    if (uri.startsWith(own)) {
      final path = Uri.decodeComponent(uri.substring(own.length));
      final app = Directory.systemTemp.parent.path;
      final copy = '${_samples.path}/person.mp4';
      File('$app/Library/Caches/exports/$path').copySync(copy);
      uri = 'file://$copy';
    }
    final source = MediaSource(
      id: id(),
      uri: uri,
      name: 'person.mp4',
      durationUs: made.durationUs!,
      width: made.width!,
      height: made.height!,
      hasVideo: true,
      hasAudio: true,
    );
    void face((int, int, int) seen) {
      expect(seen.$1, inInclusiveRange(200, 245), reason: '$seen');
      expect(seen.$3, inInclusiveRange(120, 180), reason: '$seen');
    }

    final person = const EditDoc().addMedia([source], id);
    final red = person.copyWith(
      background: () =>
          const Background(mode: BackgroundMode.color, color: 0xFFFF0000),
    );
    final e = await export(red);
    expectDone(e, red);
    for (final at in [300000, 3 * s]) {
      face(await rgb(e.outputUri!, at, .5, .42));
      for (final (x, y) in [(.05, .1), (.95, .5), (.2, .3)]) {
        final (r, _, b) = await rgb(e.outputUri!, at, x, y);
        expect(r, greaterThan(200), reason: 'at $x, $y');
        expect(b, lessThan(60), reason: 'at $x, $y');
      }
    }
    await playToEnd(red, [2 * s, 0]);

    // As a presenter on another recording, without a background.
    final main = await open(['red.mp4']);
    final cut = main.copyWith(
      sources: [...main.sources, source],
      presenter: () => Presenter(
        sourceId: source.id,
        startUs: 0,
        inUs: 0,
        outUs: 3 * s,
        x: .5,
        y: .5,
        w: .45,
        h: .8,
        effect: PresenterEffect.remove,
      ),
    );
    final f = await export(cut);
    expectDone(f, cut);
    face(await rgb(f.outputUri!, 2 * s, .5, .44));
    expect((await rgb(f.outputUri!, 2 * s, .32, .2)).$3, lessThan(60));
    // Blurring keeps the person and the color around them.
    final soft = cut.copyWith(
      presenter: () => cut.presenter!.copyWith(effect: PresenterEffect.blur),
      background: () => const Background(),
    );
    final g = await export(soft);
    expectDone(g, soft);
    face(await rgb(g.outputUri!, 2 * s, .5, .44));
    final (_, wall, _) = await rgb(g.outputUri!, 2 * s, .32, .2);
    expect(wall, inInclusiveRange(125, 175));
  });

  testWidgets('saves only the sound', (_) async {
    final doc = await open(['talk.mp4']);
    expectDone(await export(doc, audioOnly: true), doc);
    final voice = await open(['voice.m4a']);
    expectDone(await export(voice, audioOnly: true), voice);
  });

  testWidgets('saves sound as a WAV file', (_) async {
    final doc = (await open(['talk.mp4'])).trim(0, 0, 4 * s);
    final e = await export(doc, audioOnly: true, wav: true);
    expectDone(e, doc);
    final info = await host.probe(e.outputUri!);
    expect(info.hasVideo, false);
    // 16 bits for every sample, and hardly anything else.
    final rate = info.sizeBytes / (doc.durationUs / s);
    expect(
      [
        48000 * 4,
        44100 * 4,
        48000 * 2,
        44100 * 2,
      ].map((r) => (rate / r - 1).abs()),
      contains(lessThan(.05)),
      reason: '$rate',
    );
    final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
    expect(db[2 * s ~/ kLoudnessWindowUs], greaterThan(-30));
    expect(db[3500000 ~/ kLoudnessWindowUs], lessThan(-60));
  });

  testWidgets('changes the volume of a part', (_) async {
    final doc = (await open(['voice.m4a'])).updateClip(
      0,
      (c) => c.copyWith(
        speed: 2,
        levels: const [
          Level(startUs: 1 * s, endUs: 2 * s, volume: 0, fadeUs: 0),
          Level(startUs: 2 * s, endUs: 4 * s, volume: .5, fadeUs: 200000),
        ],
      ),
    );
    final e = await export(doc, audioOnly: true);
    expectDone(e, doc);
    final db = await host.loudness(e.outputUri!, kLoudnessWindowUs);
    double at(int us) => db[us ~/ kLoudnessWindowUs];
    final normal = at(250000);
    expect(at(750000), lessThan(-60));
    expect(at(1100000), closeTo(normal - 12, 2.5), reason: 'half way');
    expect(at(1500000), closeTo(normal - 6, 1));
    expect(at(1900000), closeTo(normal - 2.5, 1.5), reason: 'half way back');
    expect(at(2250000), closeTo(normal, 1));
  });

  testWidgets('fills, turns and fades shapes', (_) async {
    Mark mark(MarkKind kind, double x, double y) => Mark(
      id: id(),
      kind: kind,
      startUs: 0,
      endUs: 4 * s,
      x: x,
      y: y,
      w: .2,
      h: .2,
      color: 0xFF000000,
    );
    // The two loops of the drawing share one picture, whose left half is red.
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const ui.Color(0xFF00FF00), ui.BlendMode.src)
      ..drawRect(
        const ui.Rect.fromLTWH(0, 0, 100, 40),
        ui.Paint()..color = const ui.Color(0xFFFF0000),
      );
    final image = await recorder.endRecording().toImage(200, 40);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final picture = File('${_samples.path}/halves.png')
      ..writeAsBytesSync(png!.buffer.asUint8List());
    List<double> loop(double left) => [
      left,
      0,
      left + .4,
      0,
      left + .4,
      1,
      left,
      1,
      left,
      0,
    ];
    final doc = (await open(['blue.mp4'])).copyWith(
      marks: [
        mark(MarkKind.box, .15, .2).copyWith(fill: () => 0xFFFF0000),
        // A bar that turns until it stands.
        mark(
          MarkKind.box,
          .5,
          .25,
        ).copyWith(w: .3, h: .06, rotation: 90, fill: () => 0xFFFF0000),
        mark(
          MarkKind.circle,
          .85,
          .2,
        ).copyWith(fill: () => 0xFFFF0000, opacity: .5),
        mark(MarkKind.drawing, .5, .75).copyWith(
          w: .8,
          h: .3,
          fillUri: 'file://${picture.path}',
          strokes: [
            Stroke(loop(0), .005, 0xFFFFFFFF),
            Stroke(loop(.6), .005, 0xFFFFFFFF),
          ],
        ),
      ],
    );
    final e = await export(doc);
    expectDone(e, doc);
    Future<(int, int, int)> at(double x, double y) =>
        rgb(e.outputUri!, 1 * s, x, y);
    expect((await at(.15, .2)).$1, greaterThan(200), reason: 'filled');
    expect((await at(.5, .06)).$1, greaterThan(200), reason: 'stands');
    expect((await at(.6, .25)).$1, lessThan(60), reason: 'lies no more');
    final (red, _, blue) = await at(.85, .2);
    expect([red, blue], everyElement(closeTo(127, 30)), reason: 'see-through');
    expect((await at(.25, .75)).$1, greaterThan(200), reason: 'left half');
    expect((await at(.75, .75)).$2, greaterThan(200), reason: 'right half');
    expect((await at(.5, .75)).$3, greaterThan(200), reason: 'between them');
    await playToEnd(doc, [1 * s]);
  });

  testWidgets('moves and grows texts and shapes', (_) async {
    final doc = (await open(['blue.mp4'])).copyWith(
      marks: [
        // From the left edge to the right, and three times as large.
        Mark(
          id: id(),
          kind: MarkKind.box,
          startUs: 0,
          endUs: 4 * s,
          x: .2,
          y: .3,
          w: .1,
          h: .1,
          color: 0xFFFF0000,
          fill: 0xFFFF0000,
          motion: MarkMotion.move,
          moveX: .6,
          zoomTo: 3,
        ),
      ],
      texts: [
        TextItem(
          id: id(),
          text: '\u2588\u2588',
          startUs: 0,
          endUs: 4 * s,
          y: .5,
          size: .1,
          color: 0xFFFF0000,
          box: TextBox.light,
          font: TextFont.mono,
          motion: const Motion(dy: .35, from: 3, to: 1),
        ),
      ],
    );
    final e = await export(doc);
    expectDone(e, doc);
    Future<int> red(int us, double x, double y) async =>
        (await rgb(e.outputUri!, us, x, y)).$1;
    expect(await red(0, .2, .3), greaterThan(200));
    expect(await red(0, .3, .3), lessThan(60));
    expect(await red(2 * s, .5, .3), greaterThan(180));
    expect(await red(2 * s, .2, .3), lessThan(60));
    // Now .3 wide around .8.
    expect(await red(3900000, .69, .3), greaterThan(200));
    expect(await red(3900000, .8, .42), greaterThan(200));
    expect(await red(3900000, .6, .3), lessThan(60));
    // The text is large in the middle first, and small at the bottom last.
    expect(await red(0, .5, .57), greaterThan(180));
    expect(await red(3900000, .5, .57), lessThan(60));
    expect(await red(3900000, .5, .84), greaterThan(180));
    await playToEnd(doc, [2 * s, 1 * s]);
  });

  testWidgets('moves and grows the second video', (_) async {
    final main = await open(['blue.mp4']);
    final second = (await open(['red.mp4'])).sources.single;
    final doc = main.copyWith(
      sources: [...main.sources, second],
      presenter: () => Presenter(
        sourceId: second.id,
        startUs: 0,
        inUs: 0,
        outUs: 4 * s,
        x: .2,
        y: .3,
        w: .2,
        h: .2,
        shape: PresenterShape.box,
        outline: 0xFFFFFFFF,
        motion: const Motion(dx: .5, dy: .3, to: 2),
      ),
    );
    final e = await export(doc);
    expectDone(e, doc);
    Future<(int, int, int)> at(int us, double x, double y) =>
        rgb(e.outputUri!, us, x, y);
    expect((await at(0, .2, .3)).$1, greaterThan(200));
    expect((await at(0, .32, .3)).$1, lessThan(60));
    // Now .4 wide around .7, .6.
    expect((await at(3900000, .54, .6)).$1, greaterThan(200));
    expect((await at(3900000, .7, .75)).$1, greaterThan(200));
    expect((await at(3900000, .47, .6)).$1, lessThan(60));
    expect((await at(3900000, .7, .782)).$2, greaterThan(150));
    await playToEnd(doc, [2 * s]);
  });

  testWidgets('changes the background of one area only', (_) async {
    final doc = (await open(['blue.mp4'])).copyWith(
      background: () => const Background(
        mode: BackgroundMode.image,
        uri: 'freeedit-asset:forest',
        area: Crop(.5, .5, .5, .5),
      ),
    );
    final e = await export(doc);
    expectDone(e, doc);
    // Nobody is there, so all of the area becomes the picture. It goes from a
    // light green at the top left to a dark one.
    final (_, light, _) = await rgb(e.outputUri!, 1 * s, .53, .54);
    final (_, dark, _) = await rgb(e.outputUri!, 1 * s, .97, .96);
    expect(light, inInclusiveRange(185, 230));
    expect(dark, inInclusiveRange(90, 135));
    for (final (x, y) in [(.25, .75), (.75, .25), (.48, .48)]) {
      final (r, _, b) = await rgb(e.outputUri!, 1 * s, x, y);
      expect((r < 40, b > 200), (true, true), reason: 'at $x, $y');
    }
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

  testWidgets('cancels before the first frame', (_) async {
    final doc = await open(['talk.mp4']);
    final done = engine.exportEvents.firstWhere(
      (e) => e.phase.index >= ExportPhase.done.index,
    );
    final started = export(doc);
    unawaited(host.cancelExport((await _running(host)).event.jobId));
    expect((await done).phase, ExportPhase.cancelled);
    await started;
    expect(await host.exportStatus(), null);
    expectDone(await export(doc), doc);
  });

  testWidgets('keeps only the last export for sharing', (_) async {
    final doc = await open(['silent.mp4']);
    for (var i = 0; i < 2; i++) {
      expectDone(await export(doc), doc);
    }
    final cache = Directory(
      '${Directory.systemTemp.parent.path}/Library/Caches/exports',
    );
    expect(cache.listSync().length, lessThanOrEqualTo(1));
  }, skip: !Platform.isIOS);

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
    // It fades from the first clip to the second between 3 and 4 seconds. On
    // iPhones the fade is part of the picture, so there is nothing to report.
    for (final p in states) {
      final expected =
          Platform.isIOS || p.positionUs < 3 * s || p.positionUs >= 4 * s
          ? 0.0
          : 1 - (p.positionUs - 3 * s) / s;
      expect(p.fade, closeTo(expected, .02), reason: '${p.positionUs}');
    }
  });
}
