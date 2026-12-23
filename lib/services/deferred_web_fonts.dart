import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'flow_diagnostics.dart';

class DeferredWebFonts {
  static Future<void>? _loading;

  static Future<void> load() {
    if (!kIsWeb) return Future<void>.value();
    return _loading ??= _load();
  }

  static Future<void> _load() async {
    final flow = FlowDiagnostics('web.fonts');
    try {
      final eager = jsonDecode(await rootBundle.loadString('FontManifest.json'))
          as List<dynamic>;
      if (eager.any((family) => family['family'] == 'Montserrat')) return;
      final families =
          jsonDecode(await rootBundle.loadString('DeferredFontManifest.json'))
              as List<dynamic>;
      for (final family in families) {
        final fonts = List<Map<String, dynamic>>.from((family['fonts'] as List)
            .map((font) => Map<String, dynamic>.from(font)));
        fonts.sort(
            (first, second) => _priority(first).compareTo(_priority(second)));
        for (final font in fonts) {
          try {
            final bytes = await rootBundle.load(font['asset'] as String);
            final loader = FontLoader(family['family'] as String)
              ..addFont(Future.value(bytes));
            await loader.load();
          } catch (error) {
            flow.event('font_unavailable', error: error);
          }
        }
      }
      flow.event('settled');
    } catch (error) {
      flow.event('unavailable', error: error);
    }
  }

  static int _priority(Map<String, dynamic> font) {
    if (font['style'] == 'italic') return 10;
    return switch (font['weight']) {
      400 => 0,
      700 => 1,
      500 => 2,
      600 => 3,
      _ => 4,
    };
  }
}
