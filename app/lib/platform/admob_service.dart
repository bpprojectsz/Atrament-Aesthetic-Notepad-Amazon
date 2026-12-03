import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../core/utils/error_handler.dart';
import 'consent_service.dart';

/// Wraps `google_mobile_ads` initialization and banner loading. Every call
/// site treats failure as a normal, expected outcome — the banner slot
/// collapses to zero height rather than the app crashing or blocking the
/// home screen (Section 14).
///
/// REPLACE: the unit IDs below with real values from Section 1a before
/// submission. The test IDs shown are Google's official sample ad unit
/// IDs and are safe to ship in development builds.
class AdMobService {
  AdMobService._internal();

  static final AdMobService instance = AdMobService._internal();

  /// Initialization has been attempted (guards against running twice).
  bool _initialized = false;

  /// The Mobile Ads SDK has actually been started. It is only started once
  /// the consent flow says ads may be requested.
  bool _sdkStarted = false;
  bool _initializationFailed = false;


  /// Flipped to true once the SDK finishes initializing successfully.
  /// Banner call sites listen for the false-to-true transition to retry
  /// a load that was requested before the SDK was ready.
  final ValueNotifier<bool> availability = ValueNotifier(false);

  /// True once the SDK is running. The app never blocks ads itself after a
  /// consent change: once the SDK is started, Google's consent status
  /// decides what is served (owner decision D-124).
  bool get isAvailable => _sdkStarted && !_initializationFailed;

  String get bannerAdUnitId {
    if (Platform.isIOS) {
      // REPLACE: ca-app-pub-xxxxxxxx/xxxxxxxx (AdMob — iOS Banner Unit ID)
      return 'ca-app-pub-3940256099942544/2934735716'; // Google test unit
    }
    // Amazon fork: production Android banner unit.
    return 'ca-app-pub-2731774500195310/1568232456';
  }

  String get interstitialAdUnitId {
    if (Platform.isIOS) {
      // REPLACE: ca-app-pub-xxxxxxxx/xxxxxxxx (AdMob — iOS Interstitial Unit ID)
      return 'ca-app-pub-3940256099942544/4411468910'; // Google test unit
    }
    // Amazon fork: production Android interstitial unit.
    return 'ca-app-pub-2731774500195310/2861132826';
  }

  /// Loads a single interstitial. Returns `null` on any failure — network,
  /// fill, SDK not initialized — so callers can safely no-op.
  Future<InterstitialAd?> loadInterstitial() async {
    if (!isAvailable) return null;

    final completer = Completer<InterstitialAd?>();
    InterstitialAd.load(
      adUnitId: interstitialAdUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          if (!completer.isCompleted) completer.complete(ad);
        },
        onAdFailedToLoad: (error) {
          ErrorHandler.report(
            Exception(error.message),
            StackTrace.current,
            message: 'Interstitial ad failed to load',
            context: 'admob_service.loadInterstitial',
            severity: ErrorSeverity.warning,
          );
          if (!completer.isCompleted) completer.complete(null);
        },
      ),
    );
    return completer.future;
  }

  /// Runs the consent flow, then initializes the Mobile Ads SDK if (and
  /// only if) ads may be requested. Safe to call once at app startup;
  /// never throws — failures are caught and recorded so [isAvailable]
  /// reports false and callers can skip ad requests entirely.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    final canRequestAds = await ConsentService.instance.gatherConsent();
    await _applyConsent(canRequestAds);
  }

  /// Call after the user changes their privacy choices: starts the SDK if
  /// ads are now allowed and it was not started yet. It never stops a
  /// running SDK; Google applies the new choice to what it serves.
  Future<void> onConsentChanged() async {
    final canRequestAds = await ConsentService.instance.refreshState();
    await _applyConsent(canRequestAds);
  }

  /// Call when the app returns to the foreground. If reading Google's
  /// consent answer failed earlier, asks again, once (see [consentOutcome]).
  Future<void> retryConsentIfNeeded() async {
    final canRequestAds = await ConsentService.instance.retryIfNeeded();
    if (canRequestAds == null) return;
    await _applyConsent(canRequestAds);
  }

  Future<void> _applyConsent(bool canRequestAds) async {
    await _startSdkIfAllowed(canRequestAds);
    availability.value = isAvailable;
  }

  Future<void> _startSdkIfAllowed(bool canRequestAds) async {
    if (!canRequestAds || _sdkStarted) return;
    try {
      await MobileAds.instance.initialize();
      _sdkStarted = true;
      availability.value = true;
    } catch (error, stackTrace) {
      _initializationFailed = true;
      availability.value = false;
      ErrorHandler.report(
        error,
        stackTrace,
        message: 'AdMob SDK failed to initialize',
        context: 'admob_service.initialize',
        severity: ErrorSeverity.warning,
      );
    }
  }

  /// Loads a single adaptive banner ad. Returns `null` on any failure
  /// (network, fill, SDK not initialized) — the caller
  /// (`banner_ad_widget.dart`) treats a null result as "render nothing."
  Future<BannerAd?> loadBanner({
    required void Function() onFailed,
  }) async {
    if (!isAvailable) {
      onFailed();
      return null;
    }

    // KatharScan parity: fixed 320x50 standard banner, not anchored adaptive.
    const sizeResult = AdSize.banner;

    BannerAd? banner;
    final completer = Completer<BannerAd?>();

    banner = BannerAd(
      adUnitId: bannerAdUnitId,
      size: sizeResult,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (!completer.isCompleted) completer.complete(ad as BannerAd);
        },
        onAdFailedToLoad: (ad, error) {
          ad.dispose();
          ErrorHandler.report(
            Exception(error.message),
            StackTrace.current,
            message: 'Banner ad failed to load',
            context: 'admob_service.loadBanner',
            severity: ErrorSeverity.warning,
          );
          onFailed();
          if (!completer.isCompleted) completer.complete(null);
        },
      ),
    );

    await banner.load();
    return completer.future;
  }
}
