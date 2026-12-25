import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../data/project_repository.dart';
import '../services/analytics.dart';
import '../services/media/media_api.g.dart';
import '../services/media/media_engine.dart';

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

final projectsRepoProvider = Provider(
  (ref) => ProjectRepository(ref.watch(databaseProvider)),
);

final projectListProvider = StreamProvider(
  (ref) => ref.watch(projectsRepoProvider).watch(),
);

final mediaProvider = Provider((ref) => MediaEngine(MediaHost()));
final analyticsProvider = Provider<Analytics>((ref) => const DebugAnalytics());

/// One frame of a recording, as a file path ('' when it has none).
/// Small enough for the timeline and lists; [posterProvider] fills a page.
final thumbProvider = FutureProvider.autoDispose
    .family<String, ({String uri, int timeUs})>((ref, key) async {
      final paths = await ref.watch(mediaProvider).host.thumbnails(key.uri, [
        key.timeUs,
      ], 144);
      ref.keepAlive();
      return paths.first;
    }, retry: (_, _) => null);

/// Like [thumbProvider], but sharp across the whole width of a phone.
final posterProvider = FutureProvider.autoDispose
    .family<String, ({String uri, int timeUs})>((ref, key) async {
      final paths = await ref.watch(mediaProvider).host.thumbnails(key.uri, [
        key.timeUs,
      ], 1280);
      return paths.first;
    }, retry: (_, _) => null);

final loudnessProvider = FutureProvider.autoDispose
    .family<List<double>, String>((ref, uri) async {
      final data = await ref
          .watch(mediaProvider)
          .host
          .loudness(uri, kLoudnessWindowUs);
      ref.keepAlive();
      return data;
    }, retry: (_, _) => null);

@immutable
class AppSettings {
  const AppSettings({
    this.theme = ThemeMode.system,
    this.exportShortSide = 1080,
    this.onboarded = false,
    this.exports = 0,
    this.adFree = false,
  });

  final ThemeMode theme;
  final int exportShortSide;
  final bool onboarded;
  final int exports;

  /// Whether the ad-free subscription was active when last checked.
  final bool adFree;

  AppSettings copyWith({
    ThemeMode? theme,
    int? exportShortSide,
    bool? onboarded,
    int? exports,
    bool? adFree,
  }) => AppSettings(
    theme: theme ?? this.theme,
    exportShortSide: exportShortSide ?? this.exportShortSide,
    onboarded: onboarded ?? this.onboarded,
    exports: exports ?? this.exports,
    adFree: adFree ?? this.adFree,
  );
}

/// Loaded before the first frame in main(), so it is never "loading".
final initialSettingsProvider = Provider<AppSettings>(
  (ref) => throw UnimplementedError('Override in main()'),
);

Future<AppSettings> loadSettings(ProjectRepository repo) async {
  final s = await repo.settings();
  return AppSettings(
    theme: ThemeMode.values.asNameMap()[s['theme']] ?? ThemeMode.system,
    exportShortSide: int.tryParse(s['exportShortSide'] ?? '') ?? 1080,
    onboarded: s['onboarded'] == 'true',
    exports: int.tryParse(s['exports'] ?? '') ?? 0,
    adFree: s['adFree'] == 'true',
  );
}

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  Future<void> change(AppSettings next) async {
    state = next;
    final repo = ref.read(projectsRepoProvider);
    await repo.setSetting('theme', next.theme.name);
    await repo.setSetting('exportShortSide', '${next.exportShortSide}');
    await repo.setSetting('onboarded', '${next.onboarded}');
    await repo.setSetting('exports', '${next.exports}');
    await repo.setSetting('adFree', '${next.adFree}');
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);
