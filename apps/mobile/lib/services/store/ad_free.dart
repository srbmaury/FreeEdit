import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

import '../../app/providers.dart';

/// The subscription's ID in Play Console. Its price is set there, not here.
const kAdFreeId = 'ad_free';

enum PurchaseOutcome { owned, pending, cancelled, failed }

/// The store that sells the subscription.
abstract interface class AdFreeStore {
  /// The price as the store words it, such as "₹9.00 a month". Null while the
  /// subscription is not on sale.
  Future<String?> price();

  /// Whether this account has the subscription now. Throws if it can't be told.
  Future<bool> owned();

  /// Opens the store's payment sheet. The result arrives in [outcomes].
  Future<void> buy();

  Stream<PurchaseOutcome> get outcomes;
}

class PlayAdFreeStore implements AdFreeStore {
  final _iap = InAppPurchase.instance;
  ProductDetails? _product;

  @override
  Future<String?> price() async {
    if (!await _iap.isAvailable()) return null;
    final found = await _iap.queryProductDetails({kAdFreeId});
    for (final p
        in found.productDetails.whereType<GooglePlayProductDetails>()) {
      final plan =
          p.productDetails.subscriptionOfferDetails?[p.subscriptionIndex ?? 0];
      // Only the plain plan: an offer's first price is not the lasting one.
      if (plan == null || plan.offerId != null) continue;
      _product = p;
      return priceText(p.price, plan.pricingPhases.last.billingPeriod);
    }
    return null;
  }

  @override
  Future<bool> owned() async {
    if (!await _iap.isAvailable()) throw StateError('Google Play is missing');
    final past = await _iap
        .getPlatformAddition<InAppPurchaseAndroidPlatformAddition>()
        .queryPastPurchases();
    if (past.error case final error?) throw error;
    var owned = false;
    for (final p in past.pastPurchases) {
      if (await _accept(p) == PurchaseOutcome.owned) owned = true;
    }
    return owned;
  }

  @override
  Future<void> buy() async {
    final opened = await _iap.buyNonConsumable(
      purchaseParam: PurchaseParam(productDetails: _product!),
    );
    if (!opened) throw StateError('Google Play did not open');
  }

  @override
  Stream<PurchaseOutcome> get outcomes =>
      _iap.purchaseStream.expand((list) => list).asyncMap(_accept);

  /// Google refunds a purchase that is not confirmed within three days.
  Future<PurchaseOutcome> _accept(PurchaseDetails p) async {
    switch (p.status) {
      case PurchaseStatus.pending:
        return PurchaseOutcome.pending;
      case PurchaseStatus.canceled:
        return PurchaseOutcome.cancelled;
      case PurchaseStatus.error:
        return PurchaseOutcome.failed;
      case PurchaseStatus.purchased || PurchaseStatus.restored:
        if (p.productID != kAdFreeId) return PurchaseOutcome.failed;
        if (p.pendingCompletePurchase) await _iap.completePurchase(p);
        return PurchaseOutcome.owned;
    }
  }
}

/// Joins a price and an ISO 8601 period, such as P1M.
String priceText(String price, String period) => switch (period) {
  'P1W' => '$price a week',
  'P1M' => '$price a month',
  'P1Y' => '$price a year',
  _ => price,
};

/// Null where the subscription is not sold: on iPhones, and in tests.
final adFreeStoreProvider = Provider<AdFreeStore?>(
  (ref) => defaultTargetPlatform == TargetPlatform.android
      ? PlayAdFreeStore()
      : null,
);

@immutable
class AdFreeOffer {
  const AdFreeOffer({this.price, this.busy = false, this.notice});

  /// Null while the subscription can't be bought.
  final String? price;
  final bool busy;

  /// Something to tell the user once.
  final String? notice;
}

/// Sells and checks the subscription. Whether it is active is kept in
/// [AppSettings.adFree], so subscribers see no ads while offline either.
class AdFreeController extends Notifier<AdFreeOffer> {
  late final AdFreeStore? _store = ref.read(adFreeStoreProvider);

  @override
  AdFreeOffer build() {
    final sub = _store?.outcomes.listen(_onOutcome, onError: (_) => _failed());
    ref.onDispose(() => sub?.cancel());
    return const AdFreeOffer();
  }

  /// Called when the app starts.
  Future<void> refresh() async {
    final store = _store;
    if (store == null) return;
    try {
      final owned = await store.owned();
      if (!ref.mounted) return;
      await _set(owned);
    } catch (_) {
      // Not knowing is no reason to bring ads back.
    }
    try {
      final price = await store.price();
      if (ref.mounted) state = AdFreeOffer(price: price, busy: state.busy);
    } catch (_) {
      // It is offered the next time the app starts.
    }
  }

  Future<void> buy() async {
    if (state.busy || state.price == null) return;
    state = AdFreeOffer(price: state.price, busy: true);
    try {
      await _store!.buy();
    } catch (_) {
      if (ref.mounted) _failed();
    }
  }

  Future<void> restore() async {
    if (state.busy) return;
    state = AdFreeOffer(price: state.price, busy: true);
    try {
      final owned = await _store!.owned();
      if (!ref.mounted) return;
      await _set(owned);
      _tell(
        owned
            ? 'Ads are off.'
            : 'No active subscription on this Google account.',
      );
    } catch (_) {
      if (ref.mounted) _tell('Google Play couldn’t be reached. Try again.');
    }
  }

  Future<void> _onOutcome(PurchaseOutcome outcome) async {
    switch (outcome) {
      case PurchaseOutcome.owned:
        await _set(true);
        _tell('Ads are off. Thank you.');
      case PurchaseOutcome.pending:
        _tell(
          'Google Play is processing the payment. Ads stop once it’s done.',
        );
      case PurchaseOutcome.cancelled:
        state = AdFreeOffer(price: state.price);
      case PurchaseOutcome.failed:
        _failed();
    }
  }

  void _failed() => _tell('Google Play couldn’t finish the purchase.');

  void _tell(String notice) {
    if (ref.mounted) state = AdFreeOffer(price: state.price, notice: notice);
  }

  Future<void> _set(bool adFree) async {
    final settings = ref.read(settingsProvider);
    if (settings.adFree == adFree) return;
    await ref
        .read(settingsProvider.notifier)
        .change(settings.copyWith(adFree: adFree));
  }
}

final adFreeProvider = NotifierProvider<AdFreeController, AdFreeOffer>(
  AdFreeController.new,
);
