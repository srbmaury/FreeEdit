import 'package:flutter/material.dart';

import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/timeline.dart';

/// Frame shared by every tool: title, cancel, controls and one action.
class ToolPanel extends StatelessWidget {
  const ToolPanel({
    super.key,
    required this.title,
    required this.onClose,
    required this.children,
    this.action = 'Apply',
    this.onApply,
    this.hint,
    this.closes = true,
  });

  final String title;
  final String? hint;
  final String action;
  final VoidCallback onClose;

  /// Null disables the action.
  final VoidCallback? onApply;

  /// Whether the tool closes after the action.
  final bool closes;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(title, style: context.text.titleMedium),
              ),
            ),
            IconButton(
              tooltip: 'Close $title',
              onPressed: onClose,
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                if (hint != null) Text(hint!, style: context.text.bodySmall),
                ...children,
              ],
            ),
          ),
        ),
        FilledButton(
          onPressed: onApply == null
              ? null
              : () {
                  try {
                    onApply!();
                    if (closes) onClose();
                  } on EditException catch (e) {
                    showMessage(context, e.message);
                  }
                },
          child: Text(action),
        ),
      ],
    ),
  );
}
