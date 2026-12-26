# Architecture and decisions

```
lib/domain     Edit document, timeline maths, silence and SRT rules. No Flutter imports.
lib/data       Drift (SQLite) storage for projects and settings.
lib/services   Media engine bridge, ads, subscription, analytics.
lib/features   Screens and their controllers (Riverpod).
android/…/media  Kotlin engine: Media3 preview, export, probing, thumbnails, loudness.
ios/Runner/Media Swift engine for the same work, on AVFoundation.
```

The bridge between Dart and the engines is defined in `apps/mobile/pigeons/media_api.dart`. That file is the API contract; the Dart, Kotlin and Swift sides are generated from it.

## Decisions

1. **Flutter interface, native media.** Frames never cross into Dart. Preview is drawn to a texture.
2. **One composition for preview and export.** `PlanBuilder.kt` builds both, so the preview is what gets exported. Crossfades are the one difference: export blends two video tracks in one composition, while the preview plays the disappearing clip in a second player (`FadePreview.kt`) and fades it out over the first, because Media3 1.11's preview freezes after a few seeks when it blends two tracks. The iPhone's `PlanBuilder.swift` and `PlanCompositor.swift` have no such exception.
3. **Media3 instead of FFmpegKit.** FFmpegKit is retired and has licence and size costs.
4. **Edits are data.** A project stores references to the original files and a list of clips. Times are whole microseconds. The document carries a schema number.
5. **Text follows its footage.** Cutting or speeding up a clip moves the text on it.
6. **No media permission.** Files come from the system photo and document pickers. If a provider won't grant lasting access, the file is copied into the app. On iPhones it always is, and the copies stay out of iCloud backups.
7. **An export is checked before it is reported.** Length and picture are verified, and only then is the file published to the gallery.
8. **An export belongs to the process, not to a screen.** `Exports.kt` runs it and `ExportService.kt`, a foreground service, keeps the process alive. The app asks for a running or unseen export when it opens. iPhones don't let an app use the graphics chip in the background, so there an export starts again when the app comes back.
9. **Noise removal is DeepFilterNet3 in plain C++.** See [noise-removal.md](noise-removal.md). Both apps build the same source and model file. The iPhone cleans a clip's sound before playing or exporting it and keeps the result in its cache.
10. **Unfinished features are hidden.** No disabled buttons and no simulated processing.
11. **Ads stay out of the way.** One labelled native ad on Home and Projects. A finished export has one ad: full screen when leaving it (from the second export, at most every 10 minutes), otherwise a labelled native ad below Play and Share. Never in the editor, while exporting or before a result. An optional subscription hides them all. Google Play decides who has it; the last answer is kept so it works offline, and there is no server check. It is sold on Android only.
12. **Person detection is MediaPipe's selfie segmenter in plain C++** (`person.cpp`), the model the web editor uses, packed by `tool/export_person_model.py`. Both apps build the same source. It gives the same masks as MediaPipe to within 0.0001.
13. **Pictures are built in one order on both phones:** clips, background, presenter, hidden areas, shapes, zoom, texts, backdrop. Hidden areas therefore also cover the presenter, and zooming can't uncover them. On Android the presenter effect decodes its own video, because Media3 1.11's preview can't reliably mix two pictures.
14. **A project file** is described in `ProjectFiles.kt`. The app never trusts one: it can only use the media inside it, and nothing is kept if any part is damaged.
