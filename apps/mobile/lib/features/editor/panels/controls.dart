import 'package:flutter/material.dart' hide Clip;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/format.dart';
import '../../../domain/project.dart';
import '../../../services/media/media_engine.dart';
import 'clip_panels.dart';

/// Colours for text and shapes.
const kMarkColors = {
  0xFFFFFFFF: 'White',
  0xFF171717: 'Black',
  0xFFFACC15: 'Yellow',
  0xFF8AB4F8: 'Blue',
  0xFFF87171: 'Red',
};

String easeText(double us) =>
    us == 0 ? 'At once' : '${(us / 1000000).toStringAsFixed(2)} s';

/// A few colors by name, and any other.
class ColorRow extends StatelessWidget {
  const ColorRow({
    super.key,
    this.label = 'Color',
    this.options = kMarkColors,
    required this.value,
    required this.onChanged,
    this.onNone,
  });
  final String label;
  final Map<int, String> options;
  final int? value;
  final ValueChanged<int> onChanged;

  /// Also offers to have no color.
  final VoidCallback? onNone;

  static const _other = -1;

  @override
  Widget build(BuildContext context) {
    final known = value == null || options.containsKey(value);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: ChoiceRow<int?>(
            label: label,
            options: {
              if (onNone != null) null: 'None',
              ...options,
              _other: 'Other…',
            },
            value: known ? value : _other,
            onChanged: (v) async {
              if (v == null) return onNone!();
              if (v != _other) return onChanged(v);
              final picked = await pickColor(
                context,
                value ?? options.keys.first,
              );
              if (picked != null && context.mounted) onChanged(picked);
            },
          ),
        ),
        if (!known)
          Container(
            width: 28,
            height: 28,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: Color(value!),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: context.fe.muted),
            ),
          ),
      ],
    );
  }
}

Future<int?> pickColor(BuildContext context, int initial) => showDialog<int>(
  context: context,
  builder: (context) => _ColorDialog(initial),
);

class _ColorDialog extends StatefulWidget {
  const _ColorDialog(this.initial);
  final int initial;

  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late HSVColor _color = HSVColor.fromColor(Color(widget.initial | 0xFF000000));
  late final _code = TextEditingController(text: _hex);

  int get _argb => _color.toColor().toARGB32();
  String get _hex =>
      (_argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _set(HSVColor color) => setState(() {
    _color = color;
    _code.text = _hex;
  });

  void _typed(String text) {
    final value = text.length == 6 ? int.tryParse(text, radix: 16) : null;
    if (value == null) return;
    setState(() => _color = HSVColor.fromColor(Color(value | 0xFF000000)));
  }

  @override
  Widget build(BuildContext context) {
    String share(double v) => '${(v * 100).round()}%';
    return AlertDialog(
      title: const Text('Choose a color'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Container(
              height: 48,
              decoration: BoxDecoration(
                color: _color.toColor(),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: context.fe.border),
              ),
            ),
            LabeledSlider(
              label: 'Hue',
              value: _color.hue,
              min: 0,
              max: 360,
              format: (v) => '${v.round()}°',
              onChanged: (v) => _set(_color.withHue(v)),
            ),
            LabeledSlider(
              label: 'Strength',
              value: _color.saturation,
              min: 0,
              max: 1,
              format: share,
              onChanged: (v) => _set(_color.withSaturation(v)),
            ),
            LabeledSlider(
              label: 'Brightness',
              value: _color.value,
              min: 0,
              max: 1,
              format: share,
              onChanged: (v) => _set(_color.withValue(v)),
            ),
            TextField(
              controller: _code,
              decoration: const InputDecoration(
                labelText: 'Color code',
                prefixText: '#',
              ),
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
                LengthLimitingTextInputFormatter(6),
              ],
              onChanged: _typed,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _argb),
          child: const Text('Use color'),
        ),
      ],
    );
  }
}

/// Moves and resizes something while it shows.
class MotionControls extends StatelessWidget {
  const MotionControls({
    super.key,
    required this.motion,
    required this.onChanged,
  });
  final Motion motion;
  final ValueChanged<Motion> onChanged;

  @override
  Widget build(BuildContext context) {
    String share(double v) => '${(v * 100).round()}%';
    Widget slider(
      String label,
      double value,
      double min,
      double max,
      Motion Function(double) next,
    ) => LabeledSlider(
      label: label,
      value: value.clamp(min, max),
      min: min,
      max: max,
      format: share,
      onChanged: (v) => onChanged(next(v)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        slider(
          'Move right (left if negative)',
          motion.dx,
          -1,
          1,
          (v) => motion.copyWith(dx: v),
        ),
        slider(
          'Move down (up if negative)',
          motion.dy,
          -1,
          1,
          (v) => motion.copyWith(dy: v),
        ),
        slider(
          'Size at the start',
          motion.from,
          1,
          Motion.maxZoom,
          (v) => motion.copyWith(from: v),
        ),
        slider(
          'Size at the end',
          motion.to,
          1,
          Motion.maxZoom,
          (v) => motion.copyWith(to: v),
        ),
      ],
    );
  }
}

/// [MotionControls] that only show once they are wanted.
class MotionSwitch extends StatefulWidget {
  const MotionSwitch({
    super.key,
    required this.motion,
    required this.onChanged,
  });
  final Motion motion;
  final ValueChanged<Motion> onChanged;

  @override
  State<MotionSwitch> createState() => _MotionSwitchState();
}

class _MotionSwitchState extends State<MotionSwitch> {
  late bool _on = widget.motion != Motion.none;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Move or grow over time'),
        value: _on,
        onChanged: (v) {
          setState(() => _on = v);
          widget.onChanged(v ? const Motion(to: 1.3) : Motion.none);
        },
      ),
      if (_on)
        MotionControls(motion: widget.motion, onChanged: widget.onChanged),
    ],
  );
}

/// How a text or a caption looks.
class TextLook extends StatelessWidget {
  const TextLook({super.key, required this.item, required this.onChanged});
  final TextItem item;
  final ValueChanged<TextItem> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      ChoiceRow(
        label: 'Position',
        options: const {0: 'Top', 1: 'Center', 2: 'Bottom'},
        value: switch (item.y) {
          < .33 => 0,
          < .67 => 1,
          _ => 2,
        },
        onChanged: (v) => onChanged(
          item.copyWith(
            x: .5,
            y: [.12, .5, if (item.isCaption) .9 else .85][v],
          ),
        ),
      ),
      LabeledSlider(
        label: 'Size',
        value: item.size,
        min: .03,
        max: .2,
        divisions: 34,
        format: (v) => '${(v * 1000).round()}',
        onChanged: (v) => onChanged(item.copyWith(size: v)),
      ),
      ColorRow(
        value: item.color,
        onChanged: (v) => onChanged(item.copyWith(color: v)),
      ),
      ChoiceRow(
        label: 'Font',
        options: {for (final f in TextFont.values) f: f.label},
        value: item.font,
        onChanged: (v) => onChanged(item.copyWith(font: v)),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Bold'),
        value: item.bold,
        onChanged: (v) => onChanged(item.copyWith(bold: v)),
      ),
      ChoiceRow(
        label: 'Background',
        options: {for (final b in TextBox.values) b: b.label},
        value: item.box,
        onChanged: (v) => onChanged(
          item.copyWith(
            box: v,
            // White can't be read on white, nor black on black.
            color: switch ((v, item.color)) {
              (TextBox.light, 0xFFFFFFFF) => 0xFF171717,
              (TextBox.dark, 0xFF171717) => 0xFFFFFFFF,
              _ => null,
            },
          ),
        ),
      ),
    ],
  );
}

/// The look that was copied last, for as long as the app runs.
class CopiedStyle extends Notifier<({TextItem? text, Mark? mark})> {
  @override
  ({TextItem? text, Mark? mark}) build() => (text: null, mark: null);
  void text(TextItem item) => state = (text: item, mark: state.mark);
  void mark(Mark mark) => state = (text: state.text, mark: mark);
}

final copiedStyleProvider =
    NotifierProvider<CopiedStyle, ({TextItem? text, Mark? mark})>(
      CopiedStyle.new,
    );

/// Duplicating something and carrying its look over. Null hides a button.
class CopyButtons extends StatelessWidget {
  const CopyButtons({super.key, this.onDuplicate, this.onCopy, this.onPaste});
  final VoidCallback? onDuplicate, onCopy, onPaste;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    children: [
      for (final (label, icon, action) in [
        ('Duplicate', Icons.control_point_duplicate, onDuplicate),
        ('Copy style', Icons.format_paint_outlined, onCopy),
        ('Paste style', Icons.format_paint, onPaste),
      ])
        if (action != null)
          TextButton.icon(
            onPressed: action,
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
    ],
  );
}

/// Lets the user pick a picture. Returns null if they don't, or it fails.
Future<PickedPicture?> pickPicture(BuildContext context, WidgetRef ref) async {
  try {
    final host = ref.read(mediaProvider).host;
    final file = (await host.pick(PickKind.image, false)).firstOrNull;
    if (file == null) return null;
    return (uri: file.uri, width: file.width ?? 1, height: file.height ?? 1);
  } on PlatformException catch (e) {
    if (context.mounted) showMessage(context, MediaEngine.errorText(e));
    return null;
  }
}

typedef PickedPicture = ({String uri, int width, int height});

enum _Fill { none, color, picture }

/// What is inside a box, a circle or closed lines.
class FillControls extends ConsumerWidget {
  const FillControls({super.key, required this.mark, required this.onChanged});
  final Mark mark;
  final ValueChanged<Mark> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = mark.fillUri.isNotEmpty
        ? _Fill.picture
        : mark.fill != null
        ? _Fill.color
        : _Fill.none;
    Future<void> pick() async {
      final picture = await pickPicture(context, ref);
      if (picture == null || !context.mounted) return;
      onChanged(mark.copyWith(fill: () => null, fillUri: picture.uri));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ChoiceRow(
          label: 'Fill',
          options: const {
            _Fill.none: 'Empty',
            _Fill.color: 'Color',
            _Fill.picture: 'Picture',
          },
          value: now,
          onChanged: (v) => switch (v) {
            _Fill.none => onChanged(
              mark.copyWith(fill: () => null, fillUri: ''),
            ),
            _Fill.color => onChanged(
              mark.copyWith(fill: () => mark.fill ?? 0xFFFACC15, fillUri: ''),
            ),
            _Fill.picture => pick(),
          },
        ),
        if (now == _Fill.color)
          ColorRow(
            label: 'Fill color',
            value: mark.fill,
            onChanged: (v) => onChanged(mark.copyWith(fill: () => v)),
          ),
        if (now == _Fill.picture)
          OutlinedButton.icon(
            onPressed: pick,
            icon: const Icon(Icons.image_outlined),
            label: const Text('Choose another picture'),
          ),
      ],
    );
  }
}

/// Chooses a part of the timeline between two times of the project.
class PartFields extends StatelessWidget {
  const PartFields({
    super.key,
    required this.startUs,
    required this.endUs,
    required this.minUs,
    required this.maxUs,
    required this.now,
    required this.onChanged,
  });
  final int startUs, endUs, minUs, maxUs;

  /// Where the playhead is.
  final int Function() now;
  final void Function(int startUs, int endUs, {required bool atEnd}) onChanged;

  void _start(int us) =>
      onChanged(us.clamp(minUs, endUs - kMinClipUs), endUs, atEnd: false);
  void _end(int us) =>
      onChanged(startUs, us.clamp(startUs + kMinClipUs, maxUs), atEnd: true);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (maxUs - minUs > kMinClipUs * 2)
        RangeSlider(
          values: RangeValues(startUs.toDouble(), endUs.toDouble()),
          min: minUs.toDouble(),
          max: maxUs.toDouble(),
          semanticFormatterCallback: (v) => timecode(v.round(), tenths: true),
          onChanged: (v) {
            if (v.start.round() != startUs) _start(v.start.round());
            if (v.end.round() != endUs) _end(v.end.round());
          },
        ),
      TimeField(label: 'From', valueUs: startUs, onChanged: _start),
      TimeField(label: 'To', valueUs: endUs, onChanged: _end),
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            onPressed: () {
              final at = now().clamp(minUs, maxUs - kMinClipUs);
              onChanged(
                at,
                endUs < at + kMinClipUs ? maxUs : endUs,
                atEnd: false,
              );
            },
            child: const Text('Start at playhead'),
          ),
          TextButton(
            onPressed: () {
              final at = now().clamp(minUs + kMinClipUs, maxUs);
              onChanged(
                startUs > at - kMinClipUs ? minUs : startUs,
                at,
                atEnd: true,
              );
            },
            child: const Text('End at playhead'),
          ),
        ],
      ),
    ],
  );
}
