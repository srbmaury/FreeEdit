#!/bin/sh
# Runs the native engine tests on a connected device or emulator.
# Needs ffmpeg to make the synthetic test recordings.
set -eu
cd "$(dirname "$0")/.."
adb="${ANDROID_HOME:?Set ANDROID_HOME}/platform-tools/adb"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sh tool/make_samples.sh "$work"
"$adb" shell mkdir -p /data/local/tmp/freeedit
"$adb" push "$work/." /data/local/tmp/freeedit/ > /dev/null
"$adb" shell chmod -R 755 /data/local/tmp/freeedit
flutter test --timeout 60s integration_test/engine_test.dart "$@"
