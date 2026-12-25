import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/theme.dart';
import '../services/ads/ads.dart';
import 'providers.dart';
import 'router.dart';

class FreeEditApp extends ConsumerStatefulWidget {
  const FreeEditApp({super.key});
  @override
  ConsumerState<FreeEditApp> createState() => _FreeEditAppState();
}

class _FreeEditAppState extends ConsumerState<FreeEditApp> {
  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    // Consent and ads wait until the welcome screen is done.
    if (settings.onboarded) {
      if (ref.read(adsProvider) case final ads?) unawaited(ads.start());
    }
    return MaterialApp.router(
      title: 'FreeEdit',
      debugShowCheckedModeBanner: false,
      theme: feTheme(Brightness.light),
      darkTheme: feTheme(Brightness.dark),
      themeMode: settings.theme,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
