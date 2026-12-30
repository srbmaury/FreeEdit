import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';
import '../../design/widgets.dart';
import '../../domain/format.dart';
import '../../services/ads/ads.dart';
import '../../services/links.dart';
import '../../services/store/ad_free.dart';

final _storageProvider = FutureProvider.autoDispose((ref) async {
  final host = ref.watch(mediaProvider).host;
  return (cache: await host.cacheBytes(), free: await host.freeBytes());
});

final _adPrivacyProvider = FutureProvider.autoDispose(
  (ref) async =>
      await ref.watch(adsProvider)?.privacyOptionsRequired() ?? false,
  retry: (_, _) => null,
);

final _versionProvider = FutureProvider.autoDispose(
  (ref) => ref.watch(mediaProvider).host.appVersion(),
  retry: (_, _) => null,
);

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final storage = ref.watch(_storageProvider).value;
    final version = ref.watch(_versionProvider).value;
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
                        ..invalidate(posterProvider)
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
          const _AdFreeSection(),
          const SizedBox(height: 16),
          Text('Privacy', style: context.text.titleMedium),
          const SizedBox(height: 4),
          Text(
            settings.adFree
                ? 'Editing happens on your phone and your media is never '
                      'uploaded.'
                : 'Editing happens on your phone and your media is never '
                      'uploaded. Ads on the Home and Projects screens and '
                      'after an export come from Google AdMob, which receives '
                      'device and ad information, but none of your media, file '
                      'names or captions.',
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
          if (kPrivacyUrl.isNotEmpty)
            const Align(
              alignment: Alignment.centerLeft,
              child: _LinkButton('Privacy policy', kPrivacyUrl),
            ),
          const SizedBox(height: 16),
          const Divider(),
          // The app is only in Google Play so far.
          if (defaultTargetPlatform == TargetPlatform.android) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Share FreeEdit'),
              trailing: const Icon(Icons.share_outlined, size: 18),
              onTap: () async {
                try {
                  await ref.read(mediaProvider).host.shareText(kShareText);
                } catch (_) {
                  if (context.mounted) {
                    showMessage(context, 'FreeEdit couldn’t be shared.');
                  }
                }
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Rate FreeEdit'),
              subtitle: const Text('Opens Google Play'),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _open(context, kPlayUrl),
            ),
          ],
          if (kSupportEmail.isNotEmpty)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Contact support'),
              subtitle: const Text(kSupportEmail),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(context, supportLink(kSupportEmail, version)),
            ),
          for (final (title, url) in const [
            ('Report a problem', kIssuesUrl),
            ('Source code', kSourceUrl),
            ('Terms of use', kTermsUrl),
          ])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(title),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _open(context, url),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Open-source licenses'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'FreeEdit',
              applicationVersion: version,
            ),
          ),
          if (version != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Version $version',
                style: context.text.bodySmall?.copyWith(
                  color: context.fe.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The subscription that hides ads. Shown only while it can be bought, or to
/// someone who has it.
class _AdFreeSection extends ConsumerWidget {
  const _AdFreeSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(adFreeProvider, (_, offer) {
      if (offer.notice case final notice?) showMessage(context, notice);
    });
    final offer = ref.watch(adFreeProvider);
    final active = ref.watch(settingsProvider.select((s) => s.adFree));
    if (!active && offer.price == null) return const SizedBox.shrink();
    final store = ref.read(adFreeProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        Text('Ad-free', style: context.text.titleMedium),
        const SizedBox(height: 4),
        Text(
          active
              ? 'Your subscription is active, so there are no ads. You can '
                    'cancel it in Google Play.'
              : 'Hide every ad for ${offer.price}. It renews until you cancel '
                    'it in Google Play. All tools stay free either way.',
          style: context.text.bodyMedium?.copyWith(color: context.fe.muted),
        ),
        const SizedBox(height: 8),
        if (active)
          const _LinkButton('Manage in Google Play', kManageAdFreeUrl)
        else
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: offer.busy ? null : store.buy,
                child: const Text('Subscribe'),
              ),
              TextButton(
                onPressed: offer.busy ? null : store.restore,
                child: const Text('Restore'),
              ),
            ],
          ),
        const SizedBox(height: 16),
        const Divider(),
      ],
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton(this.label, this.url);
  final String label;
  final String url;

  @override
  Widget build(BuildContext context) =>
      TextButton(onPressed: () => _open(context, url), child: Text(label));
}

Future<void> _open(BuildContext context, String url) async {
  if (!await openLink(url) && context.mounted) {
    showMessage(context, 'The link couldn’t be opened.');
  }
}
