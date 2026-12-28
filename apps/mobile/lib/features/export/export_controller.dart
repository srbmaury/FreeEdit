import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/project_repository.dart';
import '../../domain/project.dart';
import '../../services/ads/ads.dart';
import '../../services/analytics.dart';
import '../../services/media/media_api.g.dart' show ExportRequest;
import '../../services/media/media_engine.dart';

enum Quality {
  small('Smaller', .045),
  standard('Standard', .08),
  high('High', .14);

  const Quality(this.label, this.bitsPerPixel);
  final String label;
  final double bitsPerPixel;
}

@immutable
class ExportOptions {
  const ExportOptions({
    this.shortSide = 1080,
    this.fps = 30,
    this.quality = Quality.standard,
    this.audioOnly = false,
    this.wav = false,
  });
  final int shortSide;
  final int fps;
  final Quality quality;
  final bool audioOnly;

  /// Saves sound as it is, for [audioOnly].
  final bool wav;

  ExportOptions copyWith({
    int? shortSide,
    int? fps,
    Quality? quality,
    bool? audioOnly,
    bool? wav,
  }) => ExportOptions(
    shortSide: shortSide ?? this.shortSide,
    fps: fps ?? this.fps,
    quality: quality ?? this.quality,
    audioOnly: audioOnly ?? this.audioOnly,
    wav: wav ?? this.wav,
  );

  int videoBitrate(EditDoc doc) {
    if (audioOnly) return 0;
    final c = doc.outputFor(shortSide);
    return math.max(
      400000,
      (c.width * c.height * fps * quality.bitsPerPixel).round(),
    );
  }

  /// The encoder aims for this size; the real file can differ.
  int estimatedBytes(EditDoc doc) =>
      (videoBitrate(doc) +
          (!doc.hasAudio
              ? 0
              : audioOnly && wav
              ? 1536000
              : 128000)) ~/
      8 *
      doc.durationUs ~/
      1000000;
}

@immutable
class ExportJob {
  const ExportJob({
    required this.projectId,
    required this.jobId,
    required this.audioOnly,
    this.wav = false,
    required this.event,
  });
  final String projectId;
  final String jobId;
  final bool audioOnly, wav;
  final ExportEvent event;

  String get mimeType => wav
      ? 'audio/x-wav'
      : audioOnly
      ? 'audio/mp4'
      : 'video/mp4';
  bool get active =>
      event.phase == ExportPhase.encoding || event.phase == ExportPhase.saving;
}

/// Lives as long as the app, so leaving the screen doesn't lose an export.
class ExportController extends Notifier<ExportJob?> {
  @override
  ExportJob? build() {
    final events = ref.watch(mediaProvider).exportEvents.listen(_onEvent);
    ref.onDispose(events.cancel);
    return null;
  }

  /// Picks up an export that outlived the previous screen. Returns its project.
  Future<String?> restore() async {
    final status = await ref.read(mediaProvider).host.exportStatus();
    if (status == null || state != null) return null;
    state = ExportJob(
      projectId: status.projectId,
      jobId: status.event.jobId,
      audioOnly: status.audioOnly,
      wav: status.wav,
      event: status.event,
    );
    return status.projectId;
  }

  Future<void> start(Project project, ExportOptions options) async {
    if (state?.active ?? false) return;
    final doc = project.doc;
    final id = ProjectRepository.newId();
    final wav = options.audioOnly && options.wav;
    state = ExportJob(
      projectId: project.id,
      jobId: id,
      audioOnly: options.audioOnly,
      wav: wav,
      event: ExportEvent(jobId: id, phase: ExportPhase.encoding),
    );
    ref.read(analyticsProvider).log(AppEvent.exportStarted, {
      'shortSide': options.shortSide,
      'audioOnly': options.audioOnly,
    });
    try {
      await ref
          .read(mediaProvider)
          .host
          .startExport(
            ExportRequest(
              jobId: id,
              projectId: project.id,
              title: project.name,
              plan: MediaEngine.plan(doc, shortSide: options.shortSide),
              fileName:
                  '${safeFileName(project.name)}'
                  '${wav
                      ? '.wav'
                      : options.audioOnly
                      ? '.m4a'
                      : '.mp4'}',
              audioOnly: options.audioOnly,
              wav: wav,
              maxFps: options.fps,
              videoBitrate: options.videoBitrate(doc),
              expectedDurationUs: doc.durationUs,
            ),
          );
    } catch (e) {
      _onEvent(
        ExportEvent(
          jobId: id,
          phase: ExportPhase.failed,
          errorCode: 'start',
          message: MediaEngine.errorText(e),
        ),
      );
    }
  }

  void _onEvent(ExportEvent event) {
    final job = state;
    // Late events of an older job must not touch the current one.
    if (job == null || event.jobId != job.jobId || !job.active) return;
    state = ExportJob(
      projectId: job.projectId,
      jobId: job.jobId,
      audioOnly: job.audioOnly,
      wav: job.wav,
      event: event,
    );
    final log = ref.read(analyticsProvider);
    if (event.phase == ExportPhase.done) {
      final settings = ref.read(settingsProvider);
      final exports = settings.exports + 1;
      unawaited(
        ref
            .read(settingsProvider.notifier)
            .change(settings.copyWith(exports: exports)),
      );
      ref.read(adsProvider)?.prepareInterstitial(exports);
      log.log(AppEvent.exportFinished, {
        'seconds': (event.durationUs ?? 0) ~/ 1000000,
      });
    } else if (event.phase == ExportPhase.failed) {
      log.log(AppEvent.exportFailed, {'code': event.errorCode ?? 'unknown'});
    }
  }

  Future<void> cancel() async {
    if (state case final job? when job.active) {
      try {
        await ref.read(mediaProvider).host.cancelExport(job.jobId);
      } catch (e) {
        debugPrint('Export cancellation failed: $e');
        if (!ref.mounted || state?.jobId != job.jobId || !state!.active) return;
        final status = await ref
            .read(mediaProvider)
            .host
            .exportStatus()
            .catchError((Object e) {
              debugPrint('Export status recovery failed: $e');
              return null;
            });
        if (!ref.mounted || state?.jobId != job.jobId) return;
        if (status != null && status.event.jobId == job.jobId) {
          _onEvent(status.event);
        }
      }
    }
  }

  Future<void> clear() async {
    final job = state;
    if (job == null || job.active) return;
    try {
      await ref.read(mediaProvider).host.clearExport();
      if (ref.mounted && state?.jobId == job.jobId) state = null;
    } catch (e) {
      debugPrint('Export state cleanup failed: $e');
    }
  }
}

/// Removes characters that file systems reject.
String safeFileName(String name) {
  final clean = name
      .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceAll(RegExp(r'^\.+|\.+$'), '');
  if (clean.isEmpty) return 'FreeEdit';
  return String.fromCharCodes(clean.runes.take(60)).trim();
}

final exportProvider = NotifierProvider<ExportController, ExportJob?>(
  ExportController.new,
);
