# Backlog and known limitations

## Known limitations

- Tested on one Android 16 emulator only. No physical phone, so hardware encoders, HDR footage and performance are unproven.
- An export goes on when the app is left or swiped away. It stops if the app is force-stopped or the phone restarts, and Android 15 and newer limit it to six hours.
- Speed and volume apply to whole clips. Split a clip to change part of it.
- Overlapping texts also overlap on the timeline.
- The photo picker hides real file names, so such projects are named by date.
- iOS has not been built.

## Next

1. Try real phones: a low-end one, a Samsung and a Pixel, with HDR, variable-frame-rate and long recordings.
2. Noise removal on the phone. Needs a benchmark of DeepFilterNet3 for speed, size and licence.
3. Crossfades.
4. Narration on the phone.
5. Privacy masks and annotations.
6. iOS.
