import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';

class OnboardingScreen extends ConsumerWidget {
  const OnboardingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget point(IconData icon, String title, String body) => Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: context.fe.selected),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.text.titleMedium),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.fe.muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
          children: [
            Text(
              'FreeEdit',
              style: context.text.headlineSmall?.copyWith(
                color: context.fe.selected,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Video editing, without the clutter.',
              style: context.text.bodyLarge,
            ),
            const SizedBox(height: 48),
            point(
              Icons.phone_android,
              'Edit on your phone',
              'Your videos are never uploaded, and no account is needed.',
            ),
            point(
              Icons.movie_filter_outlined,
              'Keep your originals',
              'Every change can be undone, and exports have no watermark.',
            ),
            point(
              Icons.photo_library_outlined,
              'Share only what you choose',
              'FreeEdit opens the videos you pick and can’t see the rest.',
            ),
          ],
        ),
      ),
      bottomNavigationBar: BottomAction(
        label: 'Open FreeEdit',
        onPressed: () async {
          final settings = ref.read(settingsProvider);
          await ref
              .read(settingsProvider.notifier)
              .change(settings.copyWith(onboarded: true));
          if (context.mounted) context.go('/home');
        },
      ),
    );
  }
}
