import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../data/project_repository.dart';
import '../../domain/icons.dart';
import '../../domain/levels.dart';
import '../../domain/project.dart';
import 'media_api.g.dart';

export 'media_api.g.dart' show ExportEvent, ExportPhase, PickKind, PreviewState;

const int kLoudnessWindowUs = 20000;

/// Dart side of the native engine.
class MediaEngine implements MediaEvents {
  MediaEngine(this.host, {bool listen = true}) {
    if (listen) MediaEvents.setUp(this);
  }

  final MediaHost host;
  final _preview = StreamController<PreviewState>.broadcast();
  final _exports = StreamController<ExportEvent>.broadcast();

  Stream<PreviewState> get previewStates => _preview.stream;
  Stream<ExportEvent> get exportEvents => _exports.stream;

  @override
  void onPreview(PreviewState state) => _preview.add(state);
  @override
  void onExport(ExportEvent event) => _exports.add(event);

  /// Lets the user pick media. Files that can't be read are reported by name.
  Future<({List<MediaSource> sources, List<String> problems})> import(
    PickKind kind, {
    bool multiple = true,
  }) async {
    final picked = await host.pick(kind, multiple);
    final sources = <MediaSource>[];
    final problems = <String>[];
    final unused = <String>[];
    for (final file in picked) {
      try {
        final p = await host.probe(file.uri);
        sources.add(
          MediaSource(
            id: ProjectRepository.newId(),
            uri: file.uri,
            name: p.name,
            durationUs: p.durationUs,
            width: p.width,
            height: p.height,
            hasVideo: p.hasVideo,
            hasAudio: p.hasAudio,
            sizeBytes: p.sizeBytes,
          ),
        );
      } on PlatformException catch (e) {
        problems.add('${file.name}: ${errorText(e)}');
        unused.add(file.uri);
      }
    }
    if (unused.isNotEmpty) await host.releaseUris(unused);
    return (sources: sources, problems: problems);
  }

  static String errorText(Object e) => e is PlatformException
      ? e.message ?? 'Something went wrong.'
      : e is FormatException
      ? e.message
      : 'Something went wrong. Please try again.';

  /// Black or white, whichever can be read on [color].
  static int _ink(int color) {
    final r = color >> 16 & 255, g = color >> 8 & 255, b = color & 255;
    return .299 * r + .587 * g + .114 * b > 160 ? 0xFF171717 : 0xFFFFFFFF;
  }

  static int _ease(Zoom z) => math.min(z.easeUs, (z.endUs - z.startUs) ~/ 2);

  static EditPlan plan(EditDoc doc, {int shortSide = 1080}) {
    final canvas = doc.canvasFor(shortSide);
    final output = doc.outputFor(shortSide), inset = doc.inset;
    return EditPlan(
      width: canvas.width,
      height: canvas.height,
      fill: doc.fit == FitMode.fill,
      hasVideo: doc.hasVideo,
      hasAudio: doc.hasAudio,
      levelSpeech: doc.levelSpeech,
      fadeInUs: math.min(doc.fadeInUs, doc.durationUs ~/ 2),
      fadeOutUs: math.min(doc.fadeOutUs, doc.durationUs ~/ 2),
      clips: [
        for (final c in doc.clips)
          PlanClip(
            uri: doc.source(c).uri,
            sourceDurationUs: doc.source(c).durationUs,
            inUs: c.inUs,
            outUs: c.outUs,
            speed: c.speed,
            fadeUs: c.fadeUs,
            hasAudio: doc.source(c).hasAudio,
            volume: doc.presenter?.muteMain == true ? 0 : c.volume,
            envelope: Float64List.fromList(c.envelope),
            noiseKept: c.noise.kept,
            look: c.look.name,
            lookIntensity: c.lookIntensity,
            cropX: c.crop.x,
            cropY: c.crop.y,
            cropW: c.crop.w,
            cropH: c.crop.h,
          ),
      ],
      marks: [
        for (final m in doc.marks)
          PlanMark(
            kind: m.kind.name,
            x: m.x,
            y: m.y,
            w: m.w,
            h: m.h,
            color: m.color,
            left: m.left,
            down: m.down,
            text: m.text,
            uri: m.uri,
            ink: _ink(m.color),
            strokes: [
              for (final s
                  in m.kind == MarkKind.icon
                      ? iconStrokes(m.icon, _ink(m.color))
                      : m.strokes)
                PlanStroke(
                  points: Float64List.fromList(s.points),
                  width: s.width,
                  color: s.color,
                  closed: s.closed,
                ),
            ],
            fades: m.motion == MarkMotion.fade || m.motion == MarkMotion.slide,
            slideX: m.motion == MarkMotion.slide ? -math.min(.15, m.w * .4) : 0,
            moveX: m.motion == MarkMotion.move ? m.moveX : 0,
            moveY: m.motion == MarkMotion.move ? m.moveY : 0,
            zoomFrom: m.motion == MarkMotion.move ? m.zoomFrom : 1,
            zoomTo: m.motion == MarkMotion.move ? m.zoomTo : 1,
            opacity: m.opacity,
            rotation: m.kind.hides || m.kind == MarkKind.spotlight
                ? 0
                : m.rotation,
            fill: m.canFill ? m.fill : null,
            fillUri: m.canFill ? m.fillUri : '',
            easeUs: math.min(m.easeUs, (m.endUs - m.startUs) ~/ 2),
            startUs: m.startUs,
            endUs: m.endUs,
          ),
      ],
      background: switch (doc.background) {
        final b? when doc.hasVideo => PlanBackground(
          mode: b.mode.name,
          blur: b.blur,
          color: b.color,
          uri: b.uri,
          areaX: b.area?.x ?? 0,
          areaY: b.area?.y ?? 0,
          areaW: b.area?.w ?? 1,
          areaH: b.area?.h ?? 1,
        ),
        _ => null,
      },
      presenter: switch (doc.presenter) {
        final p? when doc.presenterShown => PlanPresenter(
          uri: doc.presenterSource!.uri,
          sourceDurationUs: doc.presenterSource!.durationUs,
          startUs: p.startUs,
          inUs: p.inUs,
          outUs: math.min(p.outUs, p.inUs + doc.durationUs - p.startUs),
          x: p.x,
          y: p.y,
          w: p.w,
          h: p.h,
          radius: switch (p.shape) {
            PresenterShape.box => 0,
            PresenterShape.rounded => .12,
            PresenterShape.circle => .5,
          },
          outline: p.outline,
          effect: p.effect.name,
          hasAudio: doc.presenterHeard,
          volume: p.volume,
          moveX: p.motion.dx,
          moveY: p.motion.dy,
          zoomFrom: p.motion.from,
          zoomTo: p.motion.to,
        ),
        _ => null,
      },
      backdrop: switch (doc.backdrop) {
        final b? when doc.hasVideo => PlanBackdrop(
          width: output.width,
          height: output.height,
          insetW: inset.w,
          insetH: inset.h,
          radius: b.radius,
          shadow: b.shadow,
          color: b.color,
          uri: b.uri,
        ),
        _ => null,
      },
      zooms: [
        for (final z in doc.zooms)
          PlanZoom(
            startUs: z.startUs,
            endUs: z.endUs,
            // A zoom from the start or to the end has nothing to move from.
            easeInUs: z.startUs == 0 ? 0 : _ease(z),
            easeOutUs: z.endUs >= doc.durationUs ? 0 : _ease(z),
            scale: z.scale,
            x: z.x,
            y: z.y,
          ),
      ],
      narrations: [
        for (final n in doc.narrations)
          // The project ends with its clips, even in the middle of a sentence.
          if (n.volume > 0 && n.startUs < doc.durationUs)
            PlanNarration(
              uri: n.uri,
              sourceDurationUs: n.durationUs,
              startUs: n.startUs,
              durationUs: math.min(n.durationUs, doc.durationUs - n.startUs),
              volume: n.volume,
            ),
      ],
      texts: [
        for (final t in doc.texts)
          PlanText(
            text: t.text,
            startUs: t.startUs,
            endUs: t.endUs,
            x: t.x,
            y: t.y,
            size: t.size,
            color: t.color,
            box: t.box.name,
            bold: t.bold,
            font: t.font.name,
            moveX: t.motion.dx,
            moveY: t.motion.dy,
            zoomFrom: t.motion.from,
            zoomTo: t.motion.to,
          ),
      ],
    );
  }
}
