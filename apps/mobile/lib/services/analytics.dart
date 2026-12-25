import 'package:flutter/foundation.dart';

/// Product events. Never add file names, media, captions or other user content.
enum AppEvent {
  projectCreated,
  toolUsed,
  exportStarted,
  exportFinished,
  exportFailed,
}

/// Firebase needs the owner's project, so events only reach the debug log
/// until a backend is connected here.
abstract interface class Analytics {
  void log(AppEvent event, [Map<String, Object> details]);
}

class DebugAnalytics implements Analytics {
  const DebugAnalytics();
  @override
  void log(AppEvent event, [Map<String, Object> details = const {}]) {
    if (kDebugMode) debugPrint('event ${event.name} $details');
  }
}
