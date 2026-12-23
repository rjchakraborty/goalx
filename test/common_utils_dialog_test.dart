import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/utils/common_utils.dart';

void main() {
  tearDown(Get.reset);

  for (final dark in [false, true]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets(
          'error dismissal is readable and works dark=$dark scale=$scale',
          (tester) async {
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final theme = dark ? AppTheme.darkTheme() : AppTheme.lightTheme();
        await tester.pumpWidget(GetMaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const Scaffold(body: Text('Underlying page')),
        ));
        CommonUtils.showCommonDialog('Error',
            'Failed to load user profile: [cloud_firestore/unavailable] The service is currently unavailable. This is a most likely a transient condition and may be corrected by retrying with a backoff.');
        await tester.pumpAndSettle();

        final label = tester.widget<RichText>(find.descendant(
          of: find.text('OK'),
          matching: find.byType(RichText),
        ));
        final color = label.text.style!.color!;
        final dialog = tester.widget<Dialog>(find.byType(Dialog));
        final surface = dialog.backgroundColor ??
            theme.dialogTheme.backgroundColor ??
            theme.colorScheme.surface;
        final foreground = color.computeLuminance();
        final background = surface.computeLuminance();
        final contrast = foreground > background
            ? (foreground + .05) / (background + .05)
            : (background + .05) / (foreground + .05);
        expect(contrast, greaterThanOrEqualTo(4.5));
        expect(color.a, 1);
        expect(tester.getRect(find.text('OK')).bottom, lessThanOrEqualTo(812));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('Error'), findsNothing);
        expect(find.text('Underlying page'), findsOneWidget);
      });
    }
  }
}
