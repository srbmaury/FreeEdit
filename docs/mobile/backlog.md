# Backlog and known limitations

## Known limitations

- Tested on one Android 16 emulator, and one real phone (OPPO CPH2729, Android 16) where the engine tests pass. The finer controls were also tried by hand on that phone. HDR footage, long recordings, older Android versions and slow phones are unproven.
- Thumbnails come from a nearby keyframe, so on some phones they can be about a second off. Some phones also skip completely blank pictures, such as the start of a fade from black, and show a different one there. Exports are not affected.
- An export goes on when the app is left or swiped away. It stops if the app is force-stopped or the phone restarts, and Android 15 and newer limit it to six hours.
- Noise removal has only been timed on an emulator on a fast Mac. A slow phone may stutter while previewing it; exports would only take longer.
- Noise removal is trained on speech and can thin out music.
- Changing the speed of part of a clip splits it there.
- A crossfade is previewed with a second video decoder. On a phone that can't spare one, the preview shows a cut; exports still blend.
- Narration depends on the phone's text-to-speech app, so voices and their quality differ between phones. Only voices that work offline are listed. Android only has codes for its voices, so the app gives them names of its own.
- Narration does not lower the original sound; use Volume for that.
- Hidden areas and shapes stay in one place; they do not follow something that moves. Clips added later are not covered by an area set for the whole video.
- Blurred or pixelated text can sometimes be worked out. Black is the safe choice, and the app says so.
- The presenter's video keeps running when the main video is cut after adding it. Cut first, then add the presenter; the app says so.
- The presenter and the background need a decoder and a person mask for every frame. They have only been timed on emulators on a fast Mac, so slow phones may stutter while previewing; exports would only take longer.
- Person detection is made for one person facing the camera. Hair, hands and things people hold can be cut off.
- A project file is as large as all of its media.
- Things that show at the same time get their own rows on the timeline, up to four of a kind. More than that overlap.
- Overlapping things share one row while a tool is open.
- Some phones replace the system's named fonts with their own, so serif and typewriter texts are loaded from the font files. A phone without those files shows its own font.
- The photo picker hides real file names, so such projects are named by date.

### iPhone

- Tested on an iPhone 17 Pro simulator with iOS 26.5 only. No real iPhone, so speed, heat, HDR footage and older iOS versions are unproven.
- Leaving the app during an export starts it again on return. iOS doesn't allow the work in the background.
- Picked videos are copied into the app, so a project takes as much storage as its videos.
- Pinching, rotation and iPad layouts have not been checked by hand.

## Next

1. Try real phones: a low-end one, a Samsung and a Pixel, with HDR, variable-frame-rate and long recordings.
2. Try a real iPhone.
3. Read and write the web editor's project files.
