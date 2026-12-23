import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

class PlatformSettingsService {
  PlatformSettingsService._();

  static const MethodChannel _channel =
      MethodChannel('com.goal.finance/intent_handler');

  static Future<bool> openAppSettings() async {
    if (kIsWeb) return false;
    try {
      if (Platform.isIOS || Platform.isMacOS) {
        return await launchUrl(
          Uri.parse('app-settings:'),
          mode: LaunchMode.externalApplication,
        );
      }
      if (Platform.isAndroid) {
        return await _channel.invokeMethod<bool>('openAppSettings') ?? false;
      }
    } catch (_) {
      return false;
    }
    return false;
  }
}
