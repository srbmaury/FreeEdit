#!/bin/sh
# Runs the native engine tests on a booted iPhone simulator, which can read this
# Mac's files. Usage: sh tool/ios_tests.sh <simulator id> [flutter test options]
set -eu
cd "$(dirname "$0")/.."
device="$1"
shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sh tool/make_samples.sh "$work"
# Otherwise the first export waits for someone to answer.
xcrun simctl privacy "$device" grant photos-add com.srbmaury.freeedit
flutter test --timeout 60s -d "$device" --dart-define="SAMPLES=$work" integration_test/engine_test.dart "$@"
