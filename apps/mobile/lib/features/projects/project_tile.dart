import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../data/project_repository.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import 'project_files.dart';

enum _Action { rename, duplicate, save, delete }

class ProjectTile extends ConsumerWidget {
  const ProjectTile(this.project, {super.key});
  final ProjectSummary project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final doc = project.doc;
    final first = doc?.clips.firstOrNull;
    final source = first == null ? null : doc!.source(first);
    final thumb = source != null && source.hasVideo
        ? ref.watch(thumbProvider((uri: source.uri, timeUs: first!.inUs))).value
        : null;
    final date = MaterialLocalizations.of(context)
        .formatShortDate(project.updatedAt);
    return Column(
      children: [
        Semantics(
          button: true,
          child: InkWell(
            onTap: doc == null
                ? () => showMessage(
                    context,
                    'This project was saved by a different version of FreeEdit.',
                  )
                : () => context.push('/editor/${project.id}'),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: SizedBox(
                      width: 96,
                      height: 60,
                      child: ThumbImage(
                        thumb,
                        audio: source != null && !source.hasVideo,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          project.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.bodyLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          doc == null
                              ? 'Can’t be opened'
                              : '${timecode(doc.durationUs)} · $date',
                          style: context.text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<_Action>(
                    tooltip: 'Options for ${project.name}',
                    onSelected: (a) => _run(context, ref, a),
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: _Action.rename,
                        child: Text('Rename'),
                      ),
                      const PopupMenuItem(
                        value: _Action.duplicate,
                        child: Text('Duplicate'),
                      ),
                      const PopupMenuItem(
                        value: _Action.save,
                        child: Text('Save as a file'),
                      ),
                      const PopupMenuItem(
                        value: _Action.delete,
                        child: Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const Divider(),
      ],
    );
  }

  Future<void> _run(BuildContext context, WidgetRef ref, _Action action) async {
    final repo = ref.read(projectsRepoProvider);
    final media = ref.read(mediaProvider);
    switch (action) {
      case _Action.rename:
        final name = await askName(context, project.name);
        if (name != null) await repo.rename(project.id, name);
      case _Action.duplicate:
        await repo.duplicate(project.id);
      case _Action.save:
        await saveProjectFile(context, ref, project);
      case _Action.delete:
        final yes = await confirm(
          context,
          title: 'Delete “${project.name}”?',
          body:
              'This removes the project and its edits. Your original media and '
              'exported videos stay on your phone.',
          action: 'Delete',
        );
        if (yes) {
          final unused = await repo.delete(project.id);
          if (unused.isNotEmpty) await media.host.releaseUris(unused);
        }
    }
  }
}

Future<String?> askName(BuildContext context, String current) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(current));

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.current);
  final String current;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.current)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.current.length,
    );

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final name = _text.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Rename project'),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: 80,
      decoration: const InputDecoration(labelText: 'Name'),
      onSubmitted: (_) => _done(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(onPressed: _done, child: const Text('Rename')),
    ],
  );
}
