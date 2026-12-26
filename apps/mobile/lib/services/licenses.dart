import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Libraries in the Android app that Flutter's own list leaves out. All use
/// Apache 2.0. To check them after changing a dependency, run in android/:
/// ./gradlew :app:dependencies --configuration releaseRuntimeClasspath
const _androidApache = [
  'AndroidX',
  'AndroidX Media3',
  'Error Prone annotations',
  'FindBugs JSR305',
  'Firebase encoders',
  'Google Data Transport',
  'Guava',
  'J2ObjC annotations',
  'javax.inject',
  'JetBrains annotations',
  'JSpecify',
  'Kotlin',
  'Kotlin coroutines',
  'Kotlin serialization',
  'ReLinker',
];

/// Adds what the licence page can't find by itself.
void registerLicenses() => LicenseRegistry.addLicense(() async* {
  Future<LicenseEntry> entry(List<String> names, String file) async =>
      LicenseEntryWithLineBreaks(
        names,
        await rootBundle.loadString('assets/licenses/$file.txt'),
      );
  yield await entry(const [
    'DeepFilterNet3 (noise removal model)',
  ], 'deepfilternet');
  yield await entry(const [
    'MediaPipe Selfie Segmenter (person model)',
  ], 'apache-2.0');
  if (defaultTargetPlatform != TargetPlatform.android) return;
  yield await entry(_androidApache, 'apache-2.0');
  yield await entry(const ['Checker Framework'], 'checker-framework');
});
