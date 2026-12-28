import 'package:flutter/foundation.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../domain/project.dart';
import '../../services/ads/ads.dart';
import '../../services/media/media_engine.dart';
import '../tools/tool.dart';
import 'export_controller.dart';

final _projectProvider = FutureProvider.autoDispose.family<Project?, String>(
  (ref, id) => ref.watch(projectsRepoProvider).load(id),
  retry: (_, _) => null,
);

final _freeSpaceProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(mediaProvider).host.freeBytes(),
);

class ExportScreen extends ConsumerStatefulWidget {
  const ExportScreen({super.key, required this.projectId, this.tool});
  final String projectId;
  final Tool? tool;

  @override
  ConsumerState<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends ConsumerState<ExportScreen> {
  late ExportOptions _options = ExportOptions(
    shortSide: ref.read(settingsProvider).exportShortSide,
    quality: widget.tool == Tool.compress ? Quality.small : Quality.standard,
    audioOnly: widget.tool == Tool.extractAudio,
  );

  void _leave() {
    final exports = ref.read(settingsProvider).exports;
    context.go('/projects');
    ref.read(adsProvider)?.maybeShowInterstitial(exports);
  }

  @override
  Widget build(BuildContext context) {
    final job = ref.watch(exportProvider);
    final project = ref.watch(_projectProvider(widget.projectId));
    final current = job?.projectId == widget.projectId ? job : null;
    if (job != null && current == null && job.active) {
      return Scaffold(
        appBar: AppBar(title: const Text('Export')),
        body: const StateMessage(
          icon: Icons.hourglass_empty,
          title: 'Another project is exporting',
          body: 'Wait for it to finish, then export this one.',
        ),
      );
    }
    return switch (current?.event.phase) {
      ExportPhase.encoding || ExportPhase.saving => _progress(current!),
      ExportPhase.done => _success(current!, project.value),
      ExportPhase.failed => _failure(current!),
      _ => project.when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (e, _) => _gone(MediaEngine.errorText(e)),
        data: (p) =>
            p == null ? _gone('This project no longer exists.') : _settings(p),
      ),
    };
  }

  Widget _gone(String message) => Scaffold(
    appBar: AppBar(title: const Text('Export')),
    body: StateMessage(icon: Icons.error_outline, error: true, title: message),
  );

  Widget _settings(Project project) {
    final doc = project.doc;
    final audioOnly = _options.audioOnly || !doc.hasVideo;
    final options = _options.copyWith(audioOnly: audioOnly);
    final source = math.min(doc.canvas.width, doc.canvas.height);
    // Sizes above the source would only make a bigger, not a sharper, file.
    final tooLarge = {
      for (final s in const [1080, 2160])
        if (source < s) s: 'Larger sizes need higher-resolution media.',
    };
    var short = options.shortSide;
    if (tooLarge.containsKey(short)) {
      short = tooLarge.containsKey(1080) ? 720 : 1080;
    }
    final chosen = options.copyWith(shortSide: short);
    final size = chosen.estimatedBytes(doc);
    final free = ref.watch(_freeSpaceProvider).value;
    final fits = free == null || free > size * 2 + 50000000;
    final canvas = doc.outputFor(short);
    final first = doc.clips.first;
    final uri = doc.source(first).uri;
    final silent = audioOnly && !doc.hasAudio;
    return Scaffold(
      appBar: AppBar(title: const Text('Export')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (doc.hasVideo)
            SizedBox(
              height: 160,
              child: _Poster(uri: uri, timeUs: first.inUs),
            ),
          const SizedBox(height: 16),
          if (doc.hasVideo) ...[
            ChoiceRow(
              label: 'Save as',
              options: const {false: 'Video (MP4)', true: 'Audio only'},
              value: audioOnly,
              disabled: doc.hasAudio
                  ? const {}
                  : const {true: 'This project has no sound.'},
              onChanged: (v) =>
                  setState(() => _options = _options.copyWith(audioOnly: v)),
            ),
            const SizedBox(height: 16),
          ],
          if (audioOnly) ...[
            ChoiceRow(
              label: 'Format',
              options: const {
                false: 'M4A, a small file',
                true: 'WAV, for other editors',
              },
              value: _options.wav,
              onChanged: (v) =>
                  setState(() => _options = _options.copyWith(wav: v)),
            ),
            const SizedBox(height: 16),
          ],
          if (!audioOnly) ...[
            ChoiceRow(
              label: 'Resolution',
              options: const {720: '720p', 1080: '1080p', 2160: '4K'},
              value: short,
              disabled: tooLarge,
              onChanged: (v) =>
                  setState(() => _options = _options.copyWith(shortSide: v)),
            ),
            const SizedBox(height: 16),
            ChoiceRow(
              label: 'Frame rate, at most',
              options: const {24: '24', 30: '30', 60: '60'},
              value: _options.fps,
              onChanged: (v) =>
                  setState(() => _options = _options.copyWith(fps: v)),
            ),
            const SizedBox(height: 16),
            ChoiceRow(
              label: 'Quality',
              options: {for (final q in Quality.values) q: q.label},
              value: _options.quality,
              onChanged: (v) =>
                  setState(() => _options = _options.copyWith(quality: v)),
            ),
            const SizedBox(height: 16),
          ],
          Text(
            [
              if (!audioOnly) '${canvas.width} × ${canvas.height}',
              timecode(doc.durationUs),
              // A WAV is half as large when the sound isn't in stereo.
              '${audioOnly && _options.wav ? 'up to' : 'about'} ${fileSize(size)}',
            ].join(' · '),
            style: context.text.bodyMedium,
          ),
          Text(
            defaultTargetPlatform == TargetPlatform.iOS
                ? audioOnly
                      ? 'Saved to the Files app, under FreeEdit.'
                      : 'Saved to Photos, without a watermark.'
                : audioOnly
                ? 'Saved to Music/FreeEdit.'
                : 'Saved to Movies/FreeEdit, without a watermark.',
            style: context.text.bodySmall,
          ),
          if (silent)
            Text(
              'This project has no sound to save.',
              style: TextStyle(color: context.fe.error),
            ),
          if (!fits)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Not enough storage: ${fileSize(free)} free. Choose a smaller '
                'size or free up some space.',
                style: TextStyle(color: context.fe.error),
              ),
            ),
        ],
      ),
      bottomNavigationBar: BottomAction(
        label: audioOnly ? 'Export audio' : 'Export video',
        onPressed: fits && !silent
            ? () => ref.read(exportProvider.notifier).start(project, chosen)
            : null,
      ),
    );
  }

  Widget _progress(ExportJob job) {
    final saving = job.event.phase == ExportPhase.saving;
    final progress = saving ? null : job.event.progress;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped) return;
        final stop = await confirm(
          context,
          title: 'Stop this export?',
          body: 'Your project is saved and you can export it again later.',
          action: 'Stop',
        );
        if (stop) ref.read(exportProvider.notifier).cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Exporting'),
          automaticallyImplyLeading: false,
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    saving
                        ? 'Saving…'
                        : progress == null
                        ? 'Preparing…'
                        : '${(progress * 100).round()}%',
                    style: context.text.headlineSmall?.copyWith(
                      fontSize: 40,
                      color: context.fe.selected,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                LinearProgressIndicator(value: progress, minHeight: 8),
                const SizedBox(height: 16),
                Text(
                  defaultTargetPlatform == TargetPlatform.iOS
                      ? 'Keep FreeEdit open. If you leave, the export starts '
                            'again when you come back.'
                      : 'You can use other apps while this finishes.',
                  textAlign: TextAlign.center,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.fe.muted,
                  ),
                ),
                const SizedBox(height: 24),
                OutlinedButton(
                  onPressed: ref.read(exportProvider.notifier).cancel,
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _success(ExportJob job, Project? project) {
    final e = job.event;
    final media = ref.read(mediaProvider).host;
    final fullScreenAd =
        ref
            .read(adsProvider)
            ?.fullScreenDue(ref.watch(settingsProvider).exports) ??
        false;
    Future<void> run(Future<void> Function() action) async {
      try {
        await action();
      } catch (error) {
        if (mounted) showMessage(context, MediaEngine.errorText(error));
      }
    }

    return _ClearOnLeave(
      child: Scaffold(
        appBar: AppBar(title: const Text('Export complete')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 48,
              color: context.fe.selected,
            ),
            const SizedBox(height: 12),
            Text(
              // iPhones say where, because it depends on what the user allows.
              e.message ?? 'Saved to your phone',
              textAlign: TextAlign.center,
              style: context.text.titleMedium,
            ),
            const SizedBox(height: 16),
            SizedBox(
              // Leaves room between an ad below and the button at the bottom.
              height: 160,
              child: job.audioOnly
                  ? const ThumbImage(null, audio: true)
                  : FittedBox(
                      child: SizedBox(
                        width: (e.width ?? 16).toDouble(),
                        height: (e.height ?? 9).toDouble(),
                        child: _Poster(uri: e.outputUri!, timeUs: 0),
                      ),
                    ),
            ),
            const SizedBox(height: 12),
            Text(
              [
                if (!job.audioOnly) '${e.width} × ${e.height}',
                // Sound ends a few samples short of a full second.
                timecode((e.durationUs ?? 0) + 50000),
                fileSize(e.sizeBytes ?? 0),
              ].join(' · '),
              textAlign: TextAlign.center,
              style: context.text.bodySmall,
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        run(() => media.open(e.outputUri!, job.mimeType)),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Play'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () =>
                        run(() => media.share(e.outputUri!, job.mimeType)),
                    icon: const Icon(Icons.share_outlined),
                    label: const Text('Share'),
                  ),
                ),
              ],
            ),
            // One ad per export: here, or full screen when they leave.
            if (!fullScreenAd) ...[
              const SizedBox(height: 16),
              const NativeAdSlot(),
            ],
          ],
        ),
        bottomNavigationBar: BottomAction(
          label: 'Back to projects',
          onPressed: _leave,
        ),
      ),
    );
  }

  Widget _failure(ExportJob job) => _ClearOnLeave(
    child: Scaffold(
      appBar: AppBar(title: const Text('Export')),
      body: StateMessage(
        icon: Icons.error_outline,
        error: true,
        title: 'The export didn’t finish',
        body:
            '${job.event.message ?? 'Something went wrong.'}\n'
            'Your project is safe.',
      ),
      bottomNavigationBar: BottomAction(
        label: 'Try again',
        onPressed: ref.read(exportProvider.notifier).clear,
      ),
    ),
  );
}

/// Forgets a finished export once its result has been seen.
class _ClearOnLeave extends ConsumerWidget {
  const _ClearOnLeave({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopScope(
    onPopInvokedWithResult: (popped, _) {
      // Routes can pop during a build, when providers may not change.
      if (popped) Future(ref.read(exportProvider.notifier).clear);
    },
    child: child,
  );
}

class _Poster extends ConsumerWidget {
  const _Poster({required this.uri, required this.timeUs});

  final String uri;
  final int timeUs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final frame = (uri: uri, timeUs: timeUs);
    final small = ref.watch(thumbProvider(frame)).value;
    final sharp = ref.watch(posterProvider(frame)).value;
    // The small one is often ready already, and stays if no sharp one comes.
    return ThumbImage(sharp == null || sharp.isEmpty ? small : sharp);
  }
}
