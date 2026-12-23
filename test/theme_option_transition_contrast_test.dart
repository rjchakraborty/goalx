import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/screens/settings_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

// Component rendering evidence only. No Auth, notification capability or
// persistence/provider acceptance is claimed by these timed frame checks.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('goalx_theme_contrast_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
  });

  tearDown(() {
    Get.reset();
    GetStorage().listenable.value.clear();
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  for (final scale in [1.0, 1.5]) {
    for (final initial in [ThemeMode.light, ThemeMode.dark]) {
      final target =
          initial == ThemeMode.light ? ThemeMode.dark : ThemeMode.light;
      testWidgets('${initial.name} to ${target.name} contrast at scale $scale',
          (tester) async {
        Get.testMode = true;
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final storage = GetStorage();
        storage.listenable.value.clear();
        storage.writeInMemory('theme_mode', initial.name);
        storage.writeInMemory(
            'selected_currency',
            jsonEncode({
              'name': 'US Dollar',
              'symbol': '\$',
              'exchangeRateToUSD': 1.0,
            }));
        await tester.pumpWidget(GetMaterialApp(
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          themeMode: initial,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: SettingsScreen()),
        ));
        await tester.pumpAndSettle();
        final title = target == ThemeMode.dark ? 'Dark' : 'Light';
        final subtitle = 'Always use ${target.name} theme';
        await tester.ensureVisible(find.text(title));
        await tester.pumpAndSettle();
        final card = find.byWidgetPredicate((widget) =>
            widget is Semantics &&
            widget.properties.identifier == 'settings-theme-${target.name}');
        final ink = find.descendant(of: card, matching: find.byType(InkWell));
        final beforeTheme = Theme.of(tester.element(card));
        final beforeInk = tester.widget<InkWell>(ink);
        final capturedOverlay =
            beforeInk.overlayColor?.resolve({WidgetState.pressed});
        final capturedHighlight = capturedOverlay ?? beforeTheme.highlightColor;
        final capturedSplash = capturedOverlay ?? beforeTheme.splashColor;
        await tester.tap(find.text(title));
        await tester.pump();
        for (var frame = 0; frame <= 20; frame++) {
          final decoration = tester
              .widget<DecoratedBox>(find
                  .descendant(
                    of: card,
                    matching: find.byType(DecoratedBox),
                  )
                  .first)
              .decoration as BoxDecoration;
          final surface = Theme.of(tester.element(card)).colorScheme.surface;
          final background = Color.alphaBlend(
            decoration.color ?? Colors.transparent,
            surface,
          );
          for (final text in [title, subtitle]) {
            final foreground =
                tester.widget<Text>(find.text(text)).style!.color!;
            // Ink features retain their pointer-down color while the theme
            // changes. Check both plain fill and overlapping captured layers.
            final pressedBackground = Color.alphaBlend(capturedHighlight,
                Color.alphaBlend(capturedSplash, background));
            for (final actualBackground in [background, pressedBackground]) {
              final rendered = Color.alphaBlend(foreground, actualBackground);
              final a = rendered.computeLuminance();
              final b = actualBackground.computeLuminance();
              final ratio =
                  (a > b ? a + .05 : b + .05) / (a > b ? b + .05 : a + .05);
              expect(ratio, greaterThanOrEqualTo(4.5),
                  reason: '$text contrast at ${frame * 20}ms, scale $scale, '
                      'including pointer-down ink');
            }
          }
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }
}
