import 'dart:math' as math;

import 'format.dart';

/// All times are integer microseconds. Overlay positions are fractions of the
/// output canvas (0..1), and text size is a fraction of its short side.
const int kSchemaVersion = 1;
const int kMinClipUs = 100000;
const int kMinFadeUs = 100000;
const int kMaxFadeUs = 2000000;

enum CanvasRatio {
  original('Original', null),
  wide('16:9', 16 / 9),
  vertical('9:16', 9 / 16),
  square('1:1', 1),
  portrait('4:5', 4 / 5);

  const CanvasRatio(this.label, this.value);
  final String label;
  final double? value;
}

enum FitMode { fit, fill }

enum Look {
  original('Original'),
  warm('Warm'),
  cool('Cool'),
  mono('Mono');

  const Look(this.label);
  final String label;
}

/// How much background noise to take out, in the web editor's steps.
enum NoiseRemoval {
  off('Off', null),
  gentle('Gentle', 10),
  natural('Natural', 18),
  strong('Strong', 30),
  strongest('Strongest', double.infinity);

  const NoiseRemoval(this.label, this.decibels);
  final String label;
  final double? decibels;

  /// Share of the original sound that stays, or null when switched off.
  double? get kept => switch (decibels) {
    null => null,
    final db => math.pow(10, -db / 20).toDouble(),
  };
}

T _enum<T extends Enum>(List<T> values, Object? name) => values.firstWhere(
  (v) => v.name == name,
  orElse: () => throw FormatException('Unknown value "$name"'),
);

int _int(Object? v, String field, {int min = 0}) {
  if (v is! int || v < min) throw FormatException('Invalid $field');
  return v;
}

double _num(Object? v, String field, double min, double max) {
  if (v is! num || !v.isFinite || v < min || v > max) {
    throw FormatException('Invalid $field');
  }
  return v.toDouble();
}

String _str(Object? v, String field) {
  if (v is! String) throw FormatException('Invalid $field');
  return v;
}

class MediaSource {
  const MediaSource({
    required this.id,
    required this.uri,
    required this.name,
    required this.durationUs,
    required this.width,
    required this.height,
    required this.hasVideo,
    required this.hasAudio,
    this.sizeBytes = 0,
  });

  final String id;
  final String uri;
  final String name;
  final int durationUs;

  /// Display size, after applying the recording's rotation.
  final int width;
  final int height;
  final bool hasVideo;
  final bool hasAudio;
  final int sizeBytes;

  MediaSource withUri(String value) => MediaSource(
    id: id,
    uri: value,
    name: name,
    durationUs: durationUs,
    width: width,
    height: height,
    hasVideo: hasVideo,
    hasAudio: hasAudio,
    sizeBytes: sizeBytes,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'uri': uri,
    'name': name,
    'durationUs': durationUs,
    'width': width,
    'height': height,
    'hasVideo': hasVideo,
    'hasAudio': hasAudio,
    'sizeBytes': sizeBytes,
  };

  factory MediaSource.fromJson(Map<String, Object?> j) => MediaSource(
    id: _str(j['id'], 'source id'),
    uri: _str(j['uri'], 'source uri'),
    name: _str(j['name'], 'source name'),
    durationUs: _int(j['durationUs'], 'source duration', min: 1),
    width: _int(j['width'], 'source width'),
    height: _int(j['height'], 'source height'),
    hasVideo: j['hasVideo'] == true,
    hasAudio: j['hasAudio'] == true,
    sizeBytes: _int(j['sizeBytes'] ?? 0, 'source size'),
  );
}

/// The part of a recording that is shown, in fractions of its picture.
class Crop {
  const Crop(this.x, this.y, this.w, this.h);

  static const none = Crop(0, 0, 1, 1);
  static const min = .1;

  final double x, y, w, h;

  @override
  bool operator ==(Object other) =>
      other is Crop &&
      other.x == x &&
      other.y == y &&
      other.w == w &&
      other.h == h;
  @override
  int get hashCode => Object.hash(x, y, w, h);

  Map<String, Object?> toJson() => {'x': x, 'y': y, 'w': w, 'h': h};

  factory Crop.fromJson(Map<String, Object?> j) {
    final crop = Crop(
      _num(j['x'], 'crop x', 0, 1),
      _num(j['y'], 'crop y', 0, 1),
      _num(j['w'], 'crop width', .01, 1),
      _num(j['h'], 'crop height', .01, 1),
    );
    if (crop.x + crop.w > 1.0001 || crop.y + crop.h > 1.0001) {
      throw const FormatException('Invalid crop');
    }
    return crop;
  }
}

class Clip {
  const Clip({
    required this.id,
    required this.sourceId,
    required this.inUs,
    required this.outUs,
    this.speed = 1,
    this.fadeUs = 0,
    this.volume = 1,
    this.noise = NoiseRemoval.off,
    this.look = Look.original,
    this.lookIntensity = .5,
    this.crop = Crop.none,
  });

  final String id;
  final String sourceId;
  final int inUs;
  final int outUs;
  final double speed;

  /// Crossfade from the clip before, during which both play. Zero is a cut.
  final int fadeUs;
  final double volume;
  final NoiseRemoval noise;
  final Look look;
  final double lookIntensity;
  final Crop crop;

  int get sourceSpanUs => outUs - inUs;
  int get durationUs => (sourceSpanUs / speed).round();

  Clip copyWith({
    String? id,
    int? inUs,
    int? outUs,
    double? speed,
    int? fadeUs,
    double? volume,
    NoiseRemoval? noise,
    Look? look,
    double? lookIntensity,
    Crop? crop,
  }) => Clip(
    id: id ?? this.id,
    sourceId: sourceId,
    inUs: inUs ?? this.inUs,
    outUs: outUs ?? this.outUs,
    speed: speed ?? this.speed,
    fadeUs: fadeUs ?? this.fadeUs,
    volume: volume ?? this.volume,
    noise: noise ?? this.noise,
    look: look ?? this.look,
    lookIntensity: lookIntensity ?? this.lookIntensity,
    crop: crop ?? this.crop,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'sourceId': sourceId,
    'inUs': inUs,
    'outUs': outUs,
    'speed': speed,
    'fadeUs': fadeUs,
    'volume': volume,
    'noise': noise.name,
    'look': look.name,
    'lookIntensity': lookIntensity,
    if (crop != Crop.none) 'crop': crop.toJson(),
  };

  factory Clip.fromJson(Map<String, Object?> j) {
    final clip = Clip(
      id: _str(j['id'], 'clip id'),
      sourceId: _str(j['sourceId'], 'clip source'),
      inUs: _int(j['inUs'], 'clip start'),
      outUs: _int(j['outUs'], 'clip end', min: 1),
      speed: _num(j['speed'], 'speed', .25, 4),
      fadeUs: _int(j['fadeUs'] ?? 0, 'crossfade'),
      volume: _num(j['volume'], 'volume', 0, 2),
      // Missing from projects made before noise removal.
      noise: _enum(NoiseRemoval.values, j['noise'] ?? 'off'),
      look: _enum(Look.values, j['look']),
      lookIntensity: _num(j['lookIntensity'], 'filter strength', 0, 1),
      crop: j['crop'] == null
          ? Crop.none
          : Crop.fromJson((j['crop'] as Map).cast<String, Object?>()),
    );
    if (clip.outUs <= clip.inUs) throw const FormatException('Empty clip');
    return clip;
  }
}

class TextItem {
  const TextItem({
    required this.id,
    required this.text,
    required this.startUs,
    required this.endUs,
    this.x = .5,
    this.y = .85,
    this.size = .07,
    this.color = 0xFFFFFFFF,
    this.background = true,
    this.bold = true,
    this.isCaption = false,
  });

  final String id;
  final String text;
  final int startUs;
  final int endUs;
  final double x;
  final double y;
  final double size;
  final int color;
  final bool background;
  final bool bold;
  final bool isCaption;

  TextItem copyWith({
    String? text,
    int? startUs,
    int? endUs,
    double? x,
    double? y,
    double? size,
    int? color,
    bool? background,
    bool? bold,
  }) => TextItem(
    id: id,
    text: text ?? this.text,
    startUs: startUs ?? this.startUs,
    endUs: endUs ?? this.endUs,
    x: x ?? this.x,
    y: y ?? this.y,
    size: size ?? this.size,
    color: color ?? this.color,
    background: background ?? this.background,
    bold: bold ?? this.bold,
    isCaption: isCaption,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'startUs': startUs,
    'endUs': endUs,
    'x': x,
    'y': y,
    'size': size,
    'color': color,
    'background': background,
    'bold': bold,
    'isCaption': isCaption,
  };

  factory TextItem.fromJson(Map<String, Object?> j) {
    final item = TextItem(
      id: _str(j['id'], 'text id'),
      text: _str(j['text'], 'text'),
      startUs: _int(j['startUs'], 'text start'),
      endUs: _int(j['endUs'], 'text end', min: 1),
      x: _num(j['x'], 'text x', 0, 1),
      y: _num(j['y'], 'text y', 0, 1),
      size: _num(j['size'], 'text size', .01, .5),
      color: _int(j['color'], 'text color'),
      background: j['background'] == true,
      bold: j['bold'] == true,
      isCaption: j['isCaption'] == true,
    );
    if (item.endUs <= item.startUs) throw const FormatException('Empty text');
    return item;
  }
}

/// Most areas that can be hidden in one project. The engine has the same limit.
const int kMaxHidden = 16;

enum MarkKind {
  blur('Blur', hides: true),
  pixels('Pixels', hides: true),
  black('Black', hides: true),
  arrow('Arrow'),
  box('Box'),
  circle('Circle'),
  highlight('Highlight'),
  spotlight('Spotlight'),
  icon('Icon'),
  callout('Callout'),
  click('Click ring'),
  image('Image'),
  drawing('Drawing');

  const MarkKind(this.label, {this.hides = false});
  final String label;

  /// Whether it covers private details rather than pointing something out.
  final bool hides;
}

/// How a shape appears, moves and disappears.
enum MarkMotion {
  none('None'),
  fade('Fade'),
  slide('Slide in'),
  move('Move');

  const MarkMotion(this.label);
  final String label;
}

const int kMotionEaseUs = 350000;
const int kMaxStrokes = 100;
const int kMaxStrokePoints = 2000;

/// A line drawn by hand. [points] holds x and y in turn, in fractions of the
/// drawing's box, and [width] is a fraction of the box's width.
class Stroke {
  const Stroke(this.points, this.width, this.color);
  final List<double> points;
  final double width;
  final int color;

  static double _short(double v) => (v * 10000).roundToDouble() / 10000;

  Map<String, Object?> toJson() => {
    'points': [for (final p in points) _short(p)],
    'width': width,
    'color': color,
  };

  factory Stroke.fromJson(Map<String, Object?> j) {
    final points = [
      for (final p in j['points'] as List) _num(p, 'point', -1000, 1000),
    ];
    if (points.isEmpty ||
        points.length.isOdd ||
        points.length > kMaxStrokePoints * 2) {
      throw const FormatException('Invalid line');
    }
    return Stroke(
      points,
      _num(j['width'], 'line width', 0, 1),
      _int(j['color'], 'line color'),
    );
  }
}

/// An area to hide or a shape on the picture. [x] and [y] are its centre, and
/// everything is a fraction of the canvas. It can lie outside the canvas after
/// the canvas changes, because it stays on the footage it was put on.
class Mark {
  const Mark({
    required this.id,
    required this.kind,
    required this.startUs,
    required this.endUs,
    this.x = .5,
    this.y = .5,
    this.w = .4,
    this.h = .2,
    this.color = 0xFFF87171,
    this.left = false,
    this.down = false,
    this.text = '',
    this.icon = 'check',
    this.uri = '',
    this.strokes = const [],
    this.motion = MarkMotion.none,
    this.moveX = 0,
    this.moveY = 0,
  });

  final String id;
  final MarkKind kind;
  final int startUs, endUs;
  final double x, y, w, h;
  final int color;

  /// Where an arrow points. It points right and up otherwise.
  final bool left, down;

  /// What a callout says.
  final String text;
  final String icon;

  /// The app's own copy of a picture.
  final String uri;
  final List<Stroke> strokes;
  final MarkMotion motion;

  /// How far it has moved at the end, for [MarkMotion.move].
  final double moveX, moveY;

  Mark copyWith({
    MarkKind? kind,
    int? startUs,
    int? endUs,
    double? x,
    double? y,
    double? w,
    double? h,
    int? color,
    bool? left,
    bool? down,
    String? text,
    String? icon,
    String? uri,
    List<Stroke>? strokes,
    MarkMotion? motion,
    double? moveX,
    double? moveY,
  }) => Mark(
    id: id,
    kind: kind ?? this.kind,
    startUs: startUs ?? this.startUs,
    endUs: endUs ?? this.endUs,
    x: x ?? this.x,
    y: y ?? this.y,
    w: w ?? this.w,
    h: h ?? this.h,
    color: color ?? this.color,
    left: left ?? this.left,
    down: down ?? this.down,
    text: text ?? this.text,
    icon: icon ?? this.icon,
    uri: uri ?? this.uri,
    strokes: strokes ?? this.strokes,
    motion: motion ?? this.motion,
    moveX: moveX ?? this.moveX,
    moveY: moveY ?? this.moveY,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'startUs': startUs,
    'endUs': endUs,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'color': color,
    'left': left,
    'down': down,
    if (kind == MarkKind.callout) 'text': text,
    if (kind == MarkKind.icon) 'icon': icon,
    if (kind == MarkKind.image) 'uri': uri,
    if (strokes.isNotEmpty) 'strokes': [for (final s in strokes) s.toJson()],
    if (motion != MarkMotion.none) 'motion': motion.name,
    if (moveX != 0) 'moveX': moveX,
    if (moveY != 0) 'moveY': moveY,
  };

  factory Mark.fromJson(Map<String, Object?> j) {
    final mark = Mark(
      id: _str(j['id'], 'mark id'),
      kind: _enum(MarkKind.values, j['kind']),
      startUs: _int(j['startUs'], 'mark start'),
      endUs: _int(j['endUs'], 'mark end', min: 1),
      x: _num(j['x'], 'mark x', -1000, 1000),
      y: _num(j['y'], 'mark y', -1000, 1000),
      w: _num(j['w'], 'mark width', 0, 1000),
      h: _num(j['h'], 'mark height', 0, 1000),
      color: _int(j['color'], 'mark color'),
      left: j['left'] == true,
      down: j['down'] == true,
      text: (j['text'] ?? '') as String,
      icon: (j['icon'] ?? 'check') as String,
      uri: (j['uri'] ?? '') as String,
      strokes: [
        for (final s in (j['strokes'] ?? const []) as List)
          Stroke.fromJson((s as Map).cast<String, Object?>()),
      ],
      motion: j['motion'] == null
          ? MarkMotion.none
          : _enum(MarkMotion.values, j['motion']),
      moveX: _num(j['moveX'] ?? 0, 'move', -1000, 1000),
      moveY: _num(j['moveY'] ?? 0, 'move', -1000, 1000),
    );
    if (mark.endUs <= mark.startUs) throw const FormatException('Empty mark');
    return mark;
  }
}

const int kMaxSoundFadeUs = 5000000;

const double kMinZoom = 1.1;
const double kMaxZoom = 3;
const int kZoomEaseUs = 350000;

/// Moves closer to a part of the picture for a while. [x] and [y] are the
/// middle of what is shown, in fractions of the canvas.
class Zoom {
  const Zoom({
    required this.id,
    required this.startUs,
    required this.endUs,
    this.scale = 1.5,
    this.x = .5,
    this.y = .5,
  });

  final String id;
  final int startUs, endUs;
  final double scale, x, y;

  /// Keeps the shown part inside the picture.
  Zoom copyWith({
    int? startUs,
    int? endUs,
    double? scale,
    double? x,
    double? y,
  }) {
    final k = (scale ?? this.scale).clamp(kMinZoom, kMaxZoom).toDouble();
    final half = .5 / k;
    return Zoom(
      id: id,
      startUs: startUs ?? this.startUs,
      endUs: endUs ?? this.endUs,
      scale: k,
      x: (x ?? this.x).clamp(half, 1 - half).toDouble(),
      y: (y ?? this.y).clamp(half, 1 - half).toDouble(),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'startUs': startUs,
    'endUs': endUs,
    'scale': scale,
    'x': x,
    'y': y,
  };

  factory Zoom.fromJson(Map<String, Object?> j) {
    final zoom = Zoom(
      id: _str(j['id'], 'zoom id'),
      startUs: _int(j['startUs'], 'zoom start'),
      endUs: _int(j['endUs'], 'zoom end', min: 1),
      scale: _num(j['scale'], 'zoom', 1, kMaxZoom),
      x: _num(j['x'], 'zoom x', 0, 1),
      y: _num(j['y'], 'zoom y', 0, 1),
    );
    if (zoom.endUs <= zoom.startUs) throw const FormatException('Empty zoom');
    return zoom;
  }
}

enum PresenterShape { box, rounded, circle }

/// What to do with the surroundings of the person in the second video.
enum PresenterEffect { original, blur, remove }

/// A small second video on top of the picture. Places and sizes are fractions of
/// the canvas, counted from its middle like those of marks.
class Presenter {
  const Presenter({
    required this.sourceId,
    required this.startUs,
    required this.inUs,
    required this.outUs,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.shape = PresenterShape.rounded,
    this.outline,
    this.effect = PresenterEffect.original,
    this.volume = 1,
    this.muteMain = false,
  });

  static const minSize = .08, maxVolume = 2.0;

  final String sourceId;

  /// When it appears, in the project's time.
  final int startUs;

  /// The part of the second recording that is shown.
  final int inUs, outUs;
  final double x, y, w, h;
  final PresenterShape shape;
  final int? outline;
  final PresenterEffect effect;
  final double volume;
  final bool muteMain;

  Presenter copyWith({
    int? startUs,
    int? inUs,
    int? outUs,
    double? x,
    double? y,
    double? w,
    double? h,
    PresenterShape? shape,
    int? Function()? outline,
    PresenterEffect? effect,
    double? volume,
    bool? muteMain,
  }) {
    final nw = (w ?? this.w).clamp(minSize, 1.0).toDouble();
    final nh = (h ?? this.h).clamp(minSize, 1.0).toDouble();
    return Presenter(
      sourceId: sourceId,
      startUs: startUs ?? this.startUs,
      inUs: inUs ?? this.inUs,
      outUs: outUs ?? this.outUs,
      x: (x ?? this.x).clamp(nw / 2, 1 - nw / 2).toDouble(),
      y: (y ?? this.y).clamp(nh / 2, 1 - nh / 2).toDouble(),
      w: nw,
      h: nh,
      shape: shape ?? this.shape,
      outline: outline == null ? this.outline : outline(),
      effect: effect ?? this.effect,
      volume: volume ?? this.volume,
      muteMain: muteMain ?? this.muteMain,
    );
  }

  Map<String, Object?> toJson() => {
    'sourceId': sourceId,
    'startUs': startUs,
    'inUs': inUs,
    'outUs': outUs,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'shape': shape.name,
    if (outline != null) 'outline': outline,
    'effect': effect.name,
    'volume': volume,
    'muteMain': muteMain,
  };

  factory Presenter.fromJson(Map<String, Object?> j) {
    final inUs = _int(j['inUs'], 'presenter start', min: 0);
    return Presenter(
      sourceId: _str(j['sourceId'], 'presenter source'),
      startUs: _int(j['startUs'], 'presenter time', min: 0),
      inUs: inUs,
      outUs: _int(j['outUs'], 'presenter end', min: inUs + 1),
      x: _num(j['x'], 'presenter place', 0, 1),
      y: _num(j['y'], 'presenter place', 0, 1),
      w: _num(j['w'], 'presenter size', minSize, 1),
      h: _num(j['h'], 'presenter size', minSize, 1),
      shape: _enum(PresenterShape.values, j['shape']),
      outline: j['outline'] == null
          ? null
          : _int(j['outline'], 'presenter outline'),
      effect: _enum(PresenterEffect.values, j['effect']),
      volume: _num(j['volume'], 'presenter volume', 0, maxVolume),
      muteMain: j['muteMain'] == true,
    );
  }
}

enum BackgroundMode { blur, color, image }

/// Replaces what is behind the people in the picture.
class Background {
  const Background({
    this.mode = BackgroundMode.blur,
    this.blur = .015,
    this.color = 0xFFE5E7EB,
    this.uri = '',
  });

  static const minBlur = .004, maxBlur = .037;

  final BackgroundMode mode;

  /// A fraction of the picture's short side.
  final double blur;
  final int color;

  /// The app's own copy of a picture, for [BackgroundMode.image].
  final String uri;

  Background copyWith({
    BackgroundMode? mode,
    double? blur,
    int? color,
    String? uri,
  }) => Background(
    mode: mode ?? this.mode,
    blur: blur ?? this.blur,
    color: color ?? this.color,
    uri: uri ?? this.uri,
  );

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'blur': blur,
    'color': color,
    'uri': uri,
  };

  factory Background.fromJson(Map<String, Object?> j) {
    final mode = _enum(BackgroundMode.values, j['mode']);
    final uri = (j['uri'] ?? '') as String;
    return Background(
      mode: mode == BackgroundMode.image && uri.isEmpty
          ? BackgroundMode.color
          : mode,
      blur: _num(j['blur'], 'background blur', minBlur, maxBlur),
      color: _int(j['color'], 'background color'),
      uri: uri,
    );
  }
}

/// A backdrop around the finished picture. Sizes are fractions of the short
/// side, like on the web.
class Backdrop {
  const Backdrop({
    this.ratio = CanvasRatio.original,
    this.padding = .08,
    this.radius = .03,
    this.shadow = .03,
    this.color = 0xFF243047,
    this.uri = '',
  });

  static const maxPadding = .25, maxRadius = .25, maxShadow = .1;

  final CanvasRatio ratio;
  final double padding, radius, shadow;
  final int color;

  /// The app's own copy of a picture, or empty for just the color.
  final String uri;

  Backdrop copyWith({
    CanvasRatio? ratio,
    double? padding,
    double? radius,
    double? shadow,
    int? color,
    String? uri,
  }) => Backdrop(
    ratio: ratio ?? this.ratio,
    padding: padding ?? this.padding,
    radius: radius ?? this.radius,
    shadow: shadow ?? this.shadow,
    color: color ?? this.color,
    uri: uri ?? this.uri,
  );

  Map<String, Object?> toJson() => {
    'ratio': ratio.name,
    'padding': padding,
    'radius': radius,
    'shadow': shadow,
    'color': color,
    'uri': uri,
  };

  factory Backdrop.fromJson(Map<String, Object?> j) => Backdrop(
    ratio: _enum(CanvasRatio.values, j['ratio']),
    padding: _num(j['padding'], 'padding', 0, maxPadding),
    radius: _num(j['radius'], 'corners', 0, maxRadius),
    shadow: _num(j['shadow'], 'shadow', 0, maxShadow),
    color: _int(j['color'], 'backdrop color'),
    uri: (j['uri'] ?? '') as String,
  );
}

/// Speech made from [text], stored in the app's own folder.
class Narration {
  const Narration({
    required this.id,
    required this.uri,
    required this.text,
    required this.voice,
    required this.durationUs,
    required this.startUs,
    this.rate = 1,
    this.volume = 1,
  });

  final String id;
  final String uri;
  final String text;
  final String voice;
  final int durationUs;
  final int startUs;
  final double rate;
  final double volume;

  int get endUs => startUs + durationUs;

  Narration copyWith({int? startUs, double? volume, String? uri}) => Narration(
    id: id,
    uri: uri ?? this.uri,
    text: text,
    voice: voice,
    durationUs: durationUs,
    startUs: startUs ?? this.startUs,
    rate: rate,
    volume: volume ?? this.volume,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'uri': uri,
    'text': text,
    'voice': voice,
    'durationUs': durationUs,
    'startUs': startUs,
    'rate': rate,
    'volume': volume,
  };

  factory Narration.fromJson(Map<String, Object?> j) => Narration(
    id: _str(j['id'], 'narration id'),
    uri: _str(j['uri'], 'narration file'),
    text: _str(j['text'], 'narration text'),
    voice: _str(j['voice'], 'voice'),
    durationUs: _int(j['durationUs'], 'narration length', min: 1),
    startUs: _int(j['startUs'], 'narration start'),
    rate: _num(j['rate'], 'narration speed', .5, 2),
    volume: _num(j['volume'], 'narration volume', 0, 2),
  );
}

/// The non-destructive edit. Originals are only ever referenced by URI.
class EditDoc {
  const EditDoc({
    this.sources = const [],
    this.clips = const [],
    this.texts = const [],
    this.narrations = const [],
    this.marks = const [],
    this.zooms = const [],
    this.levelSpeech = false,
    this.fadeInUs = 0,
    this.fadeOutUs = 0,
    this.backdrop,
    this.presenter,
    this.background,
    this.ratio = CanvasRatio.original,
    this.fit = FitMode.fit,
  });

  final List<MediaSource> sources;
  final List<Clip> clips;
  final List<TextItem> texts;
  final List<Narration> narrations;
  final List<Mark> marks;
  final List<Zoom> zooms;

  /// Brings quiet and loud speech closer together.
  final bool levelSpeech;

  /// How long the sound takes to appear and disappear.
  final int fadeInUs, fadeOutUs;
  final Backdrop? backdrop;
  final Presenter? presenter;
  final Background? background;
  final CanvasRatio ratio;
  final FitMode fit;

  int get durationUs =>
      clips.fold(0, (total, c) => total + c.durationUs - c.fadeUs);

  /// Longest crossfade that fits before clip [index], given its neighbours'.
  static int maxFadeUs(List<Clip> clips, int index) {
    if (index < 1 || index >= clips.length) return 0;
    final before = clips[index - 1], clip = clips[index];
    final next = index + 1 < clips.length ? clips[index + 1].fadeUs : 0;
    final fits = math.min(
      before.durationUs - before.fadeUs - kMinClipUs,
      clip.durationUs - next - kMinClipUs,
    );
    return fits < kMinFadeUs ? 0 : math.min(fits, kMaxFadeUs);
  }

  /// Shortens crossfades that no longer fit their clips.
  static List<Clip> fitFades(List<Clip> clips) {
    if (clips.every((c) => c.fadeUs == 0)) return clips;
    final result = [...clips];
    for (var i = 0; i < result.length; i++) {
      // Earlier joins win: later ones are measured against what is left.
      final max = maxFadeUs(result.sublist(0, i + 1), i);
      if (result[i].fadeUs > max) {
        result[i] = result[i].copyWith(fadeUs: max);
      }
    }
    return result;
  }

  MediaSource source(Clip clip) =>
      sources.firstWhere((s) => s.id == clip.sourceId);

  /// What to call a file on screen, such as "Trip.mp4" or "Video 2".
  String sourceLabel(MediaSource source) {
    if (readableName(source.name) != null) return source.name;
    final alike = sources.where((s) => s.hasVideo == source.hasVideo).toList();
    final number = alike.indexWhere((s) => s.id == source.id) + 1;
    return '${source.hasVideo ? 'Video' : 'Audio'} $number';
  }

  MediaSource? get presenterSource => presenter == null
      ? null
      : sources.where((s) => s.id == presenter!.sourceId).firstOrNull;

  /// Whether the second video is on screen at some point.
  bool get presenterShown =>
      hasVideo &&
      (presenterSource?.hasVideo ?? false) &&
      presenter!.startUs < durationUs;

  bool get presenterHeard =>
      presenterShown && presenterSource!.hasAudio && presenter!.volume > 0;

  /// Without recordings that nothing uses any more.
  EditDoc get tidy {
    final used = {for (final c in clips) c.sourceId, ?presenter?.sourceId};
    return copyWith(
      sources: [
        for (final s in sources)
          if (used.contains(s.id)) s,
      ],
    );
  }

  bool get hasVideo => clips.any((c) => source(c).hasVideo);
  bool get hasAudio =>
      (presenter?.muteMain != true &&
          clips.any((c) => source(c).hasAudio && c.volume > 0)) ||
      presenterHeard ||
      narrations.any((n) => n.volume > 0);

  /// Largest canvas supported by the sources without upscaling.
  ({int width, int height}) get canvas {
    final first = clips.where((c) => source(c).hasVideo).firstOrNull;
    if (first == null ||
        source(first).width == 0 ||
        source(first).height == 0) {
      return (width: 0, height: 0);
    }
    final w = source(first).width * first.crop.w;
    final h = source(first).height * first.crop.h;
    final short = math.min(w, h);
    final aspect = ratio.value ?? w / h;
    return aspect >= 1
        ? (width: _even(short * aspect), height: _even(short))
        : (width: _even(short), height: _even(short / aspect));
  }

  /// [canvas] scaled so its short side is at most [shortSide].
  ({int width, int height}) canvasFor(int shortSide) {
    final c = canvas;
    final short = math.min(c.width, c.height);
    if (short == 0 || short <= shortSide) return c;
    final k = shortSide / short;
    return (width: _even(c.width * k), height: _even(c.height * k));
  }

  /// The finished picture, with its backdrop.
  ({int width, int height}) outputFor(int shortSide) {
    final c = canvasFor(shortSide);
    final aspect = backdrop?.ratio.value;
    if (aspect == null || c.width == 0) return c;
    final short = math.min(c.width, c.height).toDouble();
    return aspect >= 1
        ? (width: _even(short * aspect), height: _even(short))
        : (width: _even(short), height: _even(short / aspect));
  }

  /// How much of [outputFor] the canvas takes, in its middle.
  ({double w, double h}) get inset {
    final b = backdrop;
    if (b == null || !hasVideo) return (w: 1, h: 1);
    final c = canvasFor(1080), o = outputFor(1080);
    final pad = math.min(o.width, o.height) * b.padding;
    final k = math.min(
      (o.width - 2 * pad) / c.width,
      (o.height - 2 * pad) / c.height,
    );
    return (w: c.width * k / o.width, h: c.height * k / o.height);
  }

  /// Every file this edit uses.
  Set<String> get uris => {
    for (final s in sources) s.uri,
    for (final n in narrations) n.uri,
    for (final m in marks)
      if (m.kind == MarkKind.image) m.uri,
    if (backdrop case Backdrop(:final uri) when uri.isNotEmpty) uri,
    if (background case Background(:final uri) when uri.isNotEmpty) uri,
  };

  /// The same edit with its files somewhere else.
  EditDoc withUris(String Function(String) to) => copyWith(
    sources: [for (final s in sources) s.withUri(to(s.uri))],
    narrations: [for (final n in narrations) n.copyWith(uri: to(n.uri))],
    marks: [
      for (final m in marks)
        m.kind == MarkKind.image ? m.copyWith(uri: to(m.uri)) : m,
    ],
    backdrop: () => switch (backdrop) {
      final b? when b.uri.isNotEmpty => b.copyWith(uri: to(b.uri)),
      final b => b,
    },
    background: () => switch (background) {
      final b? when b.uri.isNotEmpty => b.copyWith(uri: to(b.uri)),
      final b => b,
    },
  );

  /// Without what changes where things are on the preview.
  EditDoc get flat => copyWith(zooms: const [], backdrop: () => null);

  static int _even(double v) => math.max(2, (v / 2).round() * 2);

  EditDoc copyWith({
    List<MediaSource>? sources,
    List<Clip>? clips,
    List<TextItem>? texts,
    List<Narration>? narrations,
    List<Mark>? marks,
    List<Zoom>? zooms,
    bool? levelSpeech,
    int? fadeInUs,
    int? fadeOutUs,
    Backdrop? Function()? backdrop,
    Presenter? Function()? presenter,
    Background? Function()? background,
    CanvasRatio? ratio,
    FitMode? fit,
  }) => EditDoc(
    sources: sources ?? this.sources,
    clips: clips ?? this.clips,
    texts: texts ?? this.texts,
    narrations: narrations ?? this.narrations,
    marks: marks ?? this.marks,
    zooms: zooms ?? this.zooms,
    levelSpeech: levelSpeech ?? this.levelSpeech,
    fadeInUs: fadeInUs ?? this.fadeInUs,
    fadeOutUs: fadeOutUs ?? this.fadeOutUs,
    backdrop: backdrop == null ? this.backdrop : backdrop(),
    presenter: presenter == null ? this.presenter : presenter(),
    background: background == null ? this.background : background(),
    ratio: ratio ?? this.ratio,
    fit: fit ?? this.fit,
  );

  Map<String, Object?> toJson() => {
    'schema': kSchemaVersion,
    'sources': [for (final s in sources) s.toJson()],
    'clips': [for (final c in clips) c.toJson()],
    'texts': [for (final t in texts) t.toJson()],
    'narrations': [for (final n in narrations) n.toJson()],
    'marks': [for (final m in marks) m.toJson()],
    'zooms': [for (final z in zooms) z.toJson()],
    'levelSpeech': levelSpeech,
    'fadeInUs': fadeInUs,
    'fadeOutUs': fadeOutUs,
    if (backdrop != null) 'backdrop': backdrop!.toJson(),
    if (presenter != null) 'presenter': presenter!.toJson(),
    if (background != null) 'background': background!.toJson(),
    'ratio': ratio.name,
    'fit': fit.name,
  };

  factory EditDoc.fromJson(Map<String, Object?> j) {
    if (j['schema'] != kSchemaVersion) {
      throw const FormatException(
        'This project was made with a different version of FreeEdit.',
      );
    }
    List<T> list<T>(String key, T Function(Map<String, Object?>) read) => [
      for (final v in (j[key] as List? ?? const []))
        read((v as Map).cast<String, Object?>()),
    ];
    final doc = EditDoc(
      sources: list('sources', MediaSource.fromJson),
      clips: fitFades(list('clips', Clip.fromJson)),
      texts: list('texts', TextItem.fromJson),
      narrations: list('narrations', Narration.fromJson),
      marks: list('marks', Mark.fromJson),
      zooms: list('zooms', Zoom.fromJson),
      levelSpeech: j['levelSpeech'] == true,
      fadeInUs: _int(j['fadeInUs'] ?? 0, 'fade in').clamp(0, kMaxSoundFadeUs),
      fadeOutUs: _int(
        j['fadeOutUs'] ?? 0,
        'fade out',
      ).clamp(0, kMaxSoundFadeUs),
      presenter: j['presenter'] == null
          ? null
          : Presenter.fromJson((j['presenter'] as Map).cast<String, Object?>()),
      background: j['background'] == null
          ? null
          : Background.fromJson(
              (j['background'] as Map).cast<String, Object?>(),
            ),
      backdrop: j['backdrop'] == null
          ? null
          : Backdrop.fromJson((j['backdrop'] as Map).cast<String, Object?>()),
      ratio: _enum(CanvasRatio.values, j['ratio']),
      fit: _enum(FitMode.values, j['fit']),
    );
    for (final clip in doc.clips) {
      final source = doc.sources.where((s) => s.id == clip.sourceId);
      if (source.isEmpty || clip.outUs > source.first.durationUs) {
        throw const FormatException('A clip refers to missing media.');
      }
    }
    return doc;
  }
}

class Project {
  const Project({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    required this.doc,
  });

  final String id;
  final String name;
  final DateTime createdAt;
  final DateTime updatedAt;
  final EditDoc doc;
}
