import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/goal_state_backdrop.dart';

void main() {
  group('GoalStateBackdropGeometry', () {
    test('progress raises the contour monotonically', () {
      final geometries = <double>[0, 0.2, 0.5, 0.8, 1]
          .map(
            (progress) => GoalStateBackdropGeometry.resolve(
              progress: progress,
              pace: 0,
              isComplete: false,
              brightness: Brightness.light,
            ),
          )
          .toList();

      for (var index = 1; index < geometries.length; index++) {
        expect(
          geometries[index].fillExtent,
          greaterThan(geometries[index - 1].fillExtent),
        );
      }
      expect(
        geometries.first.fillExtent,
        GoalStateBackdropGeometry.minFillExtent,
      );
      expect(
        geometries.last.fillExtent,
        GoalStateBackdropGeometry.maxFillExtent,
      );
    });

    test('invalid and out-of-range state remains finite and bounded', () {
      final invalid = GoalStateBackdropGeometry.resolve(
        progress: double.nan,
        pace: double.nan,
        isComplete: false,
        brightness: Brightness.light,
      );
      final belowRange = GoalStateBackdropGeometry.resolve(
        progress: -8,
        pace: -8,
        isComplete: false,
        brightness: Brightness.light,
      );
      final aboveRange = GoalStateBackdropGeometry.resolve(
        progress: 8,
        pace: 8,
        isComplete: false,
        brightness: Brightness.light,
      );

      expect(invalid.progress, 0);
      expect(invalid.fillExtent.isFinite, isTrue);
      expect(invalid.tiltRadians, 0);
      expect(belowRange.progress, 0);
      expect(
        belowRange.tiltRadians.abs(),
        lessThanOrEqualTo(GoalStateBackdropGeometry.maxTiltRadians),
      );
      expect(aboveRange.progress, 1);
      expect(aboveRange.isResolved, isTrue);
      expect(aboveRange.tiltRadians, 0);
    });

    test('pace is subtle and completion resolves the contour', () {
      final behind = GoalStateBackdropGeometry.resolve(
        progress: 0.5,
        pace: -10,
        isComplete: false,
        brightness: Brightness.light,
      );
      final ahead = GoalStateBackdropGeometry.resolve(
        progress: 0.5,
        pace: 10,
        isComplete: false,
        brightness: Brightness.light,
      );
      final complete = GoalStateBackdropGeometry.resolve(
        progress: 0.5,
        pace: 1,
        isComplete: true,
        brightness: Brightness.light,
      );

      expect(
        behind.tiltRadians,
        GoalStateBackdropGeometry.maxTiltRadians,
      );
      expect(
        ahead.tiltRadians,
        -GoalStateBackdropGeometry.maxTiltRadians,
      );
      expect(complete.progress, 1);
      expect(complete.fillExtent, GoalStateBackdropGeometry.maxFillExtent);
      expect(complete.tiltRadians, 0);
      expect(complete.contourAmplitude, lessThan(ahead.contourAmplitude));
      expect(complete.isResolved, isTrue);
    });

    test('theme roles and alpha stay inside the quiet visual limits', () {
      final lightTheme = AppTheme.lightTheme();
      final darkTheme = AppTheme.darkTheme();
      final lightColors = GoalStateBackdropColors.from(lightTheme.colorScheme);
      final darkColors = GoalStateBackdropColors.from(darkTheme.colorScheme);
      final lightGeometry = GoalStateBackdropGeometry.resolve(
        progress: 0.7,
        pace: 0,
        isComplete: false,
        brightness: Brightness.light,
      );
      final darkGeometry = GoalStateBackdropGeometry.resolve(
        progress: 0.7,
        pace: 0,
        isComplete: false,
        brightness: Brightness.dark,
      );

      expect(lightColors.accent, lightTheme.colorScheme.tertiary);
      expect(lightColors.neutral, lightTheme.colorScheme.surfaceContainerLow);
      expect(darkColors.accent, darkTheme.colorScheme.tertiary);
      expect(darkColors.neutral, darkTheme.colorScheme.surfaceContainerLow);
      expect(darkColors, isNot(lightColors));
      expect(
        lightGeometry.opacity,
        inInclusiveRange(0, GoalStateBackdropGeometry.maxLightOpacity),
      );
      expect(
        darkGeometry.opacity,
        inInclusiveRange(0, GoalStateBackdropGeometry.maxDarkOpacity),
      );
      expect(darkGeometry.opacity, greaterThan(lightGeometry.opacity));
    });
  });

  testWidgets('decoration adds no semantics and leaves child input intact',
      (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    final child = Semantics(
      label: 'Open goal',
      button: true,
      child: GestureDetector(
        key: const Key('goal-action'),
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox(
          width: 240,
          height: 320,
          child: Text('Goal content'),
        ),
      ),
    );

    await tester.pumpWidget(_host(child: child));
    await tester.pumpAndSettle();
    final directSemantics = _semanticsSnapshot();

    await tester.pumpWidget(
      _host(
        child: GoalStateBackdrop(
          progress: 0.6,
          pace: 0.4,
          child: child,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(_semanticsSnapshot(), directSemantics);
    expect(find.semantics.byLabel(RegExp(r'^Open goal')), findsOne);
    final backdrop = find.byType(GoalStateBackdrop);
    expect(
      find.descendant(
        of: backdrop,
        matching: find.byType(ExcludeSemantics),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: backdrop,
        matching: find.byWidgetPredicate(
          (widget) => widget is IgnorePointer && widget.ignoring,
        ),
      ),
      findsOneWidget,
    );
    expect(
        tester.widget(find.byKey(const Key('goal-action'))), same(child.child));

    await tester.tap(find.byKey(const Key('goal-action')));
    await tester.pump();
    expect(taps, 1);
    semantics.dispose();
  });

  testWidgets('reduced motion removes the contour transition', (tester) async {
    await tester.pumpWidget(
      _host(
        disableAnimations: true,
        child: const GoalStateBackdrop(
          progress: 0.5,
          pace: 0,
          child: SizedBox(width: 240, height: 320),
        ),
      ),
    );

    var animation =
        tester.widget<TweenAnimationBuilder<GoalStateBackdropGeometry>>(
      find.byType(TweenAnimationBuilder<GoalStateBackdropGeometry>),
    );
    expect(animation.duration, Duration.zero);

    await tester.pumpWidget(
      _host(
        child: const GoalStateBackdrop(
          progress: 0.5,
          pace: 0,
          child: SizedBox(width: 240, height: 320),
        ),
      ),
    );

    animation = tester.widget<TweenAnimationBuilder<GoalStateBackdropGeometry>>(
      find.byType(TweenAnimationBuilder<GoalStateBackdropGeometry>),
    );
    expect(animation.duration, DesignTokens.durationSlow);
  });
}

Widget _host({
  required Widget child,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: AppTheme.lightTheme(),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Scaffold(
        body: Center(child: child),
      ),
    ),
  );
}

List<String> _semanticsSnapshot() {
  return find.semantics.byPredicate((node) => true).evaluate().map((node) {
    final data = node.getSemanticsData();
    return <Object?>[
      data.label,
      data.value,
      data.role,
      data.hasAction(SemanticsAction.tap),
      data.flagsCollection.isButton,
    ].join('|');
  }).toList();
}
