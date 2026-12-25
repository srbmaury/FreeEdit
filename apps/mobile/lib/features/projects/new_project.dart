import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/widgets.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/analytics.dart';
import '../../services/media/media_engine.dart';
import '../editor/editor_controller.dart';
import '../tools/tool.dart';

/// Pick media, create a project and open it, optionally at one tool.
///
/// With [narration], the editor takes the place of the current screen, which
/// is told just before in [onOpen].
Future<void> startProject(
  BuildContext context,
  WidgetRef ref, {
  Tool? tool,
  Narration? narration,
  VoidCallback? onOpen,
}) async {
  final kind = switch (tool) {
    Tool.silence || Tool.volume => await _askKind(context),
    _ => PickKind.video,
  };
  if (kind == null || !context.mounted) return;
  final media = ref.read(mediaProvider);
  final navigator = Navigator.of(context, rootNavigator: true);
  var waiting = false;
  try {
    final picking = media.import(kind);
    // Large files may need copying, so say that something is happening.
    waiting = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(),
              SizedBox(width: 16),
              Expanded(child: Text('Opening media…')),
            ],
          ),
        ),
      ),
    );
    final result = await picking;
    if (!context.mounted) return;
    navigator.pop();
    waiting = false;
    if (result.problems.isNotEmpty) {
      showMessage(context, result.problems.join('\n'));
    }
    if (result.sources.isEmpty) return;
    final doc = const EditDoc().addMedia(result.sources, ProjectId.next);
    final id = await ref
        .read(projectsRepoProvider)
        .create(projectTitle(result.sources.first.name, DateTime.now()), doc);
    ref.read(analyticsProvider)
      ..log(AppEvent.projectCreated, {'clips': result.sources.length})
      ..log(AppEvent.toolUsed, {'tool': tool?.name ?? 'none'});
    if (!context.mounted) return;
    if (tool != null && tool.opensExport) {
      await context.push('/export/$id?tool=${tool.name}');
    } else {
      final editor = '/editor/$id${tool == null ? '' : '?tool=${tool.name}'}';
      if (narration == null) {
        await context.push(editor);
      } else {
        onOpen?.call();
        context.pushReplacement(editor, extra: narration);
      }
    }
  } catch (e) {
    if (!context.mounted) return;
    if (waiting) navigator.pop();
    showMessage(
      context,
      e is EditException ? e.message : MediaEngine.errorText(e),
    );
  }
}

/// The photo picker often gives a bare number instead of the file's name.
String projectTitle(String fileName, DateTime now) {
  final dot = fileName.lastIndexOf('.');
  final name = (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return RegExp(r'^\d*$').hasMatch(name)
      ? 'Project ${now.day} ${months[now.month - 1]}'
      : name;
}

Future<PickKind?> _askKind(BuildContext context) => showModalBottomSheet(
  context: context,
  useRootNavigator: true,
  builder: (context) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          leading: const Icon(Icons.movie_outlined),
          title: const Text('Video'),
          onTap: () => Navigator.pop(context, PickKind.video),
        ),
        ListTile(
          leading: const Icon(Icons.audiotrack_outlined),
          title: const Text('Audio recording'),
          onTap: () => Navigator.pop(context, PickKind.audio),
        ),
      ],
    ),
  ),
);
