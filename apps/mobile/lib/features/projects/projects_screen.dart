import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../design/widgets.dart';
import '../../services/ads/ads.dart';
import 'new_project.dart';
import 'project_files.dart';
import 'project_tile.dart';

enum _Sort { recent, name, longest }

class ProjectsScreen extends ConsumerStatefulWidget {
  const ProjectsScreen({super.key});
  @override
  ConsumerState<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends ConsumerState<ProjectsScreen> {
  String _query = '';
  _Sort _sort = _Sort.recent;

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(projectListProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Projects'),
        actions: [
          IconButton(
            tooltip: 'Open a project file',
            onPressed: () => openProjectFile(context, ref),
            icon: const Icon(Icons.file_open_outlined),
          ),
          PopupMenuButton<_Sort>(
            tooltip: 'Sort projects',
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _Sort.recent, child: Text('Last edited')),
              PopupMenuItem(value: _Sort.name, child: Text('Name')),
              PopupMenuItem(value: _Sort.longest, child: Text('Longest')),
            ],
          ),
        ],
      ),
      body: projects.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => StateMessage(
          icon: Icons.error_outline,
          error: true,
          title: 'Your projects couldn’t be loaded',
          action: OutlinedButton(
            onPressed: () => ref.invalidate(projectListProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (all) {
          if (all.isEmpty) {
            return const StateMessage(
              icon: Icons.video_library_outlined,
              title: 'No projects yet',
              body:
                  'Pick a video to start. Your original stays untouched, and '
                  'every change is saved here automatically.',
            );
          }
          final list = [
            for (final p in all)
              if (p.name.toLowerCase().contains(_query.toLowerCase())) p,
          ];
          switch (_sort) {
            case _Sort.recent:
              break;
            case _Sort.name:
              list.sort(
                (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
              );
            case _Sort.longest:
              list.sort(
                (a, b) =>
                    (b.doc?.durationUs ?? 0).compareTo(a.doc?.durationUs ?? 0),
              );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search projects',
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
              const SizedBox(height: 8),
              if (list.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Text(
                    'No project matches your search.',
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final (i, p) in list.indexed) ...[
                ProjectTile(p, key: ValueKey(p.id)),
                if (i == 3) const NativeAdSlot(),
              ],
            ],
          );
        },
      ),
      bottomNavigationBar: BottomAction(
        label: 'New project',
        onPressed: () => startProject(context, ref),
      ),
    );
  }
}
