import 'package:flutter/material.dart';

import '../../../design/theme.dart';
import '../../../design/widgets.dart';
import '../../../domain/timeline.dart';

/// Tells the editor whether the open tool holds work that isn't applied yet.
class PanelGuard {
  bool unsaved = false;

  /// Whether the open tool may go, after asking if work would be lost.
  Future<bool> mayLeave(BuildContext context) async =>
      !unsaved ||
      await confirm(
        context,
        title: 'Discard your changes?',
        body: 'They haven’t been applied to your project yet.',
        cancel: 'Keep editing',
        action: 'Discard',
      );
}

class PanelScope extends InheritedWidget {
  const PanelScope({super.key, required this.guard, required super.child});
  final PanelGuard guard;

  static PanelGuard? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PanelScope>()?.guard;

  @override
  bool updateShouldNotify(PanelScope old) => old.guard != guard;
}

/// Frame shared by every tool: cancel, title, one action, then the controls.
class ToolPanel extends StatefulWidget {
  const ToolPanel({
    super.key,
    required this.title,
    required this.onClose,
    required this.children,
    this.action = 'Apply',
    this.onApply,
    this.hint,
    this.closes = true,
    this.unsaved = false,
    this.onBack,
    this.rows,
  });

  final String title;
  final String? hint;
  final String action;
  final VoidCallback onClose;

  /// Null disables the action.
  final VoidCallback? onApply;

  /// Whether the tool closes after the action.
  final bool closes;

  /// Whether closing loses work that takes effort to redo, such as typing.
  final bool unsaved;

  /// Goes back one step inside the tool, instead of closing it.
  final VoidCallback? onBack;
  final List<Widget> children;

  /// A long list below [children] that scrolls together with them.
  final ({int count, IndexedWidgetBuilder builder})? rows;

  @override
  State<ToolPanel> createState() => _ToolPanelState();
}

class _ToolPanelState extends State<ToolPanel> {
  final _scroll = ScrollController();
  PanelGuard? _guard;
  bool _asking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _guard = PanelScope.of(context);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _leave() async {
    if (widget.onBack case final back?) return back();
    if (_asking) return;
    _asking = true;
    final leave = await (_guard?.mayLeave(context) ?? Future.value(true));
    _asking = false;
    if (leave && mounted) widget.onClose();
  }

  void _apply() {
    try {
      widget.onApply!();
      if (widget.closes) widget.onClose();
    } on EditException catch (e) {
      showMessage(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    _guard?.unsaved = widget.unsaved;
    final rows = widget.rows;
    final back = widget.onBack != null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
              // The action moves below the title when the text is large.
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: back ? 'Back' : 'Close ${widget.title}',
                        onPressed: _leave,
                        icon: Icon(back ? Icons.arrow_back : Icons.close),
                      ),
                      Flexible(
                        child: Semantics(
                          header: true,
                          child: Text(
                            widget.title,
                            style: context.text.titleMedium,
                          ),
                        ),
                      ),
                    ],
                  ),
                  FilledButton(
                    onPressed: widget.onApply == null ? null : _apply,
                    child: Text(widget.action),
                  ),
                ],
              ),
            ),
            Flexible(
              // Shows that there is more when not everything fits.
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: CustomScrollView(
                  controller: _scroll,
                  shrinkWrap: true,
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 12,
                          children: [
                            if (widget.hint case final hint?)
                              Text(hint, style: context.text.bodySmall),
                            ...widget.children,
                          ],
                        ),
                      ),
                    ),
                    if (rows != null)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        sliver: SliverList.builder(
                          itemCount: rows.count,
                          itemBuilder: rows.builder,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
