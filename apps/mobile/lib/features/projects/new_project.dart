import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/project.dart';
import '../../domain/timeline.dart';
import '../../services/analytics.dart';
import '../../services/media/media_engine.dart';
import '../editor/editor_controller.dart';
import '../editor/panels/narration_panel.dart' show kMaxNarrationLength;
import '../tools/tool.dart';

/// Pick media, create a project and open it, optionally at one tool.
Future<void> startProject(
  BuildContext context,
  WidgetRef ref, {
  Tool? tool,
  String narration = '',
}) async {
  PickKind? kind = PickKind.video;
  if (tool == Tool.narration) {
    final asked = await _askNarration(context, narration);
    kind = asked?.kind;
    narration = asked?.text ?? '';
  } else if (tool == Tool.silence || tool == Tool.volume) {
    kind = await _askKind(context);
  }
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
    if (result.sources.isEmpty) {
      // Going back from the picker keeps what was written.
      if (narration.isEmpty) return;
      return await startProject(context, ref, tool: tool, narration: narration);
    }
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
      await context.push(
        '/editor/$id${tool == null ? '' : '?tool=${tool.name}'}',
        extra: narration.isEmpty ? null : narration,
      );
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

typedef _Narration = ({PickKind kind, String text});

Future<_Narration?> _askNarration(BuildContext context, String text) =>
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _NarrationSheet(text),
    );

/// The text comes first, because that is what narration is about.
class _NarrationSheet extends StatefulWidget {
  const _NarrationSheet(this.text);
  final String text;

  @override
  State<_NarrationSheet> createState() => _NarrationSheetState();
}

class _NarrationSheetState extends State<_NarrationSheet> {
  late final _text = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _choose(PickKind kind) =>
      Navigator.pop(context, (kind: kind, text: _text.text.trim()));

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Narration', style: context.text.titleMedium),
          const SizedBox(height: 16),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            maxLength: kMaxNarrationLength,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'What should it say?'),
          ),
          const SizedBox(height: 8),
          Text(
            'Next, choose what to add it to. Then pick a voice and listen.',
            style: context.text.bodySmall,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => _choose(PickKind.video),
            icon: const Icon(Icons.movie_outlined),
            label: const Text('Choose a video'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => _choose(PickKind.audio),
            icon: const Icon(Icons.audiotrack_outlined),
            label: const Text('Choose an audio recording'),
          ),
        ],
      ),
    ),
  );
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
