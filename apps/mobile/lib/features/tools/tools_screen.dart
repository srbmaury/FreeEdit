import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../design/theme.dart';
import '../projects/new_project.dart';
import 'tool.dart';

class ToolGrid extends ConsumerWidget {
  const ToolGrid(this.tools, {super.key});
  final List<Tool> tools;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: scale > 1.4 ? 220 : 150,
        mainAxisExtent: 48 + 40 * scale,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      children: [
        for (final tool in tools)
          Material(
            color: context.fe.raised,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.hardEdge,
            child: Semantics(
              button: true,
              child: InkWell(
                onTap: () => startProject(context, ref, tool: tool),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(tool.icon, size: 22, color: context.fe.selected),
                      const SizedBox(height: 6),
                      Text(
                        tool.label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.text.bodyMedium?.copyWith(height: 1.15),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class ToolsScreen extends ConsumerStatefulWidget {
  const ToolsScreen({super.key});
  @override
  ConsumerState<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends ConsumerState<ToolsScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final found = [
      for (final t in Tool.values)
        if ('${t.label} ${t.hint}'.toLowerCase().contains(_query)) t,
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Tools')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search tools',
            ),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          ),
          const SizedBox(height: 12),
          Text(
            'Everything here runs on your phone. Nothing is uploaded.',
            style: context.text.bodySmall,
          ),
          if (found.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No tool matches your search.',
                textAlign: TextAlign.center,
              ),
            ),
          for (final group in {for (final t in found) t.group}) ...[
            const SizedBox(height: 16),
            Text(group, style: context.text.titleMedium),
            for (final t in found.where((t) => t.group == group))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(t.icon, color: context.fe.selected),
                title: Text(t.label),
                subtitle: Text(t.hint, style: context.text.bodySmall),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => t == Tool.narration
                    ? context.push('/narration')
                    : startProject(context, ref, tool: t),
              ),
          ],
        ],
      ),
    );
  }
}
