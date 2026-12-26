# FreeEdit for Android and iPhone

Edits videos on the phone: trim, split, join, crop, zoom, speed, volume, text, subtitles, narration, drawings and other graphics, filters, silence and noise removal, a presenter in a second video, and background replacement. Exports MP4 or M4A without a watermark. Nothing is uploaded.

## Run

Needs Flutter 3.50.1, JDK 21 and the Android SDK.

```
flutter pub get
flutter run
```

Android 10 or newer, or iOS 15 or newer. For iPhone you also need a Mac with Xcode 26 and its iOS simulator. Debug and unconfigured release builds use Google's test ads.

To use an NDK you already have instead of downloading one, set `ORG_GRADLE_PROJECT_freeeditNdk` to its version.

## Check

```
flutter analyze
flutter test
tool/device_tests.sh   # real engine, needs a device or emulator and ffmpeg
sh tool/ios_tests.sh <simulator id>   # the same tests on a booted iPhone simulator
```

After changing `pigeons/media_api.dart` or `lib/data/database.dart`:

```
dart run pigeon --input pigeons/media_api.dart
dart run build_runner build
```

More: [architecture](../../docs/mobile/architecture.md), [parity with the web editor](../../docs/mobile/parity.md), [privacy](../../docs/mobile/privacy.md), [release](../../docs/mobile/release.md), [limitations and backlog](../../docs/mobile/backlog.md).
