import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../domain/project.dart';
import '../features/editor/editor_screen.dart';
import '../features/export/export_screen.dart';
import '../features/home/home_screen.dart';
import '../features/narration/narration_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/projects/projects_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/tools/tool.dart';
import '../features/tools/tools_screen.dart';
import 'providers.dart';

final routerProvider = Provider((ref) {
  final root = GlobalKey<NavigatorState>();
  Tool? tool(GoRouterState s) =>
      Tool.values.asNameMap()[s.uri.queryParameters['tool']];
  final router = GoRouter(
    navigatorKey: root,
    initialLocation: ref.read(settingsProvider).onboarded
        ? '/home'
        : '/welcome',
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const OnboardingScreen()),
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => Scaffold(
          body: shell,
          bottomNavigationBar: NavigationBar(
            selectedIndex: shell.currentIndex,
            onDestinationSelected: (i) =>
                shell.goBranch(i, initialLocation: i == shell.currentIndex),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home),
                label: 'Home',
              ),
              NavigationDestination(
                icon: Icon(Icons.build_outlined),
                selectedIcon: Icon(Icons.build),
                label: 'Tools',
              ),
              NavigationDestination(
                icon: Icon(Icons.video_library_outlined),
                selectedIcon: Icon(Icons.video_library),
                label: 'Projects',
              ),
            ],
          ),
        ),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/home', builder: (_, _) => const HomeScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/tools', builder: (_, _) => const ToolsScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/projects',
                builder: (_, _) => const ProjectsScreen(),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/settings',
        parentNavigatorKey: root,
        builder: (_, _) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/narration',
        parentNavigatorKey: root,
        builder: (_, _) => const NarrationScreen(),
      ),
      GoRoute(
        path: '/editor/:id',
        parentNavigatorKey: root,
        builder: (_, s) => EditorScreen(
          projectId: s.pathParameters['id']!,
          tool: tool(s),
          narration: s.extra as Narration?,
        ),
      ),
      GoRoute(
        path: '/export/:id',
        parentNavigatorKey: root,
        builder: (_, s) =>
            ExportScreen(projectId: s.pathParameters['id']!, tool: tool(s)),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
