import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/analytics.dart';
import '../projects/project_tile.dart';
import '../tools/tool.dart';
import 'editor_controller.dart';
import 'panels/clip_panels.dart';
import 'panels/draw_panel.dart';
import 'panels/marks_panel.dart';
import 'panels/narration_panel.dart';
import 'panels/panel.dart';
import 'panels/silence_panel.dart';
import 'panels/text_panels.dart';
import 'panels/person_panels.dart';
import 'panels/view_panels.dart';
import 'timeline_view.dart';

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({
    super.key,
    required this.projectId,
    this.tool,
    this.narration,
  });
  final String projectId;
  final Tool? tool;

  /// Speech made before the project, for [Tool.narration].
  final Narration? narration;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen>
    with WidgetsBindingObserver {
  late Tool? _tool = widget.tool;
  late Narration? _readyNarration = widget.narration;
  TextItem? _text;
  Narration? _narration;
  Mark? _mark;
  Zoom? _zoom;
  int _opened = 0;
  final _guard = PanelGuard();

  /// Turning the phone moves the open tool, and it must keep its unsaved work.
  final _panelKey = GlobalKey();

  EditorController get _editor =>
      ref.read(editorProvider(widget.projectId).notifier);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _editor.pause();
    if (state == AppLifecycleState.resumed &&
        ref.read(editorProvider(widget.projectId)).missing.isNotEmpty) {
      _editor.checkMedia();
    }
  }

  Future<void> _open(
    Tool tool, {
    TextItem? text,
    Narration? narration,
    Mark? mark,
    Zoom? zoom,
  }) async {
    // These tools hold all captions or marks, so they move to another one.
    final stays =
        tool == _tool &&
        (tool == Tool.subtitles ||
            text == null && mark != null && tool != Tool.draw);
    if (!stays) {
      if (_tool != null && !await _guard.mayLeave(context)) return;
      if (!mounted) return;
      _editor.discardDraft();
      _readyNarration = null;
    }
    _guard.unsaved = stays && _guard.unsaved;
    _editor.pause();
    ref.read(analyticsProvider).log(AppEvent.toolUsed, {'tool': tool.name});
    setState(() {
      _opened++;
      _tool = tool;
      _text = text;
      _narration = narration;
      _mark = mark;
      _zoom = zoom;
    });
  }

  void _close() {
    _guard.unsaved = false;
    _editor.discardDraft();
    setState(() {
      _readyNarration = null;
      _tool = null;
      _text = null;
      _narration = null;
      _mark = null;
      _zoom = null;
    });
  }

  void _try(VoidCallback action) {
    try {
      action();
    } on EditException catch (e) {
      showMessage(context, e.message);
    }
  }

  void _delete() => _try(() {
    _editor.deleteSelected();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          margin: kMessageMargin,
          persist: false,
          content: const Text('Clip deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: _editor.undo),
        ),
      );
  });

  Future<void> _export() async {
    _editor.pause();
    try {
      await _editor.flush();
    } catch (_) {
      if (mounted) showMessage(context, 'Save failed. Retry before exporting.');
      return;
    }
    if (!mounted) return;
    await context.push('/export/${widget.projectId}');
    if (mounted) await _editor.checkMedia();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      editorProvider(widget.projectId).select((s) => s.saveError),
      (_, error) => _saveFailed(error),
    );
    return Theme(
      // Colours are judged against a neutral dark frame, whatever the app theme.
      data: feTheme(Brightness.dark),
      child: Builder(builder: _build),
    );
  }

  void _saveFailed(String? error) {
    if (error == null) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          margin: kMessageMargin,
          persist: false,
          content: Text(error),
          action: SnackBarAction(label: 'Retry', onPressed: _editor.retrySave),
        ),
      );
  }

  Widget _build(BuildContext context) {
    final state = ref.watch(editorProvider(widget.projectId));
    final ready =
        !state.loading && state.error == null && state.missing.isEmpty;
    return AnnotatedRegion(
      value: systemBars(FeColors.dark, Brightness.dark),
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back),
          ),
          titleSpacing: 0,
          centerTitle: false,
          title: InkWell(
            onTap: ready
                ? () async {
                    final name = await askName(context, state.name);
                    if (name != null) await _editor.rename(name);
                  }
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Align(
                alignment: Alignment.centerLeft,
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  state.name,
                  style: context.text.titleSmall?.copyWith(height: 1.2),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          actions: [
            if (state.saveError != null)
              IconButton(
                tooltip: 'Retry saving changes',
                onPressed: _editor.retrySave,
                icon: const Icon(Icons.sync_problem),
              ),
            IconButton(
              tooltip: 'Undo',
              onPressed: ready && state.canUndo && _tool == null
                  ? _editor.undo
                  : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: 'Redo',
              onPressed: ready && state.canRedo && _tool == null
                  ? _editor.redo
                  : null,
              icon: const Icon(Icons.redo),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: FilledButton(
                onPressed: ready && _tool == null ? _export : null,
                child: const Text('Export'),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: state.loading
              ? const Center(child: CircularProgressIndicator())
              : state.error != null
              ? StateMessage(
                  icon: Icons.error_outline,
                  error: true,
                  title: 'This project can’t be opened',
                  body: state.error,
                )
              : state.missing.isNotEmpty
              ? _Missing(state: state, editor: _editor)
              : LayoutBuilder(
                  builder: (context, box) {
                    final wide = box.maxWidth > box.maxHeight * 1.2;
                    // The preview keeps at least a third of the height.
                    final height = box.maxHeight * (wide ? 1 : .66);
                    final controls = ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: height),
                      child: _controls(state, height),
                    );
                    return wide
                        ? Row(
                            children: [
                              Expanded(child: _stage(state)),
                              Expanded(child: controls),
                            ],
                          )
                        : Column(
                            children: [
                              Expanded(child: _stage(state)),
                              controls,
                            ],
                          );
                  },
                ),
        ),
      ),
    );
  }

  Widget _stage(EditorState state) => Column(
    children: [
      Expanded(
        child: _Stage(
          projectId: widget.projectId,
          moving: _tool == Tool.text || _tool == Tool.subtitles,
        ),
      ),
      _Transport(projectId: widget.projectId),
    ],
  );

  Widget _controls(EditorState state, double height) {
    final timeline = TimelineView(
      projectId: widget.projectId,
      tool: _tool,
      onText: (t) =>
          _open(t?.isCaption == true ? Tool.subtitles : Tool.text, text: t),
      onMark: (m) => _open(
        m.kind.hides
            ? Tool.hide
            : m.kind == MarkKind.drawing
            ? Tool.draw
            : Tool.annotate,
        mark: m,
      ),
      onZoom: (z) => _open(Tool.zoom, zoom: z),
      onNarration: (n) => _open(Tool.narration, narration: n),
      onJoin: (index) {
        _editor.select(index);
        _open(Tool.transitions);
      },
    );
    if (_tool == null) {
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            timeline,
            LayoutBuilder(
              builder: (context, box) => _toolbar(state, box.maxWidth),
            ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Little is left when the keyboard is open or the phone is sideways.
        if (height > 380) timeline,
        Flexible(
          child: PanelScope(
            key: _panelKey,
            guard: _guard,
            child: _panel(_tool!),
          ),
        ),
      ],
    );
  }

  Widget _panel(Tool tool) {
    final id = widget.projectId;
    return switch (tool) {
      Tool.trim => TrimPanel(id, onClose: _close),
      Tool.cut => CutPanel(id, onClose: _close),
      Tool.merge => MergePanel(id, onClose: _close),
      Tool.transitions => TransitionsPanel(id, onClose: _close),
      Tool.crop => CropPanel(id, onClose: _close),
      Tool.zoom => ZoomPanel(
        id,
        key: ValueKey(_opened),
        item: _zoom,
        onClose: _close,
      ),
      Tool.backdrop => BackdropPanel(id, onClose: _close),
      Tool.presenter => PresenterPanel(id, onClose: _close),
      Tool.background => BackgroundPanel(id, onClose: _close),
      Tool.speed => SpeedPanel(id, onClose: _close),
      Tool.volume => VolumePanel(id, onClose: _close),
      Tool.sound => SoundPanel(id, onClose: _close),
      Tool.noise => NoisePanel(id, onClose: _close),
      Tool.filters => FilterPanel(id, onClose: _close),
      Tool.text => TextPanel(
        id,
        key: ValueKey(_opened),
        item: _text,
        onClose: _close,
      ),
      Tool.subtitles => SubtitlesPanel(
        id,
        item: _text,
        opened: _opened,
        onClose: _close,
      ),
      Tool.hide || Tool.annotate => MarksPanel(
        id,
        key: ValueKey(tool),
        hides: tool == Tool.hide,
        item: _mark,
        opened: _opened,
        onClose: _close,
      ),
      Tool.draw => DrawPanel(
        id,
        key: ValueKey(_opened),
        item: _mark,
        onClose: _close,
      ),
      Tool.narration => NarrationPanel(
        id,
        key: ValueKey(_opened),
        item: _narration,
        made: _readyNarration,
        onClose: _close,
      ),
      Tool.silence => SilencePanel(id, onClose: _close),
      Tool.compress || Tool.extractAudio => const SizedBox.shrink(),
    };
  }

  Widget _toolbar(EditorState state, double available) {
    // Half a button at the edge shows that there are more to the side.
    final width = available / ((available / 72 - .5).floorToDouble() + .5);
    final video = state.doc.hasVideo;
    final audio = state.doc.source(state.clip).hasAudio;
    Widget button(IconData icon, String label, VoidCallback? onTap) =>
        Semantics(
          button: true,
          enabled: onTap != null,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: width, minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 22,
                      color: onTap == null ? context.fe.border : null,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: context.text.labelSmall?.copyWith(
                        color: onTap == null
                            ? FeColors.dark.muted.withValues(alpha: .6)
                            : FeColors.dark.text,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    Widget tool(Tool t, {bool enabled = true, String? label}) =>
        button(t.icon, label ?? t.label, enabled ? () => _open(t) : null);
    return SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            button(Icons.splitscreen, 'Split', () => _try(_editor.split)),
            tool(Tool.trim),
            button(
              Icons.delete_outline,
              'Delete',
              state.doc.clips.length > 1 ? _delete : null,
            ),
            tool(Tool.cut),
            tool(Tool.volume, enabled: audio),
            tool(Tool.noise, enabled: audio, label: 'Noise'),
            tool(Tool.sound, enabled: state.doc.hasAudio, label: 'Fades'),
            tool(Tool.text, enabled: video),
            tool(Tool.narration),
            tool(Tool.hide, enabled: video),
            tool(Tool.annotate, enabled: video),
            tool(Tool.draw, enabled: video),
            tool(Tool.speed),
            tool(Tool.crop, enabled: video),
            tool(Tool.zoom, enabled: video),
            tool(Tool.presenter, enabled: video),
            tool(Tool.background, enabled: video),
            tool(Tool.backdrop, enabled: video),
            tool(Tool.merge, label: 'Clips'),
            tool(Tool.transitions, enabled: state.doc.clips.length > 1),
            tool(Tool.silence, enabled: audio, label: 'Silence'),
            tool(Tool.subtitles, enabled: video),
            tool(Tool.filters, enabled: video),
          ],
        ),
      ),
    );
  }
}

class _Stage extends ConsumerWidget {
  const _Stage({required this.projectId, required this.moving});
  final String projectId;

  /// Whether dragging moves the text being edited.
  final bool moving;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorProvider(projectId));
    final editor = ref.read(editorProvider(projectId).notifier);
    final canvas = state.onScreen.outputFor(1080);
    final inset = state.onScreen.inset;
    final Widget picture = !state.shown.hasVideo
        ? const Center(
            child: Icon(Icons.graphic_eq, size: 72, color: FeColors.audioWave),
          )
        : Center(
            child: AspectRatio(
              aspectRatio: canvas.width / canvas.height,
              child: LayoutBuilder(
                builder: (context, box) => GestureDetector(
                  onPanUpdate: moving
                      ? (d) => ref
                            .read(textDragProvider.notifier)
                            .move(
                              d.delta.dx / (box.maxWidth * inset.w),
                              d.delta.dy / (box.maxHeight * inset.h),
                            )
                      : null,
                  child: Semantics(
                    label: 'Video preview',
                    image: true,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Texture(textureId: state.textures!.picture),
                        ValueListenableBuilder(
                          valueListenable: editor.preview,
                          child: Texture(textureId: state.textures!.fading),
                          builder: (context, p, child) =>
                              Opacity(opacity: p.fade, child: child),
                        ),
                        MarkOutline(
                          edit: ref.watch(markEditProvider(projectId)),
                        ),
                        DrawingBoard(
                          edit: ref.watch(markEditProvider(projectId)),
                          editor: editor,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
    return ColoredBox(
      color: Colors.black,
      child: ValueListenableBuilder(
        valueListenable: editor.preview,
        child: picture,
        builder: (context, p, child) => Stack(
          fit: StackFit.expand,
          children: [
            child!,
            if (p.error != null)
              ColoredBox(
                color: Colors.black,
                child: StateMessage(
                  icon: Icons.error_outline,
                  error: true,
                  title: 'Preview unavailable',
                  body: p.error,
                  action: OutlinedButton(
                    onPressed: editor.checkMedia,
                    child: const Text('Try again'),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Transport extends ConsumerWidget {
  const _Transport({required this.projectId});
  final String projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorProvider(projectId));
    final editor = ref.read(editorProvider(projectId).notifier);
    final style = timecodeStyle.copyWith(color: context.fe.muted);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: ValueListenableBuilder(
        valueListenable: editor.preview,
        builder: (context, p, _) => Row(
          children: [
            Expanded(
              child: Text(
                '${timecode(math.min(p.positionUs, state.shown.durationUs), tenths: true)} / '
                '${timecode(state.shown.durationUs, tenths: true)}',
                style: style,
              ),
            ),
            IconButton.filled(
              tooltip: p.playing ? 'Pause' : 'Play',
              style: IconButton.styleFrom(backgroundColor: context.fe.raised),
              onPressed: p.playing ? editor.pause : editor.play,
              icon: Icon(
                p.playing ? Icons.pause : Icons.play_arrow,
                color: context.fe.text,
              ),
            ),
            Expanded(
              child: Text(
                state.shown.hasVideo ? state.shown.ratio.label : 'Audio',
                textAlign: TextAlign.end,
                style: style,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Missing extends StatelessWidget {
  const _Missing({required this.state, required this.editor});
  final EditorState state;
  final EditorController editor;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('Some media can’t be found', style: context.text.titleLarge),
      const SizedBox(height: 8),
      Text(
        'It may have been moved or deleted. Your edits are safe: choose each '
        'file again to continue.',
        style: context.text.bodyMedium?.copyWith(color: context.fe.muted),
      ),
      const SizedBox(height: 16),
      for (final s in state.missing)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(state.doc.sourceLabel(s)),
          subtitle: Text(timecode(s.durationUs)),
          trailing: OutlinedButton(
            onPressed: () async {
              final problem = await editor.relink(s);
              if (problem != null && context.mounted) {
                showMessage(context, problem);
              }
            },
            child: const Text('Find'),
          ),
        ),
    ],
  );
}
