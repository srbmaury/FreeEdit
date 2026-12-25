#!/bin/sh
# Runs the native engine tests on a connected device or emulator.
# Needs ffmpeg to make the synthetic test recordings.
set -eu
cd "$(dirname "$0")/.."
adb="${ANDROID_HOME:?Set ANDROID_HOME}/platform-tools/adb"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
quiet="volume='if(between(t,3,5),0,1)':eval=frame"
ffmpeg -v error -f lavfi -i "testsrc2=size=640x360:rate=30:duration=8" -f lavfi -i "sine=frequency=440:duration=8,$quiet" -c:v libx264 -g 30 -pix_fmt yuv420p -c:a aac -shortest "$work/talk.mp4"
ffmpeg -v error -f lavfi -i "smptebars=size=640x360:rate=30:duration=4" -f lavfi -i "sine=frequency=880:duration=4" -c:v libx264 -pix_fmt yuv420p -c:a aac "$work/base.mp4"
ffmpeg -v error -display_rotation 90 -i "$work/base.mp4" -c copy "$work/portrait.mp4"
ffmpeg -v error -f lavfi -i "testsrc=size=320x240:rate=24:duration=3" -c:v libx264 -pix_fmt yuv420p "$work/silent.mp4"
ffmpeg -v error -f lavfi -i "sine=frequency=300:duration=5" -c:a aac "$work/voice.m4a"
ffmpeg -v error -f lavfi -i "testsrc=size=320x240:rate=24:duration=6" -f lavfi -i "anoisesrc=color=pink:amplitude=0.2:sample_rate=44100:duration=6:seed=1" -c:v libx264 -pix_fmt yuv420p -ac 2 -c:a aac "$work/noise.mp4"
ffmpeg -v error -f lavfi -i "color=red:size=640x360:rate=30:duration=4" -f lavfi -i "sine=frequency=440:duration=4" -c:v libx264 -g 1 -pix_fmt yuv420p -c:a aac "$work/red.mp4"
ffmpeg -v error -f lavfi -i "color=blue:size=640x360:rate=30:duration=4" -f lavfi -i "anullsrc=r=44100:cl=mono:d=4" -c:v libx264 -g 1 -pix_fmt yuv420p -c:a aac -shortest "$work/blue.mp4"
head -c 50000 /dev/urandom > "$work/broken.mp4"
rm "$work/base.mp4"
"$adb" shell mkdir -p /data/local/tmp/freeedit
"$adb" push "$work/." /data/local/tmp/freeedit/ > /dev/null
"$adb" shell chmod -R 755 /data/local/tmp/freeedit
flutter test --timeout 60s integration_test/engine_test.dart "$@"
