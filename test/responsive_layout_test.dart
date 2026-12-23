import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/responsive_page_frame.dart';

void main() {
  group('GoalX window classes', () {
    test('uses width for web including shallow browser windows', () {
      expect(
        ResponsiveUtils.windowClassForSize(
          const Size(1366, 500),
          web: true,
          platform: TargetPlatform.android,
        ),
        GoalXWindowClass.expanded,
      );
    });

    test('preserves compact navigation on landscape phones', () {
      expect(
        ResponsiveUtils.windowClassForSize(
          const Size(844, 390),
          web: false,
          platform: TargetPlatform.iOS,
        ),
        GoalXWindowClass.compact,
      );
    });

    test('uses the 1024 logical pixel expanded boundary', () {
      expect(
        ResponsiveUtils.windowClassForSize(
          const Size(1023, 768),
          web: true,
        ),
        GoalXWindowClass.medium,
      );
      expect(
        ResponsiveUtils.windowClassForSize(
          const Size(1024, 768),
          web: true,
        ),
        GoalXWindowClass.expanded,
      );
    });
  });

  testWidgets('form page frame stays readable on desktop', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResponsivePageFrame(
            kind: ResponsiveContentKind.form,
            child: SizedBox(key: ValueKey('form-content'), height: 100),
          ),
        ),
      ),
    );

    expect(
      tester.getSize(find.byKey(const ValueKey('form-content'))).width,
      lessThanOrEqualTo(ResponsiveUtils.maxFormContentWidth),
    );
  });

  testWidgets('form intro and controls share one horizontal axis',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: ResponsiveFormLayout(
              title: 'Page title',
              description: 'Supporting description',
              child: SizedBox(height: 100),
            ),
          ),
        ),
      ),
    );

    final introLeft = tester
        .getTopLeft(
          find.byKey(const ValueKey('form-page-intro-content')),
        )
        .dx;
    final bodyLeft = tester
        .getTopLeft(
          find.byKey(const ValueKey('form-page-body-content')),
        )
        .dx;

    expect(introLeft, bodyLeft);
    expect(find.byType(Card), findsOneWidget);
  });

  testWidgets('flat form layout adds no surface card', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResponsiveFormLayout(
            title: 'Page title',
            description: 'Supporting description',
            surface: false,
            child: SizedBox(height: 100),
          ),
        ),
      ),
    );

    expect(find.byType(Card), findsNothing);
  });

  testWidgets('split view changes from row to stack at its threshold',
      (tester) async {
    Future<void> pumpAt(Size size) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ResponsiveSplitView(
              minWidth: 900,
              primary: SizedBox(
                key: ValueKey('primary'),
                width: 100,
                height: 100,
              ),
              secondary: SizedBox(
                key: ValueKey('secondary'),
                width: 100,
                height: 100,
              ),
            ),
          ),
        ),
      );
    }

    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await pumpAt(const Size(1200, 800));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('primary'))).dy,
      tester.getTopLeft(find.byKey(const ValueKey('secondary'))).dy,
    );

    await pumpAt(const Size(800, 1000));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('secondary'))).dy,
      greaterThan(tester.getTopLeft(find.byKey(const ValueKey('primary'))).dy),
    );
  });
}
