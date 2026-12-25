# Backlog and known limitations

## Known limitations

- Tested on one Android 16 emulator only. No physical phone, so hardware encoders, HDR footage and performance are unproven.
- An export goes on when the app is left or swiped away. It stops if the app is force-stopped or the phone restarts, and Android 15 and newer limit it to six hours.
- Noise removal has only been timed on an emulator on a fast Mac. A slow phone may stutter while previewing it; exports would only take longer.
- Noise removal is trained on speech and can thin out music.
- Speed and volume apply to whole clips. Split a clip to change part of it.
- A crossfade is previewed with a second video decoder. On a phone that can't spare one, the preview shows a cut; exports still blend.
- Narration depends on the phone's text-to-speech app, so voices and their quality differ between phones. Only voices that work offline are listed.
- Narration does not lower the original sound; use Volume for that.
- Overlapping texts also overlap on the timeline.
- The photo picker hides real file names, so such projects are named by date.
- iOS has not been built.

## Next

1. Try real phones: a low-end one, a Samsung and a Pixel, with HDR, variable-frame-rate and long recordings.
2. Privacy masks and annotations.
3. iOS.
