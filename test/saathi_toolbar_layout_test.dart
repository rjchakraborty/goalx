import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/screens/ai_chatbot_screen.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/utils/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final loader = FontLoader('Montserrat')
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Montserrat_SemiBold.ttf'));
    await loader.load();
  });

  for (final width in <double>[375, 411]) {
    for (final brightness in Brightness.values) {
      for (final scale in <double>[1, 1.3]) {
        testWidgets(
          'Saathi toolbar is readable at ${width}px, $brightness, ${scale}x',
          (tester) async {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = Size(width, 812);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(tester.view.resetPhysicalSize);

            final theme = brightness == Brightness.light
                ? AppTheme.lightTheme()
                : AppTheme.darkTheme();

            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 812),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Builder(
                    builder: (context) => Scaffold(
                      appBar: AppBar(
                        titleSpacing: DesignTokens.spacingXs,
                        toolbarHeight:
                            SaathiToolbarTitle.toolbarHeightFor(context),
                        leading: const IconButton(
                          onPressed: null,
                          tooltip: 'Back to dashboard',
                          icon: Icon(Icons.arrow_back_rounded),
                        ),
                        title: const SaathiToolbarTitle(),
                        actions: const [
                          SizedBox(width: 48),
                          SizedBox(width: 54),
                          SizedBox(width: 48),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );

            expect(tester.takeException(), isNull);

            final title = tester.widget<Text>(
              find.byKey(SaathiToolbarTitle.titleKey),
            );
            final subtitle = tester.widget<Text>(
              find.byKey(SaathiToolbarTitle.subtitleKey),
            );
            final titleStyle = title.style!;
            final subtitleStyle = subtitle.style!;

            expect(titleStyle.fontSize, 16);
            expect(titleStyle.height, 22 / 16);
            expect(titleStyle.fontWeight, FontWeight.w600);
            expect(titleStyle.color, theme.colorScheme.onSurface);

            expect(subtitleStyle.fontSize, 12);
            expect(subtitleStyle.height, 16 / 12);
            expect(subtitleStyle.fontWeight, FontWeight.w500);
            expect(subtitleStyle.color, theme.colorScheme.onSurfaceVariant);
            expect(subtitleStyle.color!.a, 1);
            expect(subtitle.maxLines, scale > 1.15 ? 2 : 1);

            final appBarBackground = theme.appBarTheme.backgroundColor!;
            expect(_contrast(titleStyle.color!, appBarBackground),
                greaterThan(4.5));
            expect(
              _contrast(subtitleStyle.color!, appBarBackground),
              greaterThan(4.5),
            );

            final titleParagraph = tester.renderObject<RenderParagraph>(
              find.byKey(SaathiToolbarTitle.titleKey),
            );
            final subtitleParagraph = tester.renderObject<RenderParagraph>(
              find.byKey(SaathiToolbarTitle.subtitleKey),
            );
            expect(titleParagraph.didExceedMaxLines, isFalse);
            expect(
              subtitleParagraph.didExceedMaxLines,
              isFalse,
              reason: 'subtitle size=${subtitleParagraph.size}, maxIntrinsic='
                  '${subtitleParagraph.getMaxIntrinsicWidth(double.infinity)}',
            );

            final toolbarRect = tester.getRect(find.byType(NavigationToolbar));
            final headerRect = tester.getRect(
              find.byKey(SaathiToolbarTitle.headerKey),
            );
            expect(toolbarRect.height, scale > 1.15 ? 80 : kToolbarHeight);
            expect(toolbarRect.contains(headerRect.topLeft), isTrue);
            expect(toolbarRect.contains(headerRect.bottomRight), isTrue);
          },
        );
      }
    }
  }
}

double _contrast(Color foreground, Color background) {
  final lighter = math.max(
    foreground.computeLuminance(),
    background.computeLuminance(),
  );
  final darker = math.min(
    foreground.computeLuminance(),
    background.computeLuminance(),
  );
  return (lighter + 0.05) / (darker + 0.05);
}
