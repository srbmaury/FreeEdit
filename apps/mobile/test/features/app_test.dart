import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freeedit/app/app.dart';
import 'package:freeedit/app/providers.dart';
import 'package:freeedit/data/database.dart';
import 'package:freeedit/data/project_repository.dart';
import 'package:freeedit/design/widgets.dart';
import 'package:freeedit/domain/project.dart';
import 'package:freeedit/features/export/export_screen.dart';
import 'package:freeedit/features/editor/editor_controller.dart';
import 'package:freeedit/features/editor/panels/draw_panel.dart';
import 'package:freeedit/features/editor/panels/marks_panel.dart';
import 'package:freeedit/domain/timeline.dart';
import 'package:freeedit/features/export/export_controller.dart';
import 'package:freeedit/features/narration/voices.dart';
import 'package:freeedit/features/projects/new_project.dart';
import 'package:freeedit/features/projects/project_files.dart';
import 'package:freeedit/features/tools/tool.dart';
import 'package:freeedit/services/ads/ads.dart';
import 'package:freeedit/services/licenses.dart';
import 'package:freeedit/services/links.dart';
import 'package:freeedit/services/store/ad_free.dart';
import 'package:go_router/go_router.dart';
import 'package:freeedit/services/media/media_api.g.dart';
import 'package:freeedit/services/media/media_engine.dart';

class FakeHost extends MediaHost {
  List<PickedFile> picked = [PickedFile(uri: 'content://a', name: 'Trip.mp4')];
  Set<String> unreadable = {};
  Set<String> lost = {};
  List<String> released = [];
  EditPlan? plan;
  ExportRequest? export;
  int free = 1 << 40;

  @override
  Future<List<PickedFile>> pick(PickKind kind, bool multiple) async => picked;
  @override
  Future<ProbeResult> probe(String uri) async {
    if (unreadable.contains(uri)) {
      throw PlatformException(code: 'x', message: 'This can’t be opened.');
    }
    return ProbeResult(
      name: 'Trip.mp4',
      durationUs: 10000000,
      width: 1920,
      height: 1080,
      hasVideo: true,
      hasAudio: true,
      sizeBytes: 5,
    );
  }

  @override
  Future<bool> canRead(String uri) async => !lost.contains(uri);
  @override
  Future<List<String>> thumbnails(String u, List<int> t, int h) async {
    if (h > 1000) posters.add(u);
    return [''];
  }

  ({String name, String header, List<String> uris})? projectFile;
  @override
  Future<bool> saveProject(
    String name,
    String header,
    List<String> uris,
    String? target,
  ) async {
    projectFile = (name: name, header: header, uris: uris);
    return true;
  }

  @override
  Future<OpenedProject> openProject(String uri) async => OpenedProject(
    header: projectFile!.header,
    uris: [for (final (i, _) in projectFile!.uris.indexed) 'file:///own$i'],
  );

  String srt = '';
  @override
  Future<String> readText(String uri, int maxBytes) async => srt;

  final posters = <String>[];
  @override
  Future<Float64List> loudness(String uri, int windowUs) async =>
      Float64List.fromList([
        for (var i = 0; i < 500; i++) i >= 100 && i < 200 ? -70 : -10,
      ]);
  @override
  Future<PreviewTextures> createPreview() async =>
      PreviewTextures(picture: 1, fading: 2);
  @override
  Future<void> setPreview(EditPlan p, int at) async => plan = p;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(int us) async => seeks.add(us);
  final List<int> seeks = [];
  @override
  Future<void> releasePreview() async {}
  List<SpeechVoice> installed = [
    for (final n in ['a', 'b'])
      SpeechVoice(id: n, language: 'en-IN', languageName: 'English (India)'),
  ];
  final spoken = <(String, String, double)>[];
  final savedSpeech = <(String, String)>[];
  @override
  Future<String> saveSpeech(String uri, String fileName) async {
    savedSpeech.add((uri, fileName));
    return 'content://saved';
  }

  List<String>? kept;
  @override
  Future<List<SpeechVoice>> voices() async => installed;
  @override
  Future<SpeechResult> speak(String text, String voice, double rate) async {
    spoken.add((text, voice, rate));
    return SpeechResult(
      uri: 'file:///n${spoken.length}.wav',
      durationUs: 3000000,
    );
  }

  @override
  Future<void> stopSpeaking() async {}
  @override
  Future<void> openVoiceSettings() async {}
  @override
  Future<void> keepExtras(List<String> uris) async => kept = uris;
  @override
  Future<void> startExport(ExportRequest r) async => export = r;
  @override
  Future<void> cancelExport(String id) async {}
  ExportStatus? status;
  @override
  Future<ExportStatus?> exportStatus() async => status;
  @override
  Future<void> clearExport() async => status = null;
  final shared = <String>[];
  @override
  Future<void> shareText(String text) async => shared.add(text);
  @override
  Future<int> freeBytes() async => free;
  @override
  Future<String> appVersion() async => '1.2.0 (7)';
  @override
  Future<int> cacheBytes() async => 0;
  @override
  Future<void> releaseUris(List<String> uris) async => released.addAll(uris);
}

class FakeStore implements AdFreeStore {
  String? onSale = '₹9.00 a month';
  bool? subscribed = false;
  int bought = 0;
  final events = StreamController<PurchaseOutcome>.broadcast();
  @override
  Stream<PurchaseOutcome> get outcomes => events.stream;
  @override
  Future<String?> price() async => onSale;
  @override
  Future<bool> owned() async => subscribed ?? (throw StateError('offline'));
  @override
  Future<void> buy() async => bought++;
}

void main() {
  late FakeHost host;
  late MediaEngine engine;
  late AppDatabase db;
  late ProjectRepository repo;
  late FakeStore store;

  setUp(() {
    host = FakeHost();
    engine = MediaEngine(host, listen: false);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProjectRepository(db);
    store = FakeStore();
  });

  Future<void> start(
    WidgetTester tester, {
    bool onboarded = true,
    bool adFree = false,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          mediaProvider.overrideWithValue(engine),
          adsProvider.overrideWithValue(null),
          adFreeStoreProvider.overrideWithValue(store),
          initialSettingsProvider.overrideWithValue(
            AppSettings(onboarded: onboarded, adFree: adFree),
          ),
        ],
        child: const FreeEditApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await db.close();
  }

  // Streams need real time, which widget tests don't have.
  Future<EditDoc> saved() async {
    final row = await db.select(db.projects).getSingle();
    return (await repo.load(row.id))!.doc;
  }

  Future<String> seed() async {
    const source = MediaSource(
      id: 's',
      uri: 'content://a',
      name: 'Trip.mp4',
      durationUs: 10000000,
      width: 1920,
      height: 1080,
      hasVideo: true,
      hasAudio: true,
    );
    return repo.create('Trip', const EditDoc().addMedia([source], () => 'c'));
  }

  testWidgets('welcome leads home once', (tester) async {
    await start(tester, onboarded: false);
    await tester.tap(find.text('Open FreeEdit'));
    await tester.pumpAndSettle();
    expect(find.text('Quick tools'), findsOneWidget);
    expect((await loadSettings(repo)).onboarded, true);
    await finish(tester);
  });

  testWidgets('pulling a page down does not distort it', (tester) async {
    await seed();
    await start(tester);
    final title = find.text('Recent projects');
    final before = tester.getRect(title);
    final drag = await tester.startGesture(tester.getCenter(title));
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(const Offset(0, 40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(StretchingOverscrollIndicator), findsNothing);
    expect(tester.getRect(title), before);
    await drag.up();
    await finish(tester);
  });

  testWidgets('new project opens, splits, undoes and autosaves', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.text('New project').first);
    await tester.pumpAndSettle();
    expect(find.text('Trip'), findsOneWidget);
    engine.onPreview(
      PreviewState(
        positionUs: 4000000,
        playing: false,
        buffering: false,
        ended: false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split'));
    await tester.pumpAndSettle();
    expect((await saved()).clips.map((c) => c.durationUs), [4000000, 6000000]);
    expect(host.plan!.clips, hasLength(2));
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect((await saved()).clips, hasLength(1));
    await finish(tester);
  });

  testWidgets('splitting at the edge explains why it can’t', (tester) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Move the playhead'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a cancelled tool leaves the edit alone', (tester) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Speed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speed'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('2×'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2×'));
    await tester.pumpAndSettle();
    expect(host.plan!.clips.single.speed, 2);
    await tester.tap(find.byTooltip('Close Speed'));
    await tester.pumpAndSettle();
    expect(host.plan!.clips.single.speed, 1);
    expect((await saved()).clips.single.speed, 1);
    await finish(tester);
  });

  testWidgets('the timeline keeps its place when a tool opens and closes', (
    tester,
  ) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    engine.onPreview(
      PreviewState(
        positionUs: 4000000,
        playing: false,
        buffering: false,
        ended: false,
      ),
    );
    await tester.pumpAndSettle();
    double left() =>
        tester.getTopLeft(find.bySemanticsLabel('Clip 1 of 1, 00:10.0')).dx;
    final before = left();
    await tester.tap(find.text('Trim'));
    await tester.pumpAndSettle();
    expect(left(), closeTo(before, 1));
    await tester.tap(find.byTooltip('Close Trim'));
    await tester.pumpAndSettle();
    expect(left(), closeTo(before, 1));
    await finish(tester);
  });

  testWidgets('a join can dissolve, and be undone', (tester) async {
    final id = await seed();
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/editor/$id');
    await tester.pumpAndSettle();
    engine.onPreview(
      PreviewState(
        positionUs: 4000000,
        playing: false,
        buffering: false,
        ended: false,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Transition between clips 1 and 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dissolve'));
    await tester.pumpAndSettle();
    expect(host.plan!.clips.map((c) => c.fadeUs), [0, 500000]);
    expect((await saved()).clips.last.fadeUs, 0);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).clips.last.fadeUs, 500000);
    expect((await saved()).durationUs, 9500000);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(host.plan!.clips.last.fadeUs, 0);
    await finish(tester);
  });

  Future<String> openNarration(WidgetTester tester) async {
    final id = await seed();
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=narration');
    await tester.pumpAndSettle();
    return id;
  }

  testWidgets('narration is made, added, changed and deleted', (tester) async {
    await openNarration(tester);
    await tester.enterText(find.byType(TextField).first, ' Hello there. ');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kiran'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    expect(host.spoken, [('Hello there.', 'b', 1.0)]);
    // The keyboard stays away so the controls can be seen.
    expect(tester.testTextInput.isVisible, false);
    expect(host.plan!.narrations.single.uri, 'file:///n1.wav');
    expect((await saved()).narrations, isEmpty);

    // Speech that no longer matches the text can't be added.
    await tester.enterText(find.byType(TextField).first, 'Hello again.');
    await tester.pumpAndSettle();
    expect(find.text('Add to project'), findsNothing);
    await tester.tap(find.text('Generate again'));
    await tester.pumpAndSettle();
    expect(host.released, ['file:///n1.wav']);
    await tester.tap(find.text('Add to project'));
    await tester.pumpAndSettle();
    final n = (await saved()).narrations.single;
    expect((n.text, n.voice, n.uri), ('Hello again.', 'b', 'file:///n2.wav'));
    expect(host.released, ['file:///n1.wav']);

    await tester.tap(find.text('Hello again.'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Delete narration'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete narration'));
    await tester.pumpAndSettle();
    expect((await saved()).narrations, isEmpty);
    // The file stays, so this can be undone.
    expect(host.released, ['file:///n1.wav']);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect((await saved()).narrations, hasLength(1));
    await finish(tester);
  });

  Future<void> writeNarration(WidgetTester tester) async {
    await start(tester);
    await tester.tap(find.text('Tools'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'speech');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Narration'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Hello there. Welcome!');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
  }

  testWidgets('narration is saved as audio without a project', (tester) async {
    await writeNarration(tester);
    expect(host.plan!.clips.single.uri, 'file:///n1.wav');
    await tester.tap(find.text('Save as audio'));
    await tester.pumpAndSettle();
    expect(host.savedSpeech, [('file:///n1.wav', 'Hello there.wav')]);
    expect(find.text('Saved to Music/FreeEdit.'), findsOneWidget);
    expect(await db.select(db.projects).get(), isEmpty);
    // Speech that no longer matches can't be saved, and leaves nothing behind.
    await tester.tap(find.text('Kiran'));
    await tester.pumpAndSettle();
    expect(find.text('Share audio'), findsNothing);
    await tester.tap(find.text('Generate again'));
    await tester.pumpAndSettle();
    expect(host.spoken.last.$2, 'b');
    expect(host.released, ['file:///n1.wav']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(host.released, ['file:///n1.wav', 'file:///n2.wav']);
    await finish(tester);
  });

  testWidgets('narration is added to a video', (tester) async {
    await writeNarration(tester);
    // Going back from the picker keeps everything.
    final files = host.picked;
    host.picked = [];
    await tester.tap(find.text('Add to a video'));
    await tester.pumpAndSettle();
    expect(find.text('Hello there. Welcome!'), findsOneWidget);
    host.picked = files;
    await tester.tap(find.text('Add to a video'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to project'));
    await tester.pumpAndSettle();
    expect((await saved()).narrations.single.uri, 'file:///n1.wav');
    expect(host.spoken, hasLength(1));
    expect(host.released, isEmpty);
    await finish(tester);
  });

  test('projects get different names', () async {
    for (final name in ['Trip', 'Trip', 'Beach', 'Trip']) {
      await repo.create(name, const EditDoc());
    }
    final names = [for (final p in await repo.watch().first) p.name];
    expect(names.toSet(), {'Trip', 'Trip 2', 'Trip 3', 'Beach'});
  });

  test('voices and saved speech get names', () {
    SpeechVoice voice(String id, [String? name, String language = 'en']) =>
        SpeechVoice(
          id: id,
          language: language,
          languageName: language,
          name: name,
        );
    expect(voiceNames([voice('b'), voice('a'), voice('c', null, 'hi')]), {
      'a': 'Robin',
      'b': 'Kiran',
      'c': 'Robin',
    });
    expect(voiceNames([voice('a', 'Eva'), voice('b', 'Eva')]).values, [
      'Eva',
      'Eva 2',
    ]);
    final many = voiceNames([for (var i = 10; i < 50; i++) voice('$i')]);
    expect(many.values.toSet(), hasLength(40));

    expect(narrationTitle(' Is A/B: good?\nYes. '), 'Is A B good');
    expect(narrationTitle('Hi. Today we cook.'), 'Hi. Today we cook');
    expect(narrationTitle('Version 2.5 is out. Try it.'), 'Version 2.5 is out');
    expect(narrationTitle('...'), 'Narration');
    expect(narrationTitle('नमस्ते दोस्तों।'), 'नमस्ते दोस्तों');
    expect(narrationTitle('a' * 90), hasLength(40));
    expect(
      narrationTitle('Today I will show you how to edit a video on a phone'),
      'Today I will show you how to edit',
    );
  });

  Future<void> openTool(WidgetTester tester, String tool) async {
    final id = await seed();
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=$tool');
    await tester.pumpAndSettle();
  }

  testWidgets('a tool has room however much is on the timeline', (
    tester,
  ) async {
    final id = await seed();
    final doc = (await saved()).copyWith(
      texts: const [TextItem(id: 't', text: 'Hi', startUs: 0, endUs: 2000000)],
      narrations: const [
        Narration(
          id: 'n',
          uri: 'file:///n.wav',
          text: 'Hello',
          voice: 'a',
          durationUs: 1000000,
          startUs: 0,
        ),
      ],
      marks: const [
        Mark(id: 'h', kind: MarkKind.blur, startUs: 0, endUs: 2000000),
        Mark(id: 'b', kind: MarkKind.box, startUs: 0, endUs: 2000000),
      ],
    );
    await repo.saveDoc(id, doc);
    await start(tester);
    // A common phone size, smaller than the one the other tests use.
    tester.view.devicePixelRatio = 3;
    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    for (final (tool, choice) in [
      ('hide', 'Pixels'),
      ('annotate', 'Arrow'),
      ('noise', 'Strong'),
      ('filters', 'Warm'),
    ]) {
      router.go('/home');
      await tester.pumpAndSettle();
      router.go('/editor/$id?tool=$tool');
      await tester.pumpAndSettle();
      expect(find.text(choice).hitTestable(), findsOneWidget, reason: tool);
    }
    await finish(tester);
  });

  testWidgets('a small shape can be moved and resized', (tester) async {
    final id = await seed();
    await repo.saveDoc(
      id,
      (await saved()).withCanvas(ratio: CanvasRatio.vertical),
    );
    await start(tester);
    tester.view.devicePixelRatio = 3;
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=annotate');
    await tester.pumpAndSettle();
    final picture = tester.getRect(find.byType(MarkOutline));
    final before = host.plan!.marks.single;
    final corner = Offset(
      picture.left + (before.x + before.w / 2) * picture.width,
      picture.top + (before.y + before.h / 2) * picture.height,
    );
    // From the middle, which is close to the corner here.
    expect((corner - picture.center).distance, lessThan(28));
    await tester.dragFrom(picture.center, const Offset(0, -40));
    await tester.pumpAndSettle();
    final moved = host.plan!.marks.single;
    expect(moved.h, before.h);
    expect(moved.y, lessThan(before.y));
    // Just outside the corner still resizes.
    await tester.dragFrom(corner + const Offset(8, -32), const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(host.plan!.marks.single.h, greaterThan(before.h));
    await finish(tester);
  });

  testWidgets('an area is hidden, moved, resized and undone', (tester) async {
    await openTool(tester, 'hide');
    var mark = host.plan!.marks.single;
    expect((mark.kind, mark.startUs, mark.endUs), ('blur', 0, 10000000));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Black'));
    await tester.pumpAndSettle();

    final picture = tester.getRect(find.byType(MarkOutline));
    await tester.dragFrom(picture.center, const Offset(-60, 0));
    await tester.pumpAndSettle();
    mark = host.plan!.marks.single;
    expect(mark.kind, 'black');
    expect(mark.x, lessThan(.45));
    expect(mark.w, .4);
    final corner = Offset(
      picture.left + (mark.x + mark.w / 2) * picture.width,
      picture.top + (mark.y + mark.h / 2) * picture.height,
    );
    await tester.dragFrom(corner, const Offset(40, 30));
    await tester.pumpAndSettle();
    final bigger = host.plan!.marks.single;
    expect(bigger.w, greaterThan(.42));
    expect(bigger.h, greaterThan(.22));
    // The top left corner did not move.
    expect(bigger.x - bigger.w / 2, closeTo(mark.x - mark.w / 2, 1e-9));
    expect(bigger.y - bigger.h / 2, closeTo(mark.y - mark.h / 2, 1e-9));

    await tester.ensureVisible(find.text('Add another area'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add another area'));
    await tester.pumpAndSettle();
    expect((await saved()).marks, isEmpty);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).marks.map((m) => m.kind), [
      MarkKind.black,
      MarkKind.blur,
    ]);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect((await saved()).marks, isEmpty);
    await finish(tester);
  });

  testWidgets('a part of the picture is chosen and kept', (tester) async {
    await openTool(tester, 'crop');
    await tester.ensureVisible(find.text('Choose a part to keep'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose a part to keep'));
    await tester.pumpAndSettle();
    final picture = tester.getRect(find.byType(MarkOutline));
    await tester.dragFrom(
      picture.bottomRight - const Offset(4, 4),
      Offset(-picture.width / 2, 0),
    );
    await tester.pumpAndSettle();
    // The whole picture stays visible while choosing.
    expect(host.plan!.clips.single.cropW, 1);
    await tester.ensureVisible(find.text('See the result'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('See the result'));
    await tester.pumpAndSettle();
    expect(host.plan!.clips.single.cropW, closeTo(.5, .1));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).clips.single.crop.w, closeTo(.5, .1));
    await finish(tester);
  });

  testWidgets('sound is levelled and faded for the whole project', (
    tester,
  ) async {
    await openTool(tester, 'sound');
    await tester.tap(find.text('Even out speech'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Slider).first, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(host.plan!.levelSpeech, true);
    expect(host.plan!.fadeInUs, greaterThan(1000000));
    expect((await saved()).levelSpeech, false);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).levelSpeech, true);
    await finish(tester);
  });

  testWidgets('a line is drawn, highlighted and removed', (tester) async {
    await openTool(tester, 'draw');
    final board = tester.getRect(find.byType(DrawingBoard));
    await tester.dragFrom(board.center, const Offset(60, 20));
    await tester.pumpAndSettle();
    // The app shows the open drawing, not the engine.
    expect(host.plan!.marks, isEmpty);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Highlighter'));
    await tester.pumpAndSettle();
    await tester.dragFrom(board.center, const Offset(-60, 0));
    await tester.pumpAndSettle();
    expect((await saved()).marks, isEmpty);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final drawing = (await saved()).marks.single;
    final [pen, marker] = drawing.strokes;
    // The box is as large as the lines, and they are where the finger was.
    expect(drawing.w, lessThan(.6));
    expect(drawing.x + (pen.points[0] - .5) * drawing.w, closeTo(.5, .01));
    expect(drawing.y + (pen.points[1] - .5) * drawing.h, closeTo(.5, .01));
    expect(pen.points.length, greaterThan(2));
    expect(marker.width, closeTo(pen.width * 4, 1e-9));
    expect(marker.color >> 24, 0x66);
    expect(host.plan!.marks.single.strokes, hasLength(2));

    await tester.tap(find.text('Drawing'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove last line'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove last line'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).marks.single.strokes, hasLength(1));
    await finish(tester);
  });

  Future<void> tapOn(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder chip(String label) => find.widgetWithText(ChoiceChip, label);

  /// Moves the slider under a label by some pixels.
  Future<void> slide(WidgetTester tester, String label, double dx) async {
    final slider = find.descendant(
      of: find.ancestor(
        of: find.text(label),
        matching: find.byType(LabeledSlider),
      ),
      matching: find.byType(Slider),
    );
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.drag(slider, Offset(dx, 0));
    await tester.pumpAndSettle();
  }

  void playhead(int us) => engine.onPreview(
    PreviewState(
      positionUs: us,
      playing: false,
      buffering: false,
      ended: false,
    ),
  );

  testWidgets('the eraser removes a touched line only', (tester) async {
    await openTool(tester, 'draw');
    final board = tester.getRect(find.byType(DrawingBoard));
    for (final y in [.25, .75]) {
      await tester.dragFrom(
        board.topLeft + Offset(board.width * .3, board.height * y),
        Offset(board.width * .4, 0),
      );
      await tester.pumpAndSettle();
    }
    await tapOn(tester, chip('Eraser'));
    await tester.dragFrom(
      board.center + Offset(0, board.height * .1),
      Offset(0, board.height * .3),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final left = (await saved()).marks.single;
    expect(left.strokes, hasLength(1));
    expect(left.y, closeTo(.25, .02));
    await finish(tester);
  });

  testWidgets('a box joins a drawing and is filled with it', (tester) async {
    final id = await seed();
    await repo.saveDoc(
      id,
      (await saved()).copyWith(
        marks: const [
          Mark(id: 'b', kind: MarkKind.box, startUs: 0, endUs: 4000000, x: .2),
          Mark(
            id: 'd',
            kind: MarkKind.drawing,
            startUs: 0,
            endUs: 3000000,
            x: .8,
            strokes: [
              Stroke([0, 0, 1, 1], .02, 0xFFFFFFFF),
            ],
          ),
        ],
      ),
    );
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=draw');
    await tester.pumpAndSettle();
    expect(find.text('Fill'), findsNothing);
    await tapOn(tester, find.text('Box at 00:00'));
    await tapOn(tester, chip('Color'));
    await tapOn(tester, find.text('Apply'));
    final group = (await saved()).marks.single;
    expect((group.kind, group.strokes.length), (MarkKind.drawing, 2));
    expect((group.fill, group.endUs), (0xFFFACC15, 4000000));
    await finish(tester);
  });

  testWidgets('any color can be chosen', (tester) async {
    await openTool(tester, 'annotate');
    await tapOn(tester, chip('Other…'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Color code'),
      '12ab',
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Color code'),
      '12ab34',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use color'));
    await tester.pumpAndSettle();
    expect(host.plan!.marks.single.color, 0xFF12AB34);
    expect(tester.widget<ChoiceChip>(chip('Other…')).selected, true);
    await finish(tester);
  });

  testWidgets('a ready-made shape is turned, faded and duplicated', (
    tester,
  ) async {
    await openTool(tester, 'annotate');
    await tapOn(tester, find.widgetWithText(ActionChip, 'Success'));
    var mark = host.plan!.marks.single;
    expect((mark.kind, mark.color), ('icon', 0xFF22C55E));
    await tapOn(tester, find.widgetWithText(ActionChip, 'Step'));
    expect(host.plan!.marks.single.text, 'Step 1');
    expect(find.widgetWithText(TextFormField, 'Step 1'), findsOne);
    await slide(tester, 'Opacity', -120);
    await slide(tester, 'Rotation', 60);
    mark = host.plan!.marks.single;
    expect(mark.opacity, lessThan(1));
    expect(mark.rotation, greaterThan(0));
    await tapOn(tester, chip('Move'));
    await slide(tester, 'Size at the end', 100);
    expect(host.plan!.marks.single.zoomTo, greaterThan(1));
    await tapOn(tester, find.text('Duplicate'));
    await tapOn(tester, find.text('Apply'));
    final [first, second] = (await saved()).marks;
    expect(second.id, isNot(first.id));
    expect((second.text, second.rotation), (first.text, first.rotation));
    expect(second.x, isNot(first.x));
    await finish(tester);
  });

  testWidgets('a text gets a font and a box, and its look is copied', (
    tester,
  ) async {
    final id = await seed();
    await repo.saveDoc(
      id,
      (await saved()).copyWith(
        texts: const [
          TextItem(id: 'a', text: 'One', startUs: 0, endUs: 2000000),
          TextItem(id: 'b', text: 'Two', startUs: 3000000, endUs: 6000000),
        ],
      ),
    );
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tapOn(tester, chip('Typewriter'));
    await tapOn(tester, chip('Light'));
    var text = host.plan!.texts.first;
    expect((text.font, text.box), ('mono', 'light'));
    expect(text.color, 0xFF171717, reason: 'white can’t be read on white');
    await tapOn(tester, find.text('Move or grow over time'));
    expect(host.plan!.texts.first.zoomTo, greaterThan(1));
    await tapOn(tester, find.text('Copy style'));
    await tapOn(tester, find.text('Apply'));
    // Its message would cover what is tapped next.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    playhead(3000000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Two'));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Paste style'));
    await tapOn(tester, find.text('Duplicate'));
    await tapOn(tester, find.text('Apply'));
    final texts = (await saved()).texts;
    expect(texts.map((t) => t.text), ['One', 'Two', 'Two']);
    expect(texts.map((t) => t.font), everyElement(TextFont.mono));
    await finish(tester);
  });

  testWidgets('all captions change their look together', (tester) async {
    final id = await seed();
    await repo.saveDoc(
      id,
      (await saved()).copyWith(
        texts: [
          for (final (i, w) in ['One', 'Two'].indexed)
            TextItem(
              id: w,
              text: w,
              startUs: i * 3000000,
              endUs: i * 3000000 + 2000000,
              y: .9,
              isCaption: true,
            ),
        ],
      ),
    );
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=subtitles');
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Look of all captions'));
    await tapOn(tester, chip('Top'));
    await tapOn(tester, chip('Yellow'));
    await tapOn(tester, find.text('Done'));
    await tapOn(tester, find.text('Apply'));
    final captions = (await saved()).texts;
    expect(captions.map((c) => (c.text, c.y, c.color)), [
      ('One', .12, 0xFFFACC15),
      ('Two', .12, 0xFFFACC15),
    ]);
    await finish(tester);
  });

  testWidgets('screen readers can change a slider', (tester) async {
    final handle = tester.ensureSemantics();
    var value = 50.0, ended = 0.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (_, set) => LabeledSlider(
              label: 'Size',
              value: value,
              min: 0,
              max: 100,
              divisions: 10,
              format: (v) => '${v.round()}%',
              onChanged: (v) => set(() => value = v),
              onChangeEnd: (v) => ended = v,
            ),
          ),
        ),
      ),
    );
    final slider = find.semantics.byAction(SemanticsAction.increase);
    expect(
      slider,
      isSemantics(
        label: 'Size',
        value: '50%',
        increasedValue: '60%',
        decreasedValue: '40%',
        isSlider: true,
      ),
    );
    tester.semantics.increase(slider);
    await tester.pump();
    expect((value, ended), (60, 60));
    handle.dispose();
  });

  group('on the timeline', () {
    Future<void> open(WidgetTester tester, EditDoc Function(EditDoc) f) async {
      final id = await seed();
      await repo.saveDoc(id, f(await saved()));
      await start(tester);
      await tester.tap(find.text('Trip'));
      await tester.pumpAndSettle();
    }

    const text = TextItem(id: 'a', text: 'One', startUs: 0, endUs: 2000000);

    // 48 pixels are a second.
    testWidgets('a held text is moved', (tester) async {
      await open(tester, (d) => d.copyWith(texts: const [text]));
      final hold = await tester.startGesture(
        tester.getCenter(find.text('One')),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await hold.moveBy(const Offset(72, 0));
      await tester.pump();
      expect((await saved()).texts.single.startUs, 0, reason: 'still held');
      await hold.up();
      await tester.pumpAndSettle();
      final moved = (await saved()).texts.single;
      expect(moved.startUs, closeTo(1500000, 30000));
      expect(moved.endUs - moved.startUs, 2000000);
      await tester.tap(find.byTooltip('Undo'));
      await tester.pumpAndSettle();
      expect((await saved()).texts.single.startUs, 0);
      await finish(tester);
    });

    testWidgets('things at the same time don’t cover each other', (
      tester,
    ) async {
      await open(
        tester,
        (d) => d.copyWith(
          marks: const [
            Mark(id: 'a', kind: MarkKind.box, startUs: 0, endUs: 3000000),
            Mark(id: 'b', kind: MarkKind.arrow, startUs: 0, endUs: 4000000),
            Mark(
              id: 'c',
              kind: MarkKind.icon,
              startUs: 3000000,
              endUs: 5000000,
            ),
          ],
        ),
      );
      double top(String label) => tester.getTopLeft(find.text(label)).dy;
      expect(top('Arrow'), greaterThan(top('Box')));
      expect(top('Icon'), top('Box'));
      await tester.tap(find.text('Arrow'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Close Annotate'), findsOne);
      await finish(tester);
    });

    testWidgets('an edge is dragged and sticks to the playhead', (
      tester,
    ) async {
      await open(tester, (d) => d.copyWith(texts: const [text]));
      playhead(1000000);
      await tester.pumpAndSettle();
      final box = tester.getRect(
        find
            .ancestor(of: find.text('One'), matching: find.byType(Material))
            .first,
      );
      final drag = await tester.startGesture(
        box.centerRight - const Offset(6, 0),
      );
      for (var i = 0; i < 9; i++) {
        await drag.moveBy(const Offset(-5, 0));
        await tester.pump();
      }
      await drag.up();
      await tester.pumpAndSettle();
      final cut = (await saved()).texts.single;
      expect((cut.startUs, cut.endUs), (0, 1000000));
      await finish(tester);
    });

    testWidgets('a zoom stops at the next one', (tester) async {
      await open(
        tester,
        (d) => d.copyWith(
          zooms: const [
            Zoom(id: 'a', startUs: 0, endUs: 2000000),
            Zoom(id: 'b', startUs: 3000000, endUs: 4000000, scale: 2),
          ],
        ),
      );
      final hold = await tester.startGesture(
        tester.getCenter(find.text('Zoom 1.5×')),
      );
      await tester.pump(const Duration(milliseconds: 700));
      await hold.moveBy(const Offset(150, 0));
      await hold.up();
      await tester.pumpAndSettle();
      final zoom = (await saved()).zooms.first;
      expect((zoom.id, zoom.startUs, zoom.endUs), ('a', 1000000, 3000000));
      await finish(tester);
    });
  });

  testWidgets('a zoom is copied to the time after it', (tester) async {
    await openTool(tester, 'zoom');
    await slide(tester, 'Time to move closer and back', 200);
    await tapOn(tester, find.text('Duplicate'));
    await tapOn(tester, find.text('Apply'));
    final [a, b] = (await saved()).zooms;
    expect((b.startUs, b.endUs), (a.endUs, a.endUs * 2));
    expect(a.easeUs, greaterThan(kZoomEaseUs));
    expect(b.easeUs, a.easeUs);
    await finish(tester);
  });

  testWidgets('a part of a clip is sped up', (tester) async {
    await openTool(tester, 'speed');
    playhead(3000000);
    await tapOn(tester, chip('A part of it'));
    await tapOn(tester, chip('2×'));
    expect(host.plan!.clips.map((c) => c.speed), [1, 2, 1]);
    expect(
      find.text('This part is too short to change its speed.'),
      findsNothing,
    );
    await tapOn(tester, find.text('Apply'));
    expect((await saved()).clips.map((c) => (c.inUs, c.outUs)), [
      (0, 3000000),
      (3000000, 5000000),
      (5000000, 10000000),
    ]);
    await finish(tester);
  });

  testWidgets('a part of a clip is muted, and that is removed again', (
    tester,
  ) async {
    await openTool(tester, 'volume');
    playhead(3000000);
    await tapOn(tester, chip('A part of it'));
    await tapOn(tester, find.text('Mute'));
    expect(host.plan!.clips.single.envelope, isNotEmpty);
    await tapOn(tester, find.text('Apply'));
    final level = (await saved()).clips.single.levels.single;
    expect((level.startUs, level.endUs, level.volume), (3000000, 5000000, 0));
    await tapOn(tester, find.text('Volume'));
    expect(find.text('00:03.0 – 00:05.0 · Muted'), findsOne);
    await tapOn(tester, find.byTooltip('Remove this change'));
    await tapOn(tester, find.text('Apply'));
    expect((await saved()).clips.single.levels, isEmpty);
    await finish(tester);
  });

  testWidgets('a part is cut out after listening to the result', (
    tester,
  ) async {
    await openTool(tester, 'trim');
    playhead(4000000);
    await tester.tap(find.byTooltip('Close Trim'));
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Cut a part'));
    expect(find.text('Cut 00:02.0'), findsOne);
    await tapOn(tester, chip('Result'));
    expect(host.plan!.clips, hasLength(2));
    await tapOn(tester, chip('Choose the part'));
    expect(host.plan!.clips, hasLength(1));
    await tapOn(tester, find.text('Cut 00:02.0'));
    expect((await saved()).clips.map((c) => (c.inUs, c.outUs)), [
      (0, 4000000),
      (6000000, 10000000),
    ]);
    await finish(tester);
  });

  testWidgets('only the camera’s part of the background changes', (
    tester,
  ) async {
    await openTool(tester, 'background');
    await tapOn(tester, chip('Picture'));
    await tapOn(tester, chip('Forest'));
    await tapOn(tester, chip('In one part'));
    final area = host.plan!.background!;
    expect(area.uri, 'freeedit-asset:forest');
    expect(area.areaX + area.areaW, closeTo(1, 1e-9));
    await tester.dragFrom(
      tester.getCenter(find.byType(MarkOutline)),
      const Offset(-4000, -4000),
    );
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Apply'));
    final saved_ = (await saved()).background!.area!;
    expect((saved_.x, saved_.y), (0, 0));
    await finish(tester);
  });

  testWidgets('pauses are cut from every clip', (tester) async {
    final id = await seed();
    await repo.saveDoc(id, (await saved()).splitAt(5000000));
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=silence');
    await tester.pumpAndSettle();
    expect(find.textContaining('found ·'), findsOne);
    final all = tester.widget<Text>(find.textContaining('found ·')).data!;
    await tapOn(tester, chip('Careful'));
    final careful = tester.widget<Text>(find.textContaining('found ·')).data!;
    expect(careful, isNot(all));
    expect(chip('All 2 clips'), findsOne);
    await finish(tester);
  });

  testWidgets('a logo and a callout are added', (tester) async {
    await openTool(tester, 'annotate');
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    host.picked = [
      PickedFile(uri: 'file:///logo.png', name: 'l', width: 200, height: 100),
    ];
    await tap(find.widgetWithText(ChoiceChip, 'Image'));
    var mark = host.plan!.marks.single;
    expect((mark.kind, mark.uri), ('image', 'file:///logo.png'));
    // The picture keeps its shape on a 16:9 canvas.
    expect(mark.w * 1920 / (mark.h * 1080), closeTo(2, 1e-9));
    await tap(find.widgetWithText(ChoiceChip, 'Callout'));
    await tester.enterText(find.byType(TextFormField).first, 'Look');
    await tester.pumpAndSettle();
    await tap(find.widgetWithText(ChoiceChip, 'Fade'));
    mark = host.plan!.marks.single;
    expect((mark.kind, mark.text, mark.fades), ('callout', 'Look', true));
    await tap(find.text('Apply'));
    expect((await saved()).marks.single.text, 'Look');
    await finish(tester);
  });

  testWidgets('a backdrop is added, and hidden while placing shapes', (
    tester,
  ) async {
    await openTool(tester, 'backdrop');
    await tester.tap(find.text('Put the video on a backdrop'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'White'));
    await tester.pumpAndSettle();
    expect(host.plan!.backdrop!.color, 0xFFFFFFFF);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).backdrop!.color, 0xFFFFFFFF);
    await tester.ensureVisible(find.text('Hide'));
    await tester.tap(find.text('Hide'));
    await tester.pumpAndSettle();
    expect(host.plan!.backdrop, null);
    await tester.tap(find.byTooltip('Close Hide an area'));
    await tester.pumpAndSettle();
    expect(host.plan!.backdrop, isNotNull);
    await finish(tester);
  });

  testWidgets('a project is saved as a file and opened again', (tester) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Projects').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save as a file'));
    await tester.pumpAndSettle();
    final file = host.projectFile!;
    expect(file.name, endsWith('.freeedit'));
    // Where the media was is nobody else's business.
    expect(file.header, isNot(contains(file.uris.first)));

    await tester.tap(find.byTooltip('Open a project file'));
    await tester.pumpAndSettle();
    final rows = await db.select(db.projects).get();
    expect(rows, hasLength(2));
    expect(rows.last.doc, contains('file:///own0'));
    expect(find.text('Trim'), findsOneWidget);
    await finish(tester);
  });

  test('a project file can only use its own media', () {
    final doc = const EditDoc().addMedia([
      const MediaSource(
        id: 's',
        uri: 'content://mine',
        name: 'a.mp4',
        durationUs: 5000000,
        width: 100,
        height: 100,
        hasVideo: true,
        hasAudio: true,
      ),
    ], () => 'c');
    final header = encodeProject('A', doc, ['content://mine']);
    expect(
      decodeProject(header, ['file:///b']).doc.sources.single.uri,
      'file:///b',
    );
    for (final uri in ['file:///data/app/db', 'file:1', 'file:-1']) {
      expect(
        () => decodeProject(header.replaceAll('file:0', uri), ['file:///b']),
        throwsFormatException,
      );
    }
    expect(() => decodeProject('{}', const []), throwsFormatException);
  });

  testWidgets('a presenter is picked, placed and applied', (tester) async {
    await openTool(tester, 'presenter');
    await tester.tap(find.text('Choose a video'));
    await tester.pumpAndSettle();
    final first = host.plan!.presenter!;
    expect(first.x + first.w / 2, closeTo(.97, .001));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Circle'));
    await tester.pumpAndSettle();
    final round = host.plan!.presenter!;
    expect(round.w * host.plan!.width, closeTo(round.h * host.plan!.height, 1));
    expect(round.radius, .5);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).presenter!.effect, PresenterEffect.remove);
    await finish(tester);
  });

  testWidgets('turning the phone keeps what isn’t applied yet', (tester) async {
    addTearDown(tester.view.reset);
    await openTool(tester, 'presenter');
    await tester.tap(find.text('Choose a video'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Circle'));
    await tester.pumpAndSettle();
    final upright = tester.view.physicalSize;
    for (final size in [upright.flipped, upright]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('Choose a video'), findsNothing);
    }
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).presenter!.shape, PresenterShape.circle);
    await finish(tester);
  });

  testWidgets('playing at the end starts over', (tester) async {
    await openTool(tester, 'backdrop');
    await tester.tap(find.byTooltip('Close Backdrop'));
    await tester.pumpAndSettle();
    final total = (await saved()).durationUs;
    for (final (at, seeks) in [
      (total ~/ 2, <int>[]),
      (total - 1, [0]),
    ]) {
      engine.onPreview(
        PreviewState(
          positionUs: at,
          playing: false,
          buffering: false,
          ended: false,
        ),
      );
      await tester.pumpAndSettle();
      host.seeks.clear();
      await tester.tap(find.byIcon(Icons.play_arrow));
      expect(host.seeks, seeks);
    }
    await finish(tester);
  });

  testWidgets('the background is blurred or gets a color', (tester) async {
    await openTool(tester, 'background');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Blur'));
    await tester.pumpAndSettle();
    expect(host.plan!.background!.mode, 'blur');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Color'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'White'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).background!.color, 0xFFFFFFFF);
    await finish(tester);
  });

  testWidgets('a zoom is added, moved and applied', (tester) async {
    await openTool(tester, 'zoom');
    // The preview shows the whole picture while choosing the area.
    expect(host.plan!.zooms, isEmpty);
    final picture = tester.getRect(find.byType(MarkOutline));
    await tester.dragFrom(picture.center, const Offset(-300, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Result'));
    await tester.pumpAndSettle();
    final zoom = host.plan!.zooms.single;
    expect((zoom.scale, zoom.startUs, zoom.endUs), (1.5, 0, 3000000));
    expect(zoom.x, closeTo(1 / 3, .001));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).zooms, hasLength(1));
    await tester.tap(find.text('Zoom 1.5×'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Delete zoom'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete zoom'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).zooms, isEmpty);
    await finish(tester);
  });

  testWidgets('an arrow is added, then opened from the timeline', (
    tester,
  ) async {
    await openTool(tester, 'annotate');
    expect(host.plan!.marks.single.kind, 'arrow');
    await tester.ensureVisible(find.text('↙'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('↙'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final m = (await saved()).marks.single;
    expect((m.left, m.down, m.endUs), (true, true, 3000000));
    await tester.tap(find.text('Arrow'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Delete shape'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete shape'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect((await saved()).marks, isEmpty);
    await finish(tester);
  });

  TextField field(WidgetTester tester, String label) => tester
      .widgetList<TextField>(find.byType(TextField))
      .firstWhere((f) => f.decoration?.labelText == label);
  Finder fieldAt(WidgetTester tester, String label) =>
      find.byWidget(field(tester, label));

  testWidgets('a caption is written, timed, previewed and saved', (
    tester,
  ) async {
    await openTool(tester, 'subtitles');
    // A common phone size with the keyboard open.
    tester.view.devicePixelRatio = 3;
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await tester.tap(find.text('Add caption'));
    await tester.pumpAndSettle();
    expect(fieldAt(tester, 'Text').hitTestable(), findsOneWidget);
    await tester.enterText(fieldAt(tester, 'Text'), 'Hello');
    await tester.pumpAndSettle();
    expect(host.plan!.texts.single.text, 'Hello');
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    await tester.enterText(fieldAt(tester, 'Disappears'), '00:04.0');
    await tester.enterText(fieldAt(tester, 'Appears'), '00:01.5');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('00:01.5 – 00:04.0'), findsOneWidget);
    expect((await saved()).texts, isEmpty);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final c = (await saved()).texts.single;
    expect(
      (c.text, c.startUs, c.endUs, c.isCaption),
      ('Hello', 1500000, 4000000, true),
    );
    // A tap in the timeline goes straight to that caption.
    await tester.tap(find.text('Hello').last);
    await tester.pumpAndSettle();
    expect(find.text('Delete caption'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('leaving with an unapplied caption asks first', (tester) async {
    await openTool(tester, 'subtitles');
    await tester.tap(find.text('Add caption'));
    await tester.pumpAndSettle();
    await tester.enterText(fieldAt(tester, 'Text'), 'Hello');
    await tester.pumpAndSettle();
    // Back goes from the caption to the list, then asks.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Add caption'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Hello'), findsWidgets);
    await tester.tap(find.byTooltip('Close Subtitles'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Split'), findsOneWidget);
    expect(host.plan!.texts, isEmpty);
    expect((await saved()).texts, isEmpty);
    await finish(tester);
  });

  testWidgets('leaving text or a moved shape asks first', (tester) async {
    await openTool(tester, 'annotate');
    // The shape a new tool starts with is no loss.
    await tester.tap(find.byTooltip('Close Annotate'));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsNothing);
    expect(find.text('Split'), findsOneWidget);

    await tester.tap(find.text('Add text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Title');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('importing captions asks before replacing', (tester) async {
    host.srt = '1\n00:00:01,000 --> 00:00:02,000\nNew\n';
    final id = await seed();
    await repo.saveDoc(
      id,
      (await saved()).copyWith(
        texts: const [
          TextItem(
            id: 't',
            text: 'Old',
            startUs: 0,
            endUs: 2000000,
            isCaption: true,
          ),
        ],
      ),
    );
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=subtitles');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import SRT'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Old'), findsOneWidget);
    await tester.tap(find.text('Import SRT'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace'));
    await tester.pumpAndSettle();
    expect(host.plan!.texts.map((t) => t.text), ['New']);
    await finish(tester);
  });

  testWidgets('the toolbar hints that it scrolls', (tester) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    // The test font is twice as wide as the real one.
    tester.platformDispatcher.textScaleFactorTestValue = .5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final width in [320.0, 360.0, 393.0, 412.0, 600.0]) {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      await tester.pumpAndSettle();
      final cut = [
        for (final e
            in find
                .ancestor(
                  of: find.byType(Icon),
                  matching: find.byWidgetPredicate(
                    (w) => w is ConstrainedBox && w.constraints.minHeight == 60,
                  ),
                )
                .evaluate())
          tester.getRect(find.byElementPredicate((x) => x == e)),
      ].where((r) => r.left < width && r.right > width + 8);
      expect(cut, hasLength(1), reason: '$width');
    }
    await finish(tester);
  });

  test('files without a real name are numbered', () {
    MediaSource file(String id, String name, bool video) => MediaSource(
      id: id,
      uri: id,
      name: name,
      durationUs: 1000000,
      width: 0,
      height: 0,
      hasVideo: video,
      hasAudio: true,
    );
    final a = file('a', '54814.mp4', true), b = file('b', 'Trip.mp4', true);
    final c = file('c', '7', true), d = file('d', '8.m4a', false);
    final doc = EditDoc(sources: [a, b, c, d]);
    expect([a, b, c, d].map(doc.sourceLabel), [
      'Video 1',
      'Trip.mp4',
      'Video 3',
      'Audio 1',
    ]);
  });

  testWidgets('tiles are buttons, and the phone’s bars match', (tester) async {
    final handle = tester.ensureSemantics();
    await seed();
    await start(tester);
    for (final name in ['Trim', 'Trip']) {
      expect(
        tester.getSemantics(find.text(name).first).flagsCollection.isButton,
        true,
        reason: name,
      );
    }
    handle.dispose();
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    final bars = SystemChrome.latestStyle!;
    expect(bars.systemNavigationBarIconBrightness, Brightness.light);
    expect(bars.systemNavigationBarContrastEnforced, false);
    await finish(tester);
  });

  testWidgets('narration that is not added is thrown away', (tester) async {
    await openNarration(tester);
    await tester.enterText(find.byType(TextField).first, 'Hi');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close Narration'));
    await tester.pumpAndSettle();
    expect(host.released, isEmpty);
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(host.released, ['file:///n1.wav']);
    expect(host.plan!.narrations, isEmpty);
    await finish(tester);
  });

  testWidgets('narration explains a phone without voices', (tester) async {
    host.installed = [];
    await openNarration(tester);
    expect(find.text('Open voice settings'), findsOneWidget);
    expect(find.text('Generate'), findsNothing);
    await finish(tester);
  });

  testWidgets('noise removal can be compared, applied and undone', (
    tester,
  ) async {
    final id = await seed();
    await start(tester);
    GoRouter.of(tester.element(find.byType(Scaffold).first))
        .go('/editor/$id?tool=noise');
    await tester.pumpAndSettle();
    double? kept() => host.plan!.clips.single.noiseKept;
    expect(kept(), closeTo(.126, .001));
    await tester.tap(find.widgetWithText(ChoiceChip, 'Original'));
    await tester.pumpAndSettle();
    expect(kept(), null);
    await tester.tap(find.text('Strongest'));
    await tester.pumpAndSettle();
    expect(kept(), 0);
    // Applying while the original is playing still applies the cleaning.
    await tester.tap(find.widgetWithText(ChoiceChip, 'Original'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(kept(), 0);
    expect((await saved()).clips.single.noise, NoiseRemoval.strongest);
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(kept(), null);
    await finish(tester);
  });

  testWidgets('silence removal cuts the chosen sections', (tester) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Silence'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Silence'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Remove 1 section'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove 1 section'));
    await tester.pumpAndSettle();
    final doc = await saved();
    expect(doc.clips, hasLength(2));
    expect(doc.durationUs, 10000000 - 1800000);
    await finish(tester);
  });

  testWidgets('a change that can’t be saved is kept, and can be retried', (
    tester,
  ) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await db.customStatement(
      'CREATE TRIGGER full BEFORE UPDATE ON projects '
      "BEGIN SELECT RAISE(ABORT, 'full'); END",
    );
    final editor =
        ProviderScope.containerOf(tester.element(find.byTooltip('Undo'))).read(
          editorProvider((await db.select(db.projects).getSingle()).id)
              .notifier,
        );
    editor.apply(editor.state.doc.splitAt(4000000));
    await tester.pumpAndSettle();
    expect(find.text('Changes could not be saved. Please retry.'), findsOne);
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(find.text('Save failed. Retry before exporting.'), findsOne);
    expect((await saved()).clips, hasLength(1));

    await db.customStatement('DROP TRIGGER full');
    await tester.tap(find.byTooltip('Retry saving changes'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Retry saving changes'), findsNothing);
    expect((await saved()).clips, hasLength(2));
    await finish(tester);
  });

  test('media a project uses is never let go', () async {
    await seed();
    expect(await repo.unused(['content://a', 'content://b']), ['content://b']);
    await db.close();
  });

  testWidgets('unreadable media is named and released', (tester) async {
    host.unreadable = {'content://a'};
    await start(tester);
    await tester.tap(find.text('New project').first);
    await tester.pump(const Duration(seconds: 1));
    expect(
      find.textContaining('Trip.mp4: This can’t be opened.'),
      findsOneWidget,
    );
    expect(host.released, ['content://a']);
    await finish(tester);
  });

  testWidgets('lost media can be found again', (tester) async {
    await seed();
    host.lost = {'content://a'};
    host.picked = [PickedFile(uri: 'content://b', name: 'Trip.mp4')];
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    expect(find.text('Some media can’t be found'), findsOneWidget);
    await tester.tap(find.text('Find'));
    await tester.pumpAndSettle();
    expect((await saved()).sources.single.uri, 'content://b');
    expect(find.text('Split'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('export runs to success and failure is recoverable', (
    tester,
  ) async {
    await seed();
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(host.posters, [isNot('content://out')]);
    await tester.tap(find.text('Export video'));
    await tester.pump();
    await tester.pump();
    final id = host.export!.jobId;
    expect(host.export!.fileName, 'Trip.mp4');
    engine.onExport(
      ExportEvent(jobId: 'old', phase: ExportPhase.failed, message: 'no'),
    );
    engine.onExport(
      ExportEvent(jobId: id, phase: ExportPhase.encoding, progress: .68),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('68%'), findsOneWidget);
    final slot = find.descendant(
      of: find.byType(ExportScreen),
      matching: find.byType(NativeAdSlot, skipOffstage: false),
      skipOffstage: false,
    );
    expect(slot, findsNothing);
    engine.onExport(
      ExportEvent(jobId: id, phase: ExportPhase.failed, message: 'Disk full.'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Your project is safe'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export video'));
    await tester.pump();
    await tester.pump();
    engine.onExport(
      ExportEvent(
        jobId: host.export!.jobId,
        phase: ExportPhase.done,
        outputUri: 'content://out',
        width: 1920,
        height: 1080,
        durationUs: 10000000,
        sizeBytes: 5000000,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Saved to your phone'), findsOneWidget);
    expect(host.posters.last, 'content://out');
    // An ad may only appear below the buttons, once the file is saved.
    expect(slot, findsOneWidget);
    expect(
      tester.getTopLeft(slot).dy,
      greaterThan(tester.getBottomLeft(find.text('Share')).dy),
    );
    await tester.tap(find.text('Back to projects'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Sort projects'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('an export that outlived the app is shown again', (tester) async {
    final id = await seed();
    host.status = ExportStatus(
      projectId: id,
      audioOnly: false,
      wav: false,
      event: ExportEvent(jobId: 'j', phase: ExportPhase.encoding, progress: .4),
    );
    await start(tester);
    expect(find.text('40%'), findsOneWidget);
    engine.onExport(
      ExportEvent(
        jobId: 'j',
        phase: ExportPhase.done,
        outputUri: 'content://out',
        width: 1920,
        height: 1080,
        durationUs: 10000000,
        sizeBytes: 5000000,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Saved to your phone'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Quick tools'), findsOneWidget);
    expect(host.status, null);
    await finish(tester);
  });

  testWidgets('export is blocked when storage is short', (tester) async {
    await seed();
    host.free = 1000;
    await start(tester);
    await tester.tap(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Export'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not enough storage'), findsOneWidget);
    await tester.tap(find.text('Export video'));
    expect(host.export, null);
    await finish(tester);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('screens fit a small phone at text size $scale', (
      tester,
    ) async {
      await seed();
      await start(tester);
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      for (final tab in ['Tools', 'Projects', 'Home']) {
        await tester.tap(find.text(tab).last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), null, reason: tab);
      }
      await tester.scrollUntilVisible(
        find.text('Trip'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trip'));
      await tester.pumpAndSettle();
      final problem = tester.takeException();
      if (problem is FlutterError) debugPrint(problem.toStringDeep());
      expect(problem, null, reason: 'editor');
      await finish(tester);
    });
  }

  for (final (size, scale, keyboard) in [
    (const Size(320, 568), 1.0, 0.0),
    (const Size(320, 568), 2.0, 0.0),
    (const Size(360, 740), 1.0, 300.0),
    (const Size(740, 360), 1.0, 0.0),
    (const Size(1280, 800), 1.0, 0.0),
  ]) {
    testWidgets('every tool fits $size, text $scale, keyboard $keyboard', (
      tester,
    ) async {
      final id = await seed();
      await start(tester);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
      for (final tool in Tool.values) {
        router.go(
          tool.opensExport
              ? '/export/$id?tool=${tool.name}'
              : '/editor/$id?tool=${tool.name}',
        );
        await tester.pumpAndSettle();
        final problem = tester.takeException();
        if (problem is FlutterError) debugPrint(problem.toStringDeep());
        expect(problem, null, reason: tool.name);
        router.go('/home');
        await tester.pumpAndSettle();
      }
      await finish(tester);
    });
  }

  testWidgets('tap targets are labelled and large enough', (tester) async {
    final handle = tester.ensureSemantics();
    await seed();
    await start(tester);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    handle.dispose();
    await finish(tester);
  });

  testWidgets('settings name the version and every licence', (tester) async {
    registerLicenses();
    await start(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Version 1.2.0 (7)'), 200);
    // Neither has an address until the owner gives one.
    expect(find.text('Privacy policy'), findsNothing);
    expect(find.text('Contact support'), findsNothing);
    await finish(tester);

    final names = <String>{
      await for (final l in LicenseRegistry.licenses) ...l.packages,
    };
    expect(
      names,
      containsAll([
        'DeepFilterNet3 (noise removal model)',
        'AndroidX Media3',
        'Kotlin',
        'Checker Framework',
      ]),
    );
  });

  test('a support email names only the app version', () {
    expect(
      supportLink('help@example.com', '1.2.0 (7)'),
      'mailto:help@example.com?subject=FreeEdit%201.2.0%20(7)',
    );
  });

  test('deleting a project only releases media nobody else uses', () async {
    final id = await seed();
    await repo.duplicate(id);
    expect(await repo.delete(id), isEmpty);
    final copy = (await db.select(db.projects).get()).single;
    expect(await repo.delete(copy.id), ['content://a']);
    await db.close();
  });

  test('projects get a readable name', () {
    final now = DateTime(2026, 12, 25);
    expect(projectTitle('Trip.final.mp4', now), 'Trip.final');
    expect(projectTitle('1000018', now), 'Project 25 Dec');
    expect(projectTitle('1000018.mp4', now), 'Project 25 Dec');
  });

  test('file names are safe', () {
    expect(safeFileName('a/b: "c"?'), 'a b c');
    expect(safeFileName('...'), 'FreeEdit');
    expect(safeFileName('यात्रा 🎬'), 'यात्रा 🎬');
  });

  Future<void> openSettings(WidgetTester tester) async {
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go('/settings');
    await tester.pumpAndSettle();
  }

  testWidgets('settings share the app and open its Play page', (tester) async {
    final opened = <String>[];
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (
      call,
    ) async {
      opened.add((call.arguments as Map)['url'] as String);
      return true;
    });
    await start(tester);
    await openSettings(tester);
    await tester.scrollUntilVisible(find.text('Rate FreeEdit'), 200);
    await tester.tap(find.text('Share FreeEdit'));
    await tester.pumpAndSettle();
    expect(host.shared.single, contains(kPlayUrl));
    await tester.tap(find.text('Rate FreeEdit'));
    await tester.pumpAndSettle();
    expect(opened, [kPlayUrl]);
    await finish(tester);
  });

  testWidgets('the ad-free subscription is bought and kept', (tester) async {
    await start(tester);
    await openSettings(tester);
    expect(find.textContaining('₹9.00 a month'), findsOneWidget);
    await tester.tap(find.text('Subscribe'));
    await tester.pumpAndSettle();
    expect(store.bought, 1);
    // Nothing changes until the payment has gone through.
    store.events.add(PurchaseOutcome.pending);
    await tester.pumpAndSettle();
    expect((await loadSettings(repo)).adFree, false);
    store.events.add(PurchaseOutcome.owned);
    await tester.pumpAndSettle();
    expect((await loadSettings(repo)).adFree, true);
    expect(find.text('Manage in Google Play'), findsOneWidget);
    expect(find.text('Subscribe'), findsNothing);
    expect(find.textContaining('AdMob'), findsNothing);
    await finish(tester);
  });

  testWidgets('a failed or cancelled purchase can be retried', (tester) async {
    await start(tester);
    await openSettings(tester);
    for (final outcome in [PurchaseOutcome.cancelled, PurchaseOutcome.failed]) {
      await tester.tap(find.text('Subscribe'));
      await tester.pump();
      store.events.add(outcome);
      await tester.pumpAndSettle();
    }
    expect(store.bought, 2);
    expect(find.textContaining('couldn’t finish the purchase'), findsOneWidget);
    expect((await loadSettings(repo)).adFree, false);
    store.subscribed = true;
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect((await loadSettings(repo)).adFree, true);
    await finish(tester);
  });

  testWidgets('the subscription is hidden while not on sale', (tester) async {
    store.onSale = null;
    await start(tester);
    await openSettings(tester);
    expect(find.text('Subscribe'), findsNothing);
    expect(find.text('Privacy'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('a subscription lasts offline and ends when it lapses', (
    tester,
  ) async {
    store.subscribed = null;
    await start(tester, adFree: true);
    await openSettings(tester);
    expect(find.text('Manage in Google Play'), findsOneWidget);
    store.subscribed = false;
    final app = ProviderScope.containerOf(
      tester.element(find.byType(FreeEditApp)),
    );
    await app.read(adFreeProvider.notifier).refresh();
    await tester.pumpAndSettle();
    expect(find.text('Subscribe'), findsOneWidget);
    await finish(tester);
  });

  test('subscribers get no ads at all', () {
    AdsService? ads({required bool adFree}) {
      final c = ProviderContainer(
        overrides: [
          initialSettingsProvider.overrideWithValue(
            AppSettings(adFree: adFree),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c.read(adsProvider);
    }

    expect(ads(adFree: false), isNotNull);
    expect(ads(adFree: true), isNull);
  });

  test('prices name their period', () {
    expect(priceText('₹9.00', 'P1M'), '₹9.00 a month');
    expect(priceText('₹9.00', 'P3M'), '₹9.00');
  });

  test('full-screen ads are rare', () {
    final p = InterstitialPolicy();
    final t = DateTime(2027);
    expect(p.allows(exports: 1, now: t), false);
    expect(p.allows(exports: 2, now: t), true);
    p.shown(t);
    expect(p.allows(exports: 3, now: t.add(const Duration(minutes: 9))), false);
    expect(p.allows(exports: 3, now: t.add(const Duration(minutes: 10))), true);
    // The finished screen has its own ad only when no full-screen one is due.
    expect(AdsService().fullScreenDue(1), false);
    expect(AdsService().fullScreenDue(2), true);
  });
}
