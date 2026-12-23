import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';

/// Activates platform attestation before Firebase AI Logic is used.
///
/// The web key is supplied at build time because every contributor should use
/// an App Check registration owned by their Firebase project.
class FirebaseAppCheckService {
  static const String _webSiteKey =
      String.fromEnvironment('GOALX_APP_CHECK_WEB_KEY');
  static const String _additionalWebHosts =
      String.fromEnvironment('GOALX_APP_CHECK_WEB_HOSTS');

  static bool _activated = false;
  static Object? _activationError;

  static bool get isActivated => _activated;
  static Object? get activationError => _activationError;

  static bool get isPlatformSupported =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  static String get unavailableMessage {
    if (!isPlatformSupported) {
      return 'Sara AI is not supported on this platform yet.';
    }
    return 'Sara AI could not verify this app. Please restart and try again.';
  }

  static Future<void> activate() async {
    if (_activated) return;

    if (!isPlatformSupported) {
      debugPrint('Firebase App Check is not supported on this platform.');
      return;
    }

    if (kIsWeb && _webSiteKey.trim().isEmpty) {
      _activationError = StateError(
        'Firebase App Check is not configured. Provide '
        'GOALX_APP_CHECK_WEB_KEY at build time.',
      );
      debugPrint('Firebase App Check skipped because no web key was provided.');
      return;
    }

    // reCAPTCHA rejects Firebase preview-channel hosts unless every generated
    // hostname is registered. Activating there also schedules token refreshes
    // that surface as uncaught browser exceptions. Fail closed instead: AI
    // remains unavailable while the rest of GoalX can be release-tested.
    // Custom production domains must be explicitly supplied at build time.
    if (kIsWeb && !isTrustedWebHost(Uri.base.host)) {
      _activationError = StateError(
        'Firebase App Check is not configured for ${Uri.base.host}.',
      );
      debugPrint('Firebase App Check skipped for unapproved web host.');
      return;
    }

    try {
      await FirebaseAppCheck.instance.activate(
        providerWeb: kIsWeb ? ReCaptchaV3Provider(_webSiteKey) : null,
        providerAndroid: kDebugMode
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider(),
        providerApple: kDebugMode
            ? const AppleDebugProvider()
            : const AppleAppAttestWithDeviceCheckFallbackProvider(),
      );
      await FirebaseAppCheck.instance.setTokenAutoRefreshEnabled(true);
      _activationError = null;
      _activated = true;
    } catch (error) {
      _activationError = error;
      debugPrint('Firebase App Check activation failed: $error');
    }
  }

  @visibleForTesting
  static bool isTrustedWebHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized == 'goalx.web.app' ||
        normalized == 'goalx.firebaseapp.com' ||
        normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1') {
      return true;
    }
    return _additionalWebHosts
        .split(',')
        .map((value) => value.trim().toLowerCase())
        .where((value) => value.isNotEmpty)
        .contains(normalized);
  }
}
