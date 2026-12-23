import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/device_orientation_gate.dart';

void main() {
  const contentKey = ValueKey('protected-content');

  for (final platform in <TargetPlatform>[
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    testWidgets('keeps ${platform.name} phone content in portrait',
        (tester) async {
      await _pumpGate(
        tester,
        platform: platform,
        size: const Size(390, 844),
      );

      expect(find.byKey(contentKey), findsOneWidget);
      expect(
          find.byKey(const ValueKey('device-orientation-gate')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('blocks ${platform.name} phone content in landscape',
        (tester) async {
      await _pumpGate(
        tester,
        platform: platform,
        size: const Size(844, 390),
      );

      expect(find.byKey(contentKey), findsNothing);
      expect(find.byKey(const ValueKey('device-orientation-gate')),
          findsOneWidget);
      expect(find.text('Rotate your phone'), findsOneWidget);
      expect(find.text('GoalX is designed for portrait on phones.'),
          findsOneWidget);
      _expectOpaqueSemanticText(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('blocks ${platform.name} tablet content in portrait',
        (tester) async {
      await _pumpGate(
        tester,
        platform: platform,
        size: const Size(800, 1200),
      );

      expect(find.byKey(contentKey), findsNothing);
      expect(find.byKey(const ValueKey('device-orientation-gate')),
          findsOneWidget);
      expect(find.text('Rotate your tablet'), findsOneWidget);
      expect(
        find.text('GoalX uses a landscape workspace on tablets.'),
        findsOneWidget,
      );
      _expectOpaqueSemanticText(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps ${platform.name} tablet content in landscape',
        (tester) async {
      await _pumpGate(
        tester,
        platform: platform,
        size: const Size(1200, 800),
      );

      expect(find.byKey(contentKey), findsOneWidget);
      expect(
          find.byKey(const ValueKey('device-orientation-gate')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  test('uses the platform 600dp tablet-class boundary', () {
    expect(DeviceOrientationGate.isTabletClass(const Size(599, 1000)), isFalse);
    expect(DeviceOrientationGate.isTabletClass(const Size(600, 1000)), isTrue);
  });

  test('rejects a square window for both device classes', () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size.square(599),
        displaySize: const Size(599, 1000),
      ),
      isFalse,
    );
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size.square(600),
        displaySize: const Size(600, 1000),
      ),
      isFalse,
    );
  });

  test('Android rejects a landscape window on a portrait tablet display', () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(1200, 800),
        displaySize: const Size(800, 1200),
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
  });

  test('Android accepts a portrait phone window with a stale landscape display',
      () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(390, 844),
        displaySize: const Size(844, 390),
        platform: TargetPlatform.android,
      ),
      isTrue,
    );
  });

  test('Android rejects a landscape phone window with a portrait display', () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(844, 390),
        displaySize: const Size(390, 844),
        platform: TargetPlatform.android,
      ),
      isFalse,
    );
  });

  testWidgets(
      'Android renders a portrait phone when display orientation is stale',
      (tester) async {
    await _pumpGate(
      tester,
      platform: TargetPlatform.android,
      size: const Size(390, 844),
      displaySize: const Size(844, 390),
    );

    expect(find.byKey(contentKey), findsOneWidget);
    expect(find.byKey(const ValueKey('device-orientation-gate')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('iOS accepts a landscape iPad window on its natural portrait display',
      () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(1200, 800),
        displaySize: const Size(800, 1200),
        platform: TargetPlatform.iOS,
      ),
      isTrue,
    );
  });

  test('iOS rejects a portrait iPad window', () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(800, 1200),
        displaySize: const Size(800, 1200),
        platform: TargetPlatform.iOS,
      ),
      isFalse,
    );
  });

  test('accepts matching phone and tablet orientation pairs', () {
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(390, 844),
        displaySize: const Size(390, 844),
      ),
      isTrue,
    );
    expect(
      DeviceOrientationGate.isSupportedOrientation(
        const Size(1200, 800),
        displaySize: const Size(1200, 800),
      ),
      isTrue,
    );
  });

  test('orientation guidance roles stay opaque and readable in both themes',
      () {
    for (final theme in <ThemeData>[
      AppTheme.lightTheme(),
      AppTheme.darkTheme(),
    ]) {
      final colors = theme.colorScheme;
      for (final foreground in <Color>[
        colors.onSurface,
        colors.onSurfaceVariant,
      ]) {
        expect(foreground.a, 1);
        expect(
          _contrastRatio(foreground, colors.surface),
          greaterThanOrEqualTo(4.5),
        );
      }
    }
  });
}

Future<void> _pumpGate(
  WidgetTester tester, {
  required TargetPlatform platform,
  required Size size,
  Size? displaySize,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.display.size = displaySize ?? size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.display.resetSize);

  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme().copyWith(platform: platform),
      home: const DeviceOrientationGate(
        child: SizedBox(key: ValueKey('protected-content')),
      ),
    ),
  );
  await tester.pump();
}

void _expectOpaqueSemanticText(WidgetTester tester) {
  final context = tester.element(
    find.byKey(const ValueKey('device-orientation-gate')),
  );
  final colors = Theme.of(context).colorScheme;
  final title = tester.widget<Text>(
    find.byKey(const ValueKey('device-orientation-title')),
  );
  final guidance = tester.widget<Text>(
    find.byKey(const ValueKey('device-orientation-guidance')),
  );

  expect(title.style?.color, colors.onSurface);
  expect(title.style?.color?.a, 1);
  expect(guidance.style?.color, colors.onSurfaceVariant);
  expect(guidance.style?.color?.a, 1);
}

double _contrastRatio(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}
