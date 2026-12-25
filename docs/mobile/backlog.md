# Backlog and known limitations

## Known limitations

- Tested on one Android 16 emulator only. No physical phone, so hardware encoders, HDR footage and performance are unproven.
- Export stops if Android closes the app. Keep it open until the export finishes.
- Speed and volume apply to whole clips. Split a clip to change part of it.
- Overlapping texts also overlap on the timeline.
- The photo picker hides real file names, so such projects are named by date.
- iOS has not been built.

## Next

1. Try real phones: a low-end one, a Samsung and a Pixel, with HDR, variable-frame-rate and long recordings.
2. Keep exporting in the background with a foreground service.
3. Noise removal on the phone. Needs a benchmark of DeepFilterNet3 for speed, size and licence.
4. Crossfades.
5. Narration on the phone.
6. Privacy masks and annotations.
7. iOS.
