import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../app/providers.dart';
import '../../design/theme.dart';

/// Ad units. The defaults are Google's public test units; real ones are passed
/// at build time with --dart-define, never committed.
abstract final class AdUnits {
  static final _iOS = defaultTargetPlatform == TargetPlatform.iOS;
  static const _native = String.fromEnvironment('ADMOB_NATIVE');
  static const _interstitial = String.fromEnvironment('ADMOB_INTERSTITIAL');

  static final native = _native.isNotEmpty
      ? _native
      : _iOS
      ? 'ca-app-pub-3940256099942544/3986624511'
      : 'ca-app-pub-3940256099942544/2247696110';
  static final interstitial = _interstitial.isNotEmpty
      ? _interstitial
      : _iOS
      ? 'ca-app-pub-3940256099942544/4411468910'
      : 'ca-app-pub-3940256099942544/1033173712';
}

/// The rules for full-screen ads: never before a user's second finished export,
/// and at most one every ten minutes.
class InterstitialPolicy {
  InterstitialPolicy({this.minGap = const Duration(minutes: 10)});
  final Duration minGap;
  DateTime? _last;

  bool allows({required int exports, required DateTime now}) =>
      exports >= 2 && (_last == null || now.difference(_last!) >= minGap);

  void shown(DateTime now) => _last = now;
}

/// Consent, loading and limits for every ad. The app works the same without it.
class AdsService extends ChangeNotifier {
  final _policy = InterstitialPolicy();
  InterstitialAd? _interstitial;
  bool _loading = false;
  bool ready = false;
  bool _started = false;
  bool _disposed = false;

  /// Goes up when consent is withdrawn, so an ad still loading is dropped.
  int _generation = 0;

  /// Asks for consent where the law requires it, then starts the ads SDK.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () => unawaited(
        ConsentForm.loadAndShowConsentFormIfRequired((_) => finish()),
      ),
      (_) => finish(),
    );
    try {
      // No time limit: people may take a while to read the form.
      await done.future;
      await _enableIfAllowed();
    } catch (e) {
      _started = false;
      debugPrint('Ads initialization failed: $e');
    }
  }

  Future<void> _enableIfAllowed() async {
    if (_disposed) return;
    final allowed = await ConsentInformation.instance.canRequestAds();
    if (_disposed) return;
    if (!allowed) {
      _generation++;
      ready = false;
      _loading = false;
      _interstitial?.dispose();
      _interstitial = null;
      notifyListeners();
      return;
    }
    await MobileAds.instance.initialize();
    if (_disposed) return;
    ready = true;
    notifyListeners();
  }

  Future<bool> privacyOptionsRequired() async =>
      await ConsentInformation.instance.getPrivacyOptionsRequirementStatus() ==
      PrivacyOptionsRequirementStatus.required;

  Future<void> showPrivacyOptions() async {
    await ConsentForm.showPrivacyOptionsForm((_) {});
    await _enableIfAllowed();
  }

  /// Whether leaving a finished export may show a full-screen ad.
  bool fullScreenDue(int exports) =>
      _policy.allows(exports: exports, now: DateTime.now());

  /// Called when an export finishes, so an ad is ready by the time they leave.
  void prepareInterstitial(int exports) {
    if (!ready ||
        _loading ||
        _interstitial != null ||
        !fullScreenDue(exports)) {
      return;
    }
    _loading = true;
    final generation = _generation;
    unawaited(
      InterstitialAd.load(
        adUnitId: AdUnits.interstitial,
        request: const AdRequest(),
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (ad) {
            if (_disposed || !ready || generation != _generation) {
              ad.dispose();
              return;
            }
            _loading = false;
            _interstitial = ad;
          },
          onAdFailedToLoad: (_) {
            if (generation == _generation) _loading = false;
          },
        ),
      ).catchError((Object e) {
        if (generation == _generation) _loading = false;
        debugPrint('Ad load failed: $e');
      }),
    );
  }

  /// Shows a prepared ad after the user leaves a finished export. Never waits.
  Future<void> maybeShowInterstitial(int exports) async {
    if (_disposed || !ready) return;
    try {
      if (!await ConsentInformation.instance.canRequestAds()) {
        await _enableIfAllowed();
        return;
      }
    } catch (e) {
      debugPrint('Ad consent check failed: $e');
      return;
    }
    if (_disposed || !ready) return;
    final ad = _interstitial;
    final now = DateTime.now();
    if (ad == null || !_policy.allows(exports: exports, now: now)) return;
    _interstitial = null;
    _policy.shown(now);
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) => ad.dispose(),
      onAdFailedToShowFullScreenContent: (ad, _) => ad.dispose(),
    );
    try {
      await ad.show();
    } catch (e) {
      await ad.dispose();
      debugPrint('Ad display failed: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _interstitial?.dispose();
    _interstitial = null;
    super.dispose();
  }
}

/// Null for subscribers, and in tests, where no ad may load.
final adsProvider = Provider<AdsService?>((ref) {
  if (ref.watch(settingsProvider.select((s) => s.adFree))) return null;
  final ads = AdsService();
  ref.onDispose(ads.dispose);
  return ads;
});

/// A labelled native ad for the project feeds and finished exports. Takes no
/// space until it loads.
class NativeAdSlot extends ConsumerWidget {
  const NativeAdSlot({super.key});

  // A loaded ad can't change colours, so each theme gets its own.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ads = ref.watch(adsProvider);
    if (ads == null) return const SizedBox.shrink();
    return _NativeAd(key: ValueKey((ads, Theme.of(context).brightness)));
  }
}

class _NativeAd extends ConsumerStatefulWidget {
  const _NativeAd({super.key});
  @override
  ConsumerState<_NativeAd> createState() => _NativeAdState();
}

class _NativeAdState extends ConsumerState<_NativeAd> {
  NativeAd? _ad;
  bool _loaded = false;
  late final AdsService? _ads = ref.read(adsProvider);

  @override
  void initState() {
    super.initState();
    _ads?.addListener(_load);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  void _load() {
    if (!mounted) return;
    if (_ads?.ready != true) {
      _ad?.dispose();
      _ad = null;
      if (_loaded) setState(() => _loaded = false);
      return;
    }
    if (_ad != null) return;
    final c = context.fe;
    NativeTemplateTextStyle style(Color color, [Color? background]) =>
        NativeTemplateTextStyle(
          textColor: color,
          backgroundColor: background,
          size: 14,
        );
    _ad = NativeAd(
      adUnitId: AdUnits.native,
      request: const AdRequest(),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.small,
        mainBackgroundColor: c.surface,
        cornerRadius: 6,
        callToActionTextStyle: style(Colors.white, c.primary),
        primaryTextStyle: style(c.text),
        secondaryTextStyle: style(c.muted),
        tertiaryTextStyle: style(c.muted),
      ),
      listener: NativeAdListener(
        onAdLoaded: (_) {
          if (mounted && _ads?.ready == true && _ad != null) {
            setState(() => _loaded = true);
          }
        },
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          _ad = null;
        },
      ),
    );
    unawaited(_ad!.load());
  }

  @override
  void dispose() {
    _ads?.removeListener(_load);
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 16),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: context.fe.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('ADVERTISEMENT', style: context.text.bodySmall),
          const SizedBox(height: 8),
          SizedBox(height: 100, child: AdWidget(ad: _ad!)),
        ],
      ),
    );
  }
}
