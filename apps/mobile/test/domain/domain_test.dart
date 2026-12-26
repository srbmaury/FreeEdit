import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:freeedit/domain/format.dart';
import 'package:freeedit/domain/history.dart';
import 'package:freeedit/domain/icons.dart';
import 'package:freeedit/domain/project.dart';
import 'package:freeedit/domain/silence.dart';
import 'package:freeedit/domain/srt.dart';
import 'package:freeedit/domain/timeline.dart';
import 'package:freeedit/services/media/media_engine.dart';

const s = 1000000;

MediaSource src(
  String id,
  int seconds, {
  bool video = true,
  int w = 1920,
  int h = 1080,
}) => MediaSource(
  id: id,
  uri: 'content://$id',
  name: '$id.mp4',
  durationUs: seconds * s,
  width: w,
  height: h,
  hasVideo: video,
  hasAudio: true,
);

EditDoc two() {
  var n = 0;
  return const EditDoc().addMedia([src('a', 10), src('b', 6)], () => 'c${n++}');
}

void main() {
  test('timeline duration accounts for speed', () {
    final doc = two().updateClip(0, (c) => c.copyWith(speed: 2));
    expect(doc.durationUs, 11 * s);
    expect(doc.contentAt(3 * s)!.sourceUs, 6 * s);
    expect(doc.contentAt(5 * s)!.index, 1);
  });

  test('split keeps the total duration and stays unique', () {
    var doc = two().splitAt(4 * s);
    doc = doc.splitAt(2 * s).splitAt(3 * s);
    expect(doc.clips.length, 5);
    expect(doc.durationUs, 16 * s);
    expect({for (final c in doc.clips) c.id}.length, 5);
    expect(() => doc.splitAt(0), throwsA(isA<EditException>()));
  });

  test('trim is limited to the recording and to a minimum length', () {
    expect(two().trim(0, 2 * s, 99 * s).clips.first.durationUs, 8 * s);
    expect(() => two().trim(0, s, s), throwsA(isA<EditException>()));
  });

  test('text stays attached to its footage', () {
    const text = TextItem(id: 't', text: 'Hi', startUs: 11 * s, endUs: 13 * s);
    final doc = two().copyWith(texts: [text]);
    final trimmed = doc.trim(0, 4 * s, 10 * s).texts.single;
    expect((trimmed.startUs, trimmed.endUs), (7 * s, 9 * s));
    final moved = doc.moveClip(1, 0).texts.single;
    expect((moved.startUs, moved.endUs), (s, 3 * s));
    expect(doc.deleteClip(1).texts, isEmpty);
    final split = doc.splitAt(12 * s).texts.single;
    expect((split.startUs, split.endUs), (11 * s, 13 * s));
    final fast = doc.updateClip(0, (c) => c.copyWith(speed: 2)).texts.single;
    expect((fast.startUs, fast.endUs), (6 * s, 8 * s));
  });

  EditDoc faded(EditDoc doc, int i, int us) =>
      doc.updateClip(i, (c) => c.copyWith(fadeUs: us));

  test('a crossfade overlaps two clips', () {
    final doc = faded(two(), 1, 2 * s);
    expect(doc.durationUs, 14 * s);
    expect(doc.clipStartUs(1), 8 * s);
    expect(doc.contentAt(9 * s)!.index, 1);
    expect(doc.contentAt(9 * s)!.sourceUs, s);
    expect(
      EditDoc.fromJson(jsonDecode(jsonEncode(doc.toJson()))).durationUs,
      14 * s,
    );
  });

  test('a crossfade shrinks or goes when its clips change', () {
    final doc = faded(two(), 1, 2 * s);
    expect(doc.trim(0, 0, s).clips[1].fadeUs, 900000);
    expect(doc.trim(0, 0, 150000).clips[1].fadeUs, 0);
    expect(doc.moveClip(1, 0).clips.map((c) => c.fadeUs), [0, 0]);
    expect(faded(two(), 0, s).clips[0].fadeUs, 0);
    expect(faded(two(), 1, 9 * s).clips[1].fadeUs, kMaxFadeUs);
  });

  test('splitting and quiet sections keep a crossfade in place', () {
    final doc = faded(two(), 1, 2 * s);
    final split = doc.splitAt(12 * s);
    expect(split.clips.map((c) => c.fadeUs), [0, 2 * s, 0]);
    expect(split.durationUs, 14 * s);
    expect(() => doc.splitAt(9 * s), throwsA(isA<EditException>()));
    expect(() => doc.splitAt(7950000), throwsA(isA<EditException>()));
    final cut = doc.removeFromClip(1, [(start: 3 * s, end: 4 * s)]);
    expect(cut.clips.map((c) => c.fadeUs), [0, 2 * s, 0]);
  });

  test('text follows its footage when a crossfade is added', () {
    const text = TextItem(id: 't', text: 'Hi', startUs: 11 * s, endUs: 13 * s);
    final doc = two().copyWith(texts: [text]);
    final moved = faded(doc, 1, 2 * s);
    expect(
      (moved.texts.single.startUs, moved.texts.single.endUs),
      (9 * s, 11 * s),
    );
    final back = faded(moved, 1, 0).texts.single;
    expect((back.startUs, back.endUs), (11 * s, 13 * s));
  });

  Mark hidden(int from, int to) => Mark(
    id: 'm',
    kind: MarkKind.black,
    startUs: from,
    endUs: to,
    x: .25,
    y: .25,
    w: .1,
    h: .1,
  );
  (int, int) time(EditDoc d) => (d.marks.single.startUs, d.marks.single.endUs);

  test('a hidden area stays on its footage when clips change', () {
    final doc = two().copyWith(marks: [hidden(0, 10 * s)]);
    final short = doc.trim(0, 2 * s, 6 * s);
    expect(time(short), (0, 4 * s));
    // Showing more of the clip again hides that part too.
    expect(time(short.trim(0, 0, 10 * s)), (0, 10 * s));
    expect(time(doc.moveClip(1, 0)), (6 * s, 16 * s));
    expect(time(doc.updateClip(0, (c) => c.copyWith(speed: 2))), (0, 5 * s));
    expect(doc.deleteClip(0).marks, isEmpty);
    // Something hidden for part of a clip is not hidden for longer.
    final part = two().copyWith(marks: [hidden(2 * s, 4 * s)]);
    expect(time(part.trim(0, 3 * s, 10 * s)), (0, s));
    expect(time(part.trim(0, 3 * s, 10 * s).trim(0, 0, 10 * s)).$2, 4 * s);
  });

  test('a hidden area covers its clip until the end of a crossfade', () {
    final doc = two().copyWith(marks: [hidden(0, 10 * s)]);
    final faded = doc.updateClip(1, (c) => c.copyWith(fadeUs: 2 * s));
    expect(time(faded), (0, 10 * s));
    // Later edits must not uncover the part inside the crossfade.
    final (start, end) = time(faded.trim(1, 3 * s, 6 * s));
    expect((start, end >= 10 * s), (0, true));
    expect(time(faded.deleteClip(1)), (0, 10 * s));
    final cut = faded.updateClip(1, (c) => c.copyWith(fadeUs: 0));
    expect(time(cut).$2, greaterThanOrEqualTo(10 * s));
  });

  test('marks stay on the footage when the canvas changes', () {
    // The same spot of a wide video on a square canvas, with bars and cropped.
    final doc = two().copyWith(marks: [hidden(0, 10 * s)]);
    final bars = doc.withCanvas(ratio: CanvasRatio.square).marks.single;
    expect(bars.x, closeTo(.25, 1e-9));
    expect(bars.y, closeTo(.5 - .25 * 9 / 16, 1e-9));
    expect(bars.w, closeTo(.1, 1e-9));
    expect(bars.h, closeTo(.1 * 9 / 16, 1e-9));
    final fill = doc.withCanvas(ratio: CanvasRatio.square, fit: FitMode.fill);
    expect(fill.marks.single.x, closeTo(.5 - .25 * 16 / 9, 1e-9));
    expect(fill.marks.single.y, closeTo(.25, 1e-9));
    final back = fill
        .withCanvas(ratio: CanvasRatio.original, fit: FitMode.fit)
        .marks
        .single;
    expect((back.x - .25).abs() + (back.w - .1).abs(), lessThan(1e-9));
    final read = EditDoc.fromJson(
      (jsonDecode(jsonEncode(fill.toJson())) as Map).cast(),
    );
    expect(read.marks.single.toJson(), fill.marks.single.toJson());
  });

  test('marks move when the first clip decides the canvas', () {
    var n = 0;
    final doc = const EditDoc()
        .addMedia([
          src('wide', 5),
          src('tall', 5, w: 1080, h: 1920),
        ], () => 'c${n++}')
        .copyWith(marks: [hidden(5 * s, 10 * s)]);
    final moved = doc.moveClip(1, 0);
    expect(moved.canvas, (width: 1080, height: 1920));
    // On the wide canvas the tall clip was 31.6% wide, in the middle.
    final w = 1080 / 1920 * 1080 / 1920;
    expect(moved.marks.single.x, closeTo((.25 - (1 - w) / 2) / w, 1e-3));
    expect(time(moved), (0, 5 * s));
  });

  test('cropping changes the canvas and keeps marks on the footage', () {
    const crop = Crop(.25, 0, .5, 1);
    final doc = two().copyWith(
      marks: const [
        Mark(
          id: 'm',
          kind: MarkKind.black,
          startUs: 0,
          endUs: 2 * s,
          x: .5,
          y: .5,
          w: .2,
          h: .2,
        ),
      ],
    );
    final cropped = doc.withCrop(crop);
    expect(cropped.canvas, (width: 960, height: 1080));
    final mark = cropped.marks.single;
    // The same pixels are now twice as wide a share of the picture.
    List<Matcher> near(List<double> values) => [
      for (final v in values) closeTo(v, 1e-9),
    ];
    expect([mark.x, mark.y, mark.w, mark.h], near([.5, .5, .4, .2]));
    final back = cropped.withCrop(Crop.none).marks.single;
    expect([back.x, back.w], near([.5, .2]));
    // A mark on what was cropped away goes with it instead of moving inside.
    final outside = doc
        .copyWith(marks: [doc.marks.single.copyWith(x: .05)])
        .withCrop(crop);
    expect(outside.marks.single.x, lessThan(0));
  });

  test('zooms follow their footage and stay inside the picture', () {
    const zoom = Zoom(id: 'z', startUs: 11 * s, endUs: 13 * s, scale: 2);
    final doc = two().copyWith(zooms: [zoom]).trim(0, 4 * s, 10 * s);
    expect(doc.zooms.single.startUs, 7 * s);
    expect(doc.deleteClip(1).zooms, isEmpty);
    final moved = zoom.copyWith(x: 0, y: 1);
    expect((moved.x, moved.y), (.25, .75));
    final whole = MediaEngine.plan(
      two().copyWith(zooms: [zoom.copyWith(startUs: 0, endUs: 16 * s)]),
    ).zooms.single;
    expect((whole.easeInUs, whole.easeOutUs), (0, 0));
    expect(MediaEngine.plan(doc).zooms.single.easeInUs, kZoomEaseUs);
    final saved = EditDoc.fromJson(
      jsonDecode(jsonEncode(doc.withCrop(const Crop(.1, .2, .3, .4)).toJson()))
          as Map<String, Object?>,
    );
    expect(saved.zooms.single.scale, 2);
    expect(saved.clips.first.crop, const Crop(.1, .2, .3, .4));
  });

  test('narration follows its footage and ends with the project', () {
    const n = Narration(
      id: 'n',
      uri: 'file:///n.wav',
      text: 'Hi',
      voice: 'v',
      durationUs: 4 * s,
      startUs: 11 * s,
    );
    final doc = two().copyWith(narrations: [n]);
    expect(doc.durationUs, 16 * s);
    expect(doc.trim(0, 4 * s, 10 * s).narrations.single.startUs, 7 * s);
    expect(doc.trim(0, 4 * s, 10 * s).narrations.single.durationUs, 4 * s);
    expect(doc.deleteClip(1).narrations, isEmpty);
    // The footage under its first two seconds goes, so it starts at the cut.
    final cut = doc.removeFromClip(1, [(start: s, end: 3 * s)]);
    expect(cut.narrations.single.startUs, 11 * s);
    final late = doc.copyWith(narrations: [n.copyWith(startUs: 14 * s)]);
    expect(MediaEngine.plan(late).narrations.single.durationUs, 2 * s);
    final back = EditDoc.fromJson(
      (jsonDecode(jsonEncode(doc.toJson())) as Map).cast(),
    );
    expect(back.narrations.single.toJson(), n.toJson());
    final old = doc.toJson()..remove('narrations');
    expect(EditDoc.fromJson(old).narrations, isEmpty);
  });

  test('removing quiet sections leaves the rest in order', () {
    final doc = two().removeFromClip(0, [
      (start: 6 * s, end: 7 * s),
      (start: 0, end: 2 * s),
    ]);
    expect(
      [for (final c in doc.clips) (c.inUs, c.outUs)],
      [(2 * s, 6 * s), (7 * s, 10 * s), (0, 6 * s)],
    );
    expect(
      () => doc.removeFromClip(0, [(start: 0, end: 10 * s)]),
      throwsA(isA<EditException>()),
    );
  });

  test('the last clip cannot be deleted and kinds cannot be mixed', () {
    expect(
      () => two().deleteClip(0).deleteClip(0),
      throwsA(isA<EditException>()),
    );
    expect(
      () => two().addMedia([src('m', 3, video: false)], () => 'x'),
      throwsA(isA<EditException>()),
    );
  });

  test('canvas follows ratio without upscaling', () {
    final doc = two();
    expect(doc.canvas, (width: 1920, height: 1080));
    expect(doc.copyWith(ratio: CanvasRatio.vertical).canvas, (
      width: 1080,
      height: 1920,
    ));
    expect(doc.canvasFor(720), (width: 1280, height: 720));
    expect(doc.canvasFor(2160), (width: 1920, height: 1080));
  });

  test('projects survive a JSON round trip and reject bad data', () {
    final doc = two().copyWith(
      texts: const [TextItem(id: 't', text: 'नमस्ते', startUs: 0, endUs: s)],
      ratio: CanvasRatio.square,
    );
    final json = jsonDecode(jsonEncode(doc.toJson())) as Map<String, Object?>;
    expect(EditDoc.fromJson(json).toJson(), doc.toJson());
    expect(
      () => EditDoc.fromJson({...json, 'schema': 9}),
      throwsFormatException,
    );
    expect(
      () => EditDoc.fromJson({...json, 'sources': []}),
      throwsFormatException,
    );
  });

  test('noise removal is saved, and older projects open without it', () {
    final doc = two().updateClip(
      0,
      (c) => c.copyWith(noise: NoiseRemoval.strongest),
    );
    final json = jsonDecode(jsonEncode(doc.toJson())) as Map<String, Object?>;
    expect(EditDoc.fromJson(json).clips.first.noise, NoiseRemoval.strongest);
    for (final c in json['clips'] as List) {
      (c as Map).remove('noise');
    }
    expect(EditDoc.fromJson(json).clips.first.noise, NoiseRemoval.off);
    expect(NoiseRemoval.off.kept, null);
    expect(NoiseRemoval.strongest.kept, 0);
    expect(NoiseRemoval.natural.kept, closeTo(.126, .001));
  });

  test('sound fades are saved and never overlap', () {
    final doc = two()
        .trim(0, 0, 2 * s)
        .deleteClip(1)
        .copyWith(levelSpeech: true, fadeInUs: 5 * s, fadeOutUs: s ~/ 2);
    final plan = MediaEngine.plan(doc);
    expect((plan.fadeInUs, plan.fadeOutUs), (1 * s, s ~/ 2));
    final saved = EditDoc.fromJson(doc.toJson());
    expect((saved.levelSpeech, saved.fadeInUs), (true, 5 * s));
    final old = two().toJson()
      ..removeWhere((k, _) => k == 'fadeInUs' || k == 'levelSpeech');
    expect(EditDoc.fromJson(old).fadeInUs, 0);
  });

  test('graphics are saved and reach the engine', () {
    const mark = Mark(
      id: 'm',
      kind: MarkKind.drawing,
      startUs: 0,
      endUs: 2 * s,
      w: .5,
      motion: MarkMotion.move,
      moveX: .2,
      strokes: [
        Stroke([0, 0, .5, 1], .02, 0xFFFFFFFF),
      ],
    );
    final doc = two().copyWith(
      marks: [
        mark,
        const Mark(
          id: 'i',
          kind: MarkKind.icon,
          startUs: 0,
          endUs: s,
          icon: 'star',
          motion: MarkMotion.slide,
        ),
      ],
    );
    final saved = EditDoc.fromJson(
      jsonDecode(jsonEncode(doc.toJson())) as Map<String, Object?>,
    );
    expect(saved.marks.first.strokes.single.points, [0, 0, .5, 1]);
    expect(saved.marks.last.icon, 'star');
    final plan = MediaEngine.plan(saved).marks;
    expect((plan.first.moveX, plan.first.fades), (.2, false));
    expect((plan.last.fades, plan.last.slideX), (true, -.15));
    expect(plan.last.strokes.single.points.length, 22);
    // A drawing keeps its place on the footage, and so does its movement.
    final cropped = doc.withCrop(const Crop(.25, 0, .5, 1)).marks.first;
    expect([cropped.w, cropped.moveX], [closeTo(1, 1e-9), closeTo(.4, 1e-9)]);
    for (final name in kIcons.keys) {
      for (final line in iconStrokes(name, 0)) {
        expect(line.points, everyElement(inInclusiveRange(.1, .9)));
      }
    }
  });

  test('a backdrop has its own shape and keeps the picture whole', () {
    final doc = two().copyWith(
      backdrop: () => const Backdrop(ratio: CanvasRatio.vertical, padding: .1),
    );
    expect(doc.canvas, (width: 1920, height: 1080));
    expect(doc.outputFor(720), (width: 720, height: 1280));
    expect(doc.inset.w, closeTo(.8, .001));
    expect(doc.inset.h * 1280 / (doc.inset.w * 720), closeTo(9 / 16, .01));
    final saved = EditDoc.fromJson(
      jsonDecode(jsonEncode(doc.toJson())) as Map<String, Object?>,
    );
    expect(saved.backdrop!.ratio, CanvasRatio.vertical);
    expect(saved.flat.backdrop, null);
    expect(two().inset, (w: 1.0, h: 1.0));
    expect(MediaEngine.plan(two()).backdrop, null);
  });

  test('a presenter stays on the picture and with its moment', () {
    final doc = two();
    const second = MediaSource(
      id: 'cam',
      uri: 'file:///cam',
      name: 'cam.mp4',
      durationUs: 4000000,
      width: 640,
      height: 480,
      hasVideo: true,
      hasAudio: true,
    );
    final with_ = doc.copyWith(
      sources: [...doc.sources, second],
      presenter: () => Presenter(
        sourceId: 'cam',
        startUs: doc.durationUs - 1000000,
        inUs: 500000,
        outUs: 4000000,
        x: .8,
        y: .8,
        w: .3,
        h: .3,
        muteMain: true,
      ),
      background: () =>
          const Background(mode: BackgroundMode.image, uri: 'file:///wall'),
    );
    final p = MediaEngine.plan(with_).presenter!;
    expect(p.outUs - p.inUs, 1000000, reason: 'ends with the project');
    expect(MediaEngine.plan(with_).clips.map((c) => c.volume), everyElement(0));
    expect(with_.hasAudio, true);
    expect(with_.uris, containsAll(['file:///cam', 'file:///wall']));
    expect(with_.tidy.sources, hasLength(with_.sources.length));
    expect(
      with_.copyWith(presenter: () => null).tidy.sources,
      isNot(contains(second)),
    );
    final moved = with_.presenter!.copyWith(x: 2, w: 5);
    expect((moved.x, moved.w), (.5, 1.0));
    final saved = EditDoc.fromJson(
      jsonDecode(jsonEncode(with_.toJson())) as Map<String, Object?>,
    );
    expect(jsonEncode(saved.toJson()), jsonEncode(with_.toJson()));
    // Footage before it is cut away, so it starts earlier.
    final cut = with_.trim(0, 1000000, with_.clips.first.outUs);
    expect(cut.presenter!.startUs, with_.presenter!.startUs - 1000000);
  });

  test('history is bounded and clears redo on a new edit', () {
    final h = History(0, limit: 2)
      ..push(1)
      ..push(2)
      ..push(3);
    h
      ..undo()
      ..undo()
      ..undo();
    expect(h.present, 1);
    h
      ..redo()
      ..push(9);
    expect((h.present, h.canRedo), (9, false));
  });

  test('silence keeps padding and ignores short gaps', () {
    // 20 ms windows: 1 s loud, 1 s quiet, 1 s loud, 0.3 s quiet, 1 s loud.
    final db = [
      ...List.filled(50, -10.0),
      ...List.filled(50, -60.0),
      ...List.filled(50, -10.0),
      ...List.filled(15, -60.0),
      ...List.filled(50, -10.0),
    ];
    expect(detectSilence(db, windowUs: 20000, startUs: 0, endUs: 4300000), [
      (start: 1100000, end: 1900000),
    ]);
    expect(
      detectSilence(db, windowUs: 20000, startUs: 1200000, endUs: 1800000),
      [(start: 1300000, end: 1700000)],
    );
  });

  test('SRT handles BOM, CRLF, tags and bad blocks', () {
    final cues = parseSrt(
      '\uFEFF1\r\n00:00:02,000 --> 00:00:05,500\r\n<i>Hello</i>\r\nyou\r\n\r\n'
      'junk\r\n\r\n2\r\n00:06.000 --> 00:10.000\r\nBye\r\n',
    );
    expect(cues.length, 2);
    expect(cues.first, (startUs: 2 * s, endUs: 5500000, text: 'Hello\nyou'));
    expect(() => parseSrt('nothing'), throwsFormatException);
  });

  test('timecodes', () {
    expect(timecode(84 * s), '01:24');
    expect(timecode(2450000, tenths: true), '00:02.4');
    expect(timecode(3723 * s), '1:02:03');
    expect(parseTimecode('01:02.5'), 62500000);
    expect(parseTimecode('1:99'), null);
    expect(parseTimecode('abc'), null);
  });
}
