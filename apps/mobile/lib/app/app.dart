import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/theme.dart';
import '../features/export/export_controller.dart';
import '../services/ads/ads.dart';
import '../services/store/ad_free.dart';
import 'providers.dart';
import 'router.dart';

class FreeEditApp extends ConsumerStatefulWidget {
  const FreeEditApp({super.key});
  @override
  ConsumerState<FreeEditApp> createState() => _FreeEditAppState();
}

class _FreeEditAppState extends ConsumerState<FreeEditApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showExport();
      _tidyUp();
      unawaited(ref.read(adFreeProvider.notifier).refresh());
    });
  }

  /// Returns to an export that went on after the app was closed.
  Future<void> _showExport() async {
    final project = await ref.read(exportProvider.notifier).restore();
    if (project == null || !mounted) return;
    unawaited(ref.read(routerProvider).push('/export/$project'));
  }

  /// Deletes narration and pictures left over from edits that were undone or replaced.
  Future<void> _tidyUp() async {
    final host = ref.read(mediaProvider).host;
    final used = await ref.read(projectsRepoProvider).extraUris();
    if (used != null) await host.keepExtras(used);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    // Consent and ads wait until the welcome screen is done.
    if (settings.onboarded) {
      if (ref.watch(adsProvider) case final ads?) unawaited(ads.start());
    }
    return MaterialApp.router(
      title: 'FreeEdit',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _NoStretch(),
      theme: feTheme(Brightness.light),
      darkTheme: feTheme(Brightness.dark),
      themeMode: settings.theme,
      builder: (context, child) => AnnotatedRegion(
        value: systemBars(context.fe, Theme.of(context).brightness),
        child: child!,
      ),
      routerConfig: ref.watch(routerProvider),
    );
  }
}

/// Android stretches a whole page when it is pulled past its end. That distorts
/// tiles, video and ads, even on pages with nothing to scroll.
class _NoStretch extends MaterialScrollBehavior {
  const _NoStretch();
  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}
