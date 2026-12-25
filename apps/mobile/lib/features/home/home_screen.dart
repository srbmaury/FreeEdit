import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../services/ads/ads.dart';
import '../projects/new_project.dart';
import '../projects/project_tile.dart';
import '../tools/tool.dart';
import '../tools/tools_screen.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final projects = ref.watch(projectListProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('FreeEdit'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Text('Quick tools', style: context.text.titleMedium),
          const SizedBox(height: 12),
          const ToolGrid(Tool.quick),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: Text('Recent projects', style: context.text.titleMedium),
              ),
              if ((projects.value?.length ?? 0) > 4)
                TextButton(
                  onPressed: () => context.go('/projects'),
                  child: const Text('See all'),
                ),
            ],
          ),
          ...switch (projects) {
            AsyncValue(:final value?) when value.isEmpty => [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Nothing here yet. Start a project or pick a tool, then '
                  'choose a video from your phone.',
                  style: context.text.bodyMedium?.copyWith(
                    color: context.fe.muted,
                  ),
                ),
              ),
            ],
            AsyncValue(:final value?) => [
              for (final p in value.take(4))
                ProjectTile(p, key: ValueKey(p.id)),
              const NativeAdSlot(),
            ],
            AsyncError() => [
              const Text('Your projects couldn’t be loaded.'),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => ref.invalidate(projectListProvider),
                  child: const Text('Try again'),
                ),
              ),
            ],
            _ => [
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            ],
          },
        ],
      ),
      bottomNavigationBar: BottomAction(
        label: 'New project',
        onPressed: () => startProject(context, ref),
      ),
    );
  }
}
