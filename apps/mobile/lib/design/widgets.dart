import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'theme.dart';

/// Labelled choice row used by tool panels and export settings.
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({
    super.key,
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
    this.disabled = const {},
  });

  final String label;
  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  /// Options that can't be used, with the reason.
  final Map<T, String> disabled;

  @override
  Widget build(BuildContext context) {
    final reasons = {
      for (final o in options.keys)
        if (disabled[o] != null) disabled[o]!,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.bodySmall),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final MapEntry(:key, value: name) in options.entries)
              ChoiceChip(
                label: Text(
                  name,
                  style: TextStyle(
                    color: key == value
                        ? Colors.white
                        : disabled.containsKey(key)
                        ? context.fe.muted
                        : context.fe.text,
                  ),
                ),
                selected: key == value,
                onSelected: disabled.containsKey(key)
                    ? null
                    : (_) => onChanged(key),
              ),
          ],
        ),
        for (final reason in reasons)
          Text(reason, style: context.text.bodySmall),
      ],
    );
  }
}

class LabeledSlider extends StatelessWidget {
  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    this.onChangeEnd,
    this.divisions,
  });

  final String label;
  final double value, min, max;
  final int? divisions;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  double get now => value.clamp(min, max);
  double _step(int by) =>
      (now + by * (max - min) / (divisions ?? 20)).clamp(min, max);
  void _nudge(int by) {
    final next = _step(by);
    onChanged(next);
    onChangeEnd?.call(next);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(child: Text(label, style: context.text.bodySmall)),
          Text(format(value), style: context.text.labelLarge),
        ],
      ),
      // The slider's own semantics hold a part that covers the whole screen, and
      // with a few of them VoiceOver finds nothing on it any more.
      Semantics(
        slider: true,
        label: label,
        value: format(now),
        increasedValue: format(_step(1)),
        decreasedValue: format(_step(-1)),
        onIncrease: now < max ? () => _nudge(1) : null,
        onDecrease: now > min ? () => _nudge(-1) : null,
        child: ExcludeSemantics(
          child: Slider(
            value: now,
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
      ),
    ],
  );
}

/// Centered message for empty, error and finished states.
class StateMessage extends StatelessWidget {
  const StateMessage({
    super.key,
    required this.icon,
    required this.title,
    this.body,
    this.action,
    this.error = false,
  });

  final IconData icon;
  final String title;
  final String? body;
  final Widget? action;
  final bool error;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 48,
            color: error ? context.fe.error : context.fe.selected,
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: context.text.titleMedium,
            textAlign: TextAlign.center,
          ),
          if (body != null) ...[
            const SizedBox(height: 8),
            Text(
              body!,
              style: context.text.bodyMedium?.copyWith(color: context.fe.muted),
              textAlign: TextAlign.center,
            ),
          ],
          if (action != null) ...[const SizedBox(height: 24), action!],
        ],
      ),
    ),
  );
}

/// The kit's full-width main action, fixed above the bottom edge.
class BottomAction extends StatelessWidget {
  const BottomAction({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: context.fe.border)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton(onPressed: onPressed, child: Text(label)),
        ),
      ),
    ),
  );
}

class ThumbImage extends StatelessWidget {
  const ThumbImage(this.path, {super.key, this.audio = false});

  final String? path;
  final bool audio;

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: audio ? FeColors.audioTrack : context.fe.raised,
      child: audio
          ? const Center(
              child: Icon(Icons.graphic_eq, color: FeColors.audioWave),
            )
          : const SizedBox.expand(),
    );
    if (path == null || path!.isEmpty) return placeholder;
    return Image.file(
      File(path!),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}

/// Keeps messages above the toolbar or main button at the bottom of a screen.
const kMessageMargin = EdgeInsets.fromLTRB(16, 0, 16, 88);

/// Says that something is happening until [work] is done.
Future<T> showWaiting<T>(
  BuildContext context,
  String text,
  Future<T> work,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    ),
  );
  unawaited(navigator.push(route));
  try {
    return await work;
  } finally {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }
}

void showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(margin: kMessageMargin, content: Text(message)));
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
  String cancel = 'Cancel',
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;
