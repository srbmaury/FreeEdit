import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../services/ads/ads.dart';

final _storageProvider = FutureProvider.autoDispose((ref) async {
  final host = ref.watch(mediaProvider).host;
  return (cache: await host.cacheBytes(), free: await host.freeBytes());
});

final _adPrivacyProvider = FutureProvider.autoDispose(
  (ref) async =>
      await ref.watch(adsProvider)?.privacyOptionsRequired() ?? false,
  retry: (_, _) => null,
);

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final storage = ref.watch(_storageProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ChoiceRow(
            label: 'Appearance (the editor is always dark)',
            options: const {
              ThemeMode.system: 'System',
              ThemeMode.dark: 'Dark',
              ThemeMode.light: 'Light',
            },
            value: settings.theme,
            onChanged: (v) => notifier.change(settings.copyWith(theme: v)),
          ),
          const SizedBox(height: 16),
          ChoiceRow(
            label: 'Default export resolution',
            options: const {720: '720p', 1080: '1080p', 2160: '4K'},
            value: settings.exportShortSide,
            onChanged: (v) =>
                notifier.change(settings.copyWith(exportShortSide: v)),
          ),
          const SizedBox(height: 16),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Preview cache'),
            subtitle: Text(
              storage == null
                  ? 'Checking…'
                  : '${fileSize(storage.cache)} used · '
                        '${fileSize(storage.free)} free on this phone',
            ),
            trailing: OutlinedButton(
              onPressed: storage == null || storage.cache == 0
                  ? null
                  : () async {
                      await ref.read(mediaProvider).host.clearCache();
                      ref
                        ..invalidate(thumbProvider)
                        ..invalidate(loudnessProvider)
                        ..invalidate(_storageProvider);
                      if (context.mounted) {
                        showMessage(
                          context,
                          'Cache cleared. Projects and media were not touched.',
                        );
                      }
                    },
              child: const Text('Clear'),
            ),
          ),
          const Divider(),
          const SizedBox(height: 16),
          Text('Privacy', style: context.text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Editing happens on your phone and your media is never uploaded. '
            'Ads on the Home and Projects screens and after some exports come '
            'from Google AdMob, which receives device and ad information, but '
            'none of your media, file names or captions.',
            style: context.text.bodyMedium?.copyWith(color: context.fe.muted),
          ),
          if (ref.watch(_adPrivacyProvider).value ?? false)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => ref.read(adsProvider)?.showPrivacyOptions(),
                child: const Text('Ad privacy choices'),
              ),
            ),
          const SizedBox(height: 16),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Open-source licenses'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () =>
                showLicensePage(context: context, applicationName: 'FreeEdit'),
          ),
        ],
      ),
    );
  }
}
