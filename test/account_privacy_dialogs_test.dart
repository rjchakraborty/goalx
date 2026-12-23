import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/account_privacy_dialogs.dart';

void main() {
  setUpAll(() async {
    final loader = FontLoader('Montserrat');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/Montserrat_$weight.ttf'));
    }
    await loader.load();
  });
  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 2.0]) {
      for (final size in [const Size(320, 568), const Size(1024, 768)]) {
        for (final deletion in [false, true]) {
          final label = '${deletion ? 'deletion' : 'adult'}-${brightness.name}-'
              '${size.width.toInt()}-${scale.toInt()}x';
          testWidgets('$label keeps actions visible and cancellation safe',
              (tester) async {
            final output = Platform.environment['GOALX_VISUAL_CAPTURE_DIR'];
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final boundary = GlobalKey();
            bool? result;
            await tester.pumpWidget(RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: brightness == Brightness.light
                    ? AppTheme.lightTheme()
                    : AppTheme.darkTheme(),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: Builder(
                    builder: (context) => Scaffold(
                            body: TextButton(
                          onPressed: () async {
                            result = await showDialog<bool>(
                                context: context,
                                builder: (_) => deletion
                                    ? const DeleteGoalXAccountDialog()
                                    : const SaathiAdultDialog());
                          },
                          child: const Text('Open'),
                        ))),
              ),
            ));
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            if (!deletion) {
              expect(find.text('Before we chat'), findsOneWidget);
              expect(find.textContaining('GoalX’s AI guidance'), findsOneWidget);
              expect(find.text('Sara is for adults'), findsNothing);
            }
            final action = find.text(
                deletion ? 'Delete account and data' : 'I am 18 or older');
            expect(action.hitTestable(), findsOneWidget);
            final render = boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
            Future<void> capture(String suffix) async {
              if (output == null || output.isEmpty) return;
              await tester.runAsync(() async {
                final image = await render.toImage();
                final bytes =
                    await image.toByteData(format: ui.ImageByteFormat.png);
                final folder = Directory('$output/dialog-visuals-final')
                  ..createSync(recursive: true);
                File('${folder.path}/$label$suffix.png')
                    .writeAsBytesSync(bytes!.buffer.asUint8List());
                image.dispose();
              });
            }

            await capture('');
            if (size.width == 320 && (deletion || scale == 2)) {
              await tester.drag(
                  find.byType(SingleChildScrollView), const Offset(0, -2500));
              await tester.pumpAndSettle();
              expect(action.hitTestable(), findsOneWidget);
              expect(tester.takeException(), isNull);
              await capture('-scrolled');
            }
            await tester.tap(find.text(deletion ? 'Cancel' : 'Not now'));
            await tester.pumpAndSettle();
            expect(result, false);
            expect(find.byType(AlertDialog), findsNothing);
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(result, true);
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  }
}
