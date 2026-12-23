import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/screens/ai_chatbot_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'Saathi composer keeps primary and supporting text readable in $brightness',
      (tester) async {
        final theme = brightness == Brightness.light
            ? AppTheme.lightTheme()
            : AppTheme.darkTheme();
        late TextStyle hintStyle;
        late TextStyle inputStyle;
        late Color surfaceColor;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Builder(
              builder: (context) {
                hintStyle = SaathiComposerTypography.hintStyle(context);
                inputStyle = SaathiComposerTypography.inputStyle(context);
                surfaceColor = SaathiComposerTypography.surfaceColor(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(hintStyle.color, theme.colorScheme.onSurfaceVariant);
        expect(hintStyle.color!.a, 1);
        expect(inputStyle.color, theme.colorScheme.onSurface);
        expect(inputStyle.color!.a, 1);
        expect(inputStyle.color, isNot(hintStyle.color));

        expect(hintStyle.fontFamily, 'Montserrat');
        expect(hintStyle.fontSize, 14);
        expect(hintStyle.fontWeight, FontWeight.w400);
        expect(inputStyle.fontFamily, 'Montserrat');
        expect(inputStyle.fontSize, 14);
        expect(inputStyle.fontWeight, FontWeight.w400);

        expect(
          _contrast(hintStyle.color!, surfaceColor),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrast(inputStyle.color!, surfaceColor),
          greaterThanOrEqualTo(4.5),
        );
      },
    );
  }
}

double _contrast(Color foreground, Color background) {
  final composite = Color.alphaBlend(foreground, background);
  final lighter = math.max(
    composite.computeLuminance(),
    background.computeLuminance(),
  );
  final darker = math.min(
    composite.computeLuminance(),
    background.computeLuminance(),
  );
  return (lighter + 0.05) / (darker + 0.05);
}
