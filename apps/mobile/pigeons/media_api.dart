import 'package:pigeon/pigeon.dart';

// Regenerate with: dart run pigeon --input pigeons/media_api.dart
@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/services/media/media_api.g.dart',
    dartPackageName: 'freeedit',
    kotlinOut:
        'android/app/src/main/kotlin/com/srbmaury/freeedit/media/MediaApi.g.kt',
    swiftOut: 'ios/Runner/Media/MediaApi.g.swift',
    kotlinOptions: KotlinOptions(package: 'com.srbmaury.freeedit.media'),
  ),
)
enum PickKind { video, audio, subtitles, image, project }

enum ExportPhase { encoding, saving, done, failed, cancelled }

class PickedFile {
  PickedFile(this.uri, this.name, this.width, this.height);
  String uri;
  String name;

  /// Only for pictures.
  int? width;
  int? height;
}

class OpenedProject {
  OpenedProject(this.header, this.uris);
  String header;

  /// The app's own copies of the files, in the order they were saved.
  List<String> uris;
}

class ProbeResult {
  ProbeResult({
    required this.name,
    required this.durationUs,
    required this.width,
    required this.height,
    required this.hasVideo,
    required this.hasAudio,
    required this.sizeBytes,
  });
  String name;
  int durationUs;
  int width;
  int height;
  bool hasVideo;
  bool hasAudio;
  int sizeBytes;
}

class PlanClip {
  PlanClip({
    required this.uri,
    required this.sourceDurationUs,
    required this.inUs,
    required this.outUs,
    required this.speed,
    required this.fadeUs,
    required this.hasAudio,
    required this.volume,
    required this.envelope,
    this.noiseKept,
    required this.look,
    required this.lookIntensity,
    required this.cropX,
    required this.cropY,
    required this.cropW,
    required this.cropH,
  });
  String uri;
  int sourceDurationUs;
  int inUs;
  int outUs;
  double speed;

  /// How long this clip overlaps the one before it while they blend.
  int fadeUs;
  bool hasAudio;
  double volume;

  /// Times in the clip as it plays, in microseconds, and what the volume is
  /// multiplied with there, in turn. It changes evenly between them. Empty when
  /// it never does.
  Float64List envelope;

  /// Share of the background noise to leave in, or null to leave the sound alone.
  double? noiseKept;
  String look;
  double lookIntensity;

  /// The part of the picture that is shown, in fractions of it.
  double cropX;
  double cropY;
  double cropW;
  double cropH;
}

class PlanText {
  PlanText({
    required this.text,
    required this.startUs,
    required this.endUs,
    required this.x,
    required this.y,
    required this.size,
    required this.color,
    required this.box,
    required this.bold,
    required this.font,
    required this.moveX,
    required this.moveY,
    required this.zoomFrom,
    required this.zoomTo,
  });
  String text;
  int startUs;
  int endUs;
  double x;
  double y;
  double size;
  int color;

  /// "none", "dark" or "light", for what is behind it.
  String box;
  bool bold;

  /// "sans", "serif" or "mono".
  String font;

  /// How far it has moved at the end, in fractions of the canvas, and its size
  /// at the start and the end.
  double moveX;
  double moveY;
  double zoomFrom;
  double zoomTo;
}

/// An area to hide, or a shape drawn on the picture. Sizes are fractions of the
/// canvas, and [x] and [y] are its centre.
/// A line through [points], x and y in turn, in fractions of the mark's box.
class PlanStroke {
  PlanStroke(this.points, this.width, this.color, this.closed);
  Float64List points;

  /// A fraction of the box's width.
  double width;
  int color;

  /// Whether its inside can be filled.
  bool closed;
}

class PlanMark {
  PlanMark({
    required this.kind,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.color,
    required this.left,
    required this.down,
    required this.text,
    required this.uri,
    required this.ink,
    required this.strokes,
    required this.fades,
    required this.slideX,
    required this.moveX,
    required this.moveY,
    required this.zoomFrom,
    required this.zoomTo,
    required this.opacity,
    required this.rotation,
    this.fill,
    required this.fillUri,
    required this.easeUs,
    required this.startUs,
    required this.endUs,
  });
  String kind;
  double x;
  double y;
  double w;
  double h;
  int color;

  /// Where an arrow points. It points right and up otherwise.
  bool left;
  bool down;
  String text;
  String uri;

  /// The color of text on top of [color].
  int ink;
  List<PlanStroke> strokes;

  /// Whether it fades in and out over [easeUs].
  bool fades;

  /// How far to the side it is before it appears and after it disappears.
  double slideX;

  /// How far it has moved at the end. All in fractions of the canvas.
  double moveX;
  double moveY;

  /// Its size at the start and the end.
  double zoomFrom;
  double zoomTo;

  /// For a spotlight, how dark it makes what is around it.
  double opacity;

  /// Clockwise around its centre, in degrees.
  double rotation;

  /// The color or the picture inside a box, a circle or closed lines.
  int? fill;
  String fillUri;
  int easeUs;
  int startUs;
  int endUs;
}

/// Shows a part of the picture larger, with whatever was put on it. Text stays
/// as it is. [x] and [y] are the middle of the part, in fractions of the canvas.
class PlanZoom {
  PlanZoom({
    required this.startUs,
    required this.endUs,
    required this.easeInUs,
    required this.easeOutUs,
    required this.scale,
    required this.x,
    required this.y,
  });
  int startUs;
  int endUs;
  int easeInUs;
  int easeOutUs;
  double scale;
  double x;
  double y;
}

/// Replaces what is behind people: "blur", "color" or "image".
class PlanBackground {
  PlanBackground({
    required this.mode,
    required this.blur,
    required this.color,
    required this.uri,
    required this.areaX,
    required this.areaY,
    required this.areaW,
    required this.areaH,
  });
  String mode;

  /// A fraction of the picture's short side.
  double blur;
  int color;

  /// A picture, or "freeedit-asset:" with the name of one of the app's own.
  String uri;

  /// The part of the canvas it is for, in fractions of it.
  double areaX;
  double areaY;
  double areaW;
  double areaH;
}

/// A second video in a part of the picture, which it fills.
class PlanPresenter {
  PlanPresenter({
    required this.uri,
    required this.sourceDurationUs,
    required this.startUs,
    required this.inUs,
    required this.outUs,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.radius,
    this.outline,
    required this.effect,
    required this.hasAudio,
    required this.volume,
    required this.moveX,
    required this.moveY,
    required this.zoomFrom,
    required this.zoomTo,
  });
  String uri;
  int sourceDurationUs;

  /// The project's time, and the part of the recording that is shown from then.
  int startUs;
  int inUs;
  int outUs;

  /// The middle and size, as fractions of the canvas.
  double x;
  double y;
  double w;
  double h;

  /// A fraction of the short side, up to .5 for a circle or a pill.
  double radius;
  int? outline;

  /// "original", "blur" or "remove", for what is behind the person.
  String effect;
  bool hasAudio;
  double volume;

  /// How far it has moved at the end, in fractions of the canvas, and its size
  /// at the start and the end.
  double moveX;
  double moveY;
  double zoomFrom;
  double zoomTo;
}

/// Puts the finished picture on a backdrop of [width] by [height].
class PlanBackdrop {
  PlanBackdrop({
    required this.width,
    required this.height,
    required this.insetW,
    required this.insetH,
    required this.radius,
    required this.shadow,
    required this.color,
    required this.uri,
  });
  int width;
  int height;

  /// The share of the backdrop that the picture takes, in its middle.
  double insetW;
  double insetH;

  /// A fraction of the picture's short side.
  double radius;

  /// A fraction of the backdrop's short side.
  double shadow;
  int color;

  /// A picture that fills the backdrop, or empty.
  String uri;
}

class PlanNarration {
  PlanNarration({
    required this.uri,
    required this.sourceDurationUs,
    required this.startUs,
    required this.durationUs,
    required this.volume,
  });
  String uri;
  int sourceDurationUs;
  int startUs;

  /// Shorter than the recording when the project ends first.
  int durationUs;
  double volume;
}

class SpeechVoice {
  SpeechVoice({
    required this.id,
    required this.language,
    required this.languageName,
    this.name,
  });
  String id;
  String language;
  String languageName;

  /// Null when the phone only has a code for it.
  String? name;
}

class SpeechResult {
  SpeechResult({required this.uri, required this.durationUs});
  String uri;
  int durationUs;
}

class EditPlan {
  EditPlan({
    required this.clips,
    required this.texts,
    required this.narrations,
    required this.marks,
    required this.zooms,
    this.backdrop,
    this.background,
    this.presenter,
    required this.levelSpeech,
    required this.fadeInUs,
    required this.fadeOutUs,
    required this.width,
    required this.height,
    required this.fill,
    required this.hasVideo,
    required this.hasAudio,
  });
  List<PlanClip> clips;
  List<PlanText> texts;
  List<PlanNarration> narrations;
  List<PlanMark> marks;
  List<PlanZoom> zooms;
  PlanBackdrop? backdrop;
  PlanBackground? background;
  PlanPresenter? presenter;

  /// Makes quiet speech in the clips louder and loud speech quieter.
  bool levelSpeech;

  /// How long all sound takes to appear and disappear.
  int fadeInUs;
  int fadeOutUs;
  int width;
  int height;
  bool fill;
  bool hasVideo;
  bool hasAudio;
}

class ExportRequest {
  ExportRequest({
    required this.jobId,
    required this.projectId,
    required this.title,
    required this.plan,
    required this.fileName,
    required this.audioOnly,
    required this.wav,
    required this.maxFps,
    required this.videoBitrate,
    required this.expectedDurationUs,
  });
  String jobId;
  String projectId;

  /// Shown in the notification.
  String title;
  EditPlan plan;
  String fileName;
  bool audioOnly;

  /// Whether sound is saved as it is in a WAV file, not compressed.
  bool wav;
  int maxFps;
  int videoBitrate;
  int expectedDurationUs;
}

class ExportEvent {
  ExportEvent({
    required this.jobId,
    required this.phase,
    this.progress,
    this.outputUri,
    this.width,
    this.height,
    this.sizeBytes,
    this.durationUs,
    this.errorCode,
    this.message,
  });
  String jobId;
  ExportPhase phase;

  /// 0..1, or null while it is not known.
  double? progress;
  String? outputUri;
  int? width;
  int? height;
  int? sizeBytes;
  int? durationUs;
  String? errorCode;
  String? message;
}

class ExportStatus {
  ExportStatus(this.projectId, this.audioOnly, this.wav, this.event);
  String projectId;
  bool audioOnly;
  bool wav;
  ExportEvent event;
}

class PreviewTextures {
  PreviewTextures({required this.picture, required this.fading});
  int picture;

  /// The clip that is disappearing in a crossfade.
  int fading;
}

class PreviewState {
  PreviewState({
    required this.positionUs,
    required this.playing,
    required this.buffering,
    required this.ended,
    this.error,
    this.fade = 0,
  });
  int positionUs;
  bool playing;
  bool buffering;
  bool ended;
  String? error;

  /// How much of the fading texture to show, from 0 to 1.
  double fade;
}

@HostApi()
abstract class MediaHost {
  @async
  List<PickedFile> pick(PickKind kind, bool multiple);
  @async
  ProbeResult probe(String uri);
  bool canRead(String uri);
  @async
  String readText(String uri, int maxBytes);

  /// Saves [header] and copies of the files as one project file where the user
  /// chooses, or at [target] in tests. False if the user chose nothing.
  @async
  bool saveProject(
    String fileName,
    String header,
    List<String> uris,
    String? target,
  );
  @async
  OpenedProject openProject(String uri);

  /// JPEG file paths in the app cache, one per requested time.
  @async
  List<String> thumbnails(String uri, List<int> timesUs, int heightPx);

  /// Peak level in dBFS for each [windowUs] of audio.
  @async
  Float64List loudness(String uri, int windowUs);

  PreviewTextures createPreview();
  void setPreview(EditPlan plan, int positionUs);
  void play();
  void pause();
  void seek(int positionUs);
  void releasePreview();

  /// The phone's voices that work without the internet, its default first.
  @async
  List<SpeechVoice> voices();
  @async
  SpeechResult speak(String text, String voice, double rate);
  void stopSpeaking();
  void openVoiceSettings();

  /// Saves a copy of speech where the user can find it. Returns the copy.
  @async
  String saveSpeech(String uri, String fileName);

  /// Deletes older narration and pictures that no project uses any more.
  void keepExtras(List<String> uris);

  void startExport(ExportRequest request);
  void cancelExport(String jobId);

  /// The running export, or a finished one that wasn't cleared. An export
  /// outlives the app's screen, so ask for it when the app opens.
  ExportStatus? exportStatus();
  void clearExport();

  void share(String uri, String mimeType);

  /// Offers [text] to other apps, such as a link to this app.
  void shareText(String text);
  void open(String uri, String mimeType);

  int freeBytes();

  /// Such as "1.2.0 (7)", to put in a problem report.
  String appVersion();
  @async
  int cacheBytes();
  @async
  void clearCache();
  void releaseUris(List<String> uris);
}

@FlutterApi()
abstract class MediaEvents {
  void onPreview(PreviewState state);
  void onExport(ExportEvent event);
}
