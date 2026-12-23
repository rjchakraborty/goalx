import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/screens/auth_screen.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/app_theme.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final font = FontLoader('Montserrat')
      ..addFont(rootBundle.load('assets/fonts/Montserrat_Regular.ttf'));
    await font.load();
  });

  setUp(() {
    Get.testMode = true;
    Get.put<FirebaseController>(_LayoutFirebaseController());
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    AppMessageController.instance.reset();
    Get.reset();
  });

  for (final variant in <({
    String label,
    TargetPlatform platform,
    ThemeData theme,
    double topInset,
    double bottomInset,
  })>[
    (
      label: 'Android light',
      platform: TargetPlatform.android,
      theme: AppTheme.lightTheme(),
      topInset: 24,
      bottomInset: 24,
    ),
    (
      label: 'Android dark',
      platform: TargetPlatform.android,
      theme: AppTheme.darkTheme(),
      topInset: 24,
      bottomInset: 24,
    ),
    (
      label: 'iOS light',
      platform: TargetPlatform.iOS,
      theme: AppTheme.lightTheme(),
      topInset: 62,
      bottomInset: 34,
    ),
    (
      label: 'iOS dark',
      platform: TargetPlatform.iOS,
      theme: AppTheme.darkTheme(),
      topInset: 62,
      bottomInset: 34,
    ),
  ]) {
    testWidgets(
      'Auth welcome has a visible brand and contained actions in ${variant.label}',
      (tester) async {
        await _pumpAuth(
          tester,
          platform: variant.platform,
          theme: variant.theme,
          size: const Size(402, 874),
          topInset: variant.topInset,
          bottomInset: variant.bottomInset,
        );

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(scaffold.backgroundColor, variant.theme.scaffoldBackgroundColor);

        final mark = tester.widget<Material>(
          find.byKey(const Key('auth-brand-mark')),
        );
        final markShape = mark.shape! as RoundedRectangleBorder;
        final markImage = tester.widget<Image>(
          find.descendant(
            of: find.byKey(const Key('auth-brand-mark')),
            matching: find.byType(Image),
          ),
        );
        expect(mark.color, variant.theme.colorScheme.surface);
        expect(mark.elevation, DesignTokens.elevationLow);
        expect(markShape.side.color, variant.theme.colorScheme.outlineVariant);
        expect(
          markShape.borderRadius,
          BorderRadius.circular(DesignTokens.featureRadius),
        );
        expect(markImage.color, variant.theme.colorScheme.onSurface);
        expect(markImage.colorBlendMode, BlendMode.srcIn);
        expect(
          _contrast(markImage.color!, mark.color!),
          greaterThanOrEqualTo(4.5),
        );

        final actions = find.byKey(const Key('auth-actions-card'));
        expect(actions, findsOneWidget);
        final actionsRect = tester.getRect(actions);
        expect(actionsRect.left, greaterThanOrEqualTo(24));
        expect(actionsRect.right, lessThanOrEqualTo(402 - 24));
        expect(actionsRect.width, lessThanOrEqualTo(480));
        expect(actionsRect.top, lessThan(874 * 0.55));
        expect(
          tester.getRect(find.byKey(const Key('auth-brand-mark'))).top,
          lessThan(874 * 0.22),
        );

        for (final label in <String>[
          'Continue with Google',
          'Continue with Email',
          'Continue as Guest',
        ]) {
          expect(find.text(label), findsOneWidget);
          final button = _buttonFor(label);
          expect(tester.getRect(button).height, greaterThanOrEqualTo(48));
          expect(button.hitTestable(), findsOneWidget);
          _expectButtonBorderContrast(tester, button, variant.theme);
        }
        expect(
          find.text('Continue with Apple'),
          variant.platform == TargetPlatform.iOS
              ? findsOneWidget
              : findsNothing,
        );
        if (variant.platform == TargetPlatform.iOS) {
          _expectButtonBorderContrast(
            tester,
            _buttonFor('Continue with Apple'),
            variant.theme,
          );
        }
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('Auth welcome remains reachable in compact iOS landscape',
      (tester) async {
    await _pumpAuth(
      tester,
      platform: TargetPlatform.iOS,
      theme: AppTheme.lightTheme(),
      size: const Size(844, 390),
      topInset: 0,
      bottomInset: 21,
    );

    for (final label in <String>[
      'Continue with Google',
      'Continue with Apple',
      'Continue with Email',
      'Continue as Guest',
      'By continuing, you agree to our Terms of Service and Privacy Policy',
    ]) {
      final target = find.text(label);
      expect(target, findsOneWidget);
      await tester.ensureVisible(target);
      await tester.pump();
      expect(target.hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in <TargetPlatform>[
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    testWidgets(
      'Auth action labels stay inside targets with enlarged text on ${platform.name}',
      (tester) async {
        await _pumpAuth(
          tester,
          platform: platform,
          theme: AppTheme.lightTheme(),
          size: const Size(360, 800),
          textScale: 1.3,
          topInset: platform == TargetPlatform.iOS ? 54 : 24,
          bottomInset: platform == TargetPlatform.iOS ? 34 : 24,
        );

        final labels = <String>[
          'Continue with Google',
          if (platform == TargetPlatform.iOS) 'Continue with Apple',
          'Continue with Email',
          'Continue as Guest',
        ];
        for (final label in labels) {
          final text = find.text(label);
          await tester.ensureVisible(text);
          await tester.pump();
          final button = _buttonFor(label);
          final textRect = tester.getRect(text);
          final buttonRect = tester.getRect(button);
          expect(buttonRect.height, greaterThanOrEqualTo(48));
          expect(textRect.left, greaterThanOrEqualTo(buttonRect.left));
          expect(textRect.right, lessThanOrEqualTo(buttonRect.right));
          expect(textRect.top, greaterThanOrEqualTo(buttonRect.top));
          expect(textRect.bottom, lessThanOrEqualTo(buttonRect.bottom));
          expect(button.hitTestable(), findsOneWidget);
        }

        final legal = find.text(
          'By continuing, you agree to our Terms of Service and Privacy Policy',
        );
        await tester.ensureVisible(legal);
        await tester.pump();
        expect(legal.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('Email sheet can be cancelled back to the unchanged welcome card',
      (tester) async {
    await _pumpAuth(
      tester,
      platform: TargetPlatform.android,
      theme: AppTheme.lightTheme(),
      size: const Size(402, 874),
      topInset: 24,
      bottomInset: 24,
    );

    final originalCardRect =
        tester.getRect(find.byKey(const Key('auth-actions-card')));
    await tester.tap(find.text('Continue with Email'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with email'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    expect(find.bySemanticsIdentifier('auth-email-input'), findsOneWidget);
    expect(find.bySemanticsIdentifier('auth-password-input'), findsOneWidget);
    expect(find.bySemanticsIdentifier('auth-email-submit'), findsOneWidget);

    await tester.tap(find.byType(TextFormField).at(1));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Sign In'));
    await tester.pump();
    expect(
      tester.getRect(find.byKey(const Key('auth-email-close'))).top,
      greaterThanOrEqualTo(24),
    );
    expect(
      tester.getRect(find.text('Sign In')).bottom,
      lessThanOrEqualTo(874 - 320),
    );
    expect(tester.takeException(), isNull);

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.tap(find.byTooltip('Close email sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Continue with email'), findsNothing);
    expect(find.byKey(const Key('auth-actions-card')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('auth-actions-card'))),
      originalCardRect,
    );
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in <TargetPlatform>[
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    testWidgets(
      'Email sheet starts its close row at standard top padding on ${platform.name}',
      (tester) async {
        await _pumpAuth(
          tester,
          platform: platform,
          theme: AppTheme.lightTheme(),
          size: const Size(402, 874),
          topInset: platform == TargetPlatform.iOS ? 62 : 24,
          bottomInset: platform == TargetPlatform.iOS ? 34 : 24,
        );

        await tester.tap(find.text('Continue with Email'));
        await tester.pumpAndSettle();

        final sheetRect =
            tester.getRect(find.byKey(const Key('auth-email-sheet')));
        final closeRect =
            tester.getRect(find.byKey(const Key('auth-email-close')));
        expect(
          closeRect.top - sheetRect.top,
          closeTo(DesignTokens.spacingL, 0.01),
        );
        expect(closeRect.height,
            greaterThanOrEqualTo(DesignTokens.minTouchTarget));
        expect(closeRect.right, lessThanOrEqualTo(sheetRect.right));
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    testWidgets(
      'Email fields use the semantic idle outline in ${entry.key} mode',
      (tester) async {
        await _pumpAuth(
          tester,
          platform: TargetPlatform.android,
          theme: entry.value,
          size: const Size(402, 874),
          topInset: 24,
          bottomInset: 24,
        );

        await tester.tap(find.text('Continue with Email'));
        await tester.pumpAndSettle();

        final colors = entry.value.extension<InteractionStateColors>()!;
        _expectEmailInputBorders(
          tester,
          expectedCount: 2,
          expectedColor: colors.unselectedBorder,
          surface: entry.value.colorScheme.surface,
        );

        await tester.tap(find.text('Sign Up'));
        await tester.pumpAndSettle();
        _expectEmailInputBorders(
          tester,
          expectedCount: 4,
          expectedColor: colors.unselectedBorder,
          surface: entry.value.colorScheme.surface,
        );
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        'Inline password errors meet text contrast in ${entry.key} on ${platform.name}',
        (tester) async {
          try {
            await _pumpAuth(
              tester,
              platform: platform,
              theme: entry.value,
              size: const Size(402, 874),
              topInset: 24,
              bottomInset: 24,
            );
            await tester.tap(find.text('Continue with Email'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Sign Up'));
            await tester.pumpAndSettle();
            Finder field(String label) => find.byWidgetPredicate((widget) =>
                widget is TextField && widget.decoration?.labelText == label);
            await tester.enterText(field('Email'), 'contrast@example.test');
            await tester.enterText(field('Password'), 'short');
            await tester.enterText(field('Confirm Password'), 'other');
            await tester.ensureVisible(find.text('Create Account'));
            await tester.tap(find.text('Create Account'));
            await tester.pumpAndSettle();
            for (final label in [
              'Password must be at least 8 characters',
              'Passwords do not match',
            ]) {
              final error = find.text(label);
              expect(error, findsOneWidget);
              final text = tester.widget<Text>(error);
              final foreground = text.style?.color ??
                  DefaultTextStyle.of(tester.element(error)).style.color!;
              expect(
                _contrast(foreground, entry.value.colorScheme.surface),
                greaterThanOrEqualTo(4.5),
                reason: label,
              );
            }
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 2));
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }

    testWidgets(
      'Email error feedback keeps semantic contrast in ${entry.key} mode',
      (tester) async {
        await _pumpAuth(
          tester,
          platform: TargetPlatform.android,
          theme: entry.value,
          size: const Size(402, 874),
          topInset: 24,
          bottomInset: 24,
        );

        await tester.tap(find.text('Continue with Email'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Forgot password?'));
        await tester.pump();

        final colors = entry.value.extension<InteractionStateColors>()!;
        final error = find.byKey(const Key('auth-email-error'));
        final decoration =
            tester.widget<Container>(error).decoration! as BoxDecoration;
        final background = Color.alphaBlend(
          decoration.color!,
          entry.value.colorScheme.surface,
        );
        final border = decoration.border! as Border;
        final errorText = tester.widget<Text>(
          find.descendant(
            of: error,
            matching: find.text('Please enter your email address first'),
          ),
        );
        final errorIcon = tester.widget<Icon>(
          find.descendant(
            of: error,
            matching: find.byIcon(Icons.error_outline_rounded),
          ),
        );

        expect(errorText.style!.color, colors.informationErrorForeground);
        expect(errorIcon.color, colors.informationErrorForeground);
        expect(
          _contrast(errorText.style!.color!, background),
          greaterThanOrEqualTo(4.5),
        );
        expect(border.top.color, entry.value.colorScheme.error);
        expect(
          _contrast(border.top.color, entry.value.colorScheme.surface),
          greaterThanOrEqualTo(3),
        );
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('iOS keyboard-open email close stays below the system safe area',
      (tester) async {
    await _pumpAuth(
      tester,
      platform: TargetPlatform.iOS,
      theme: AppTheme.darkTheme(),
      size: const Size(375, 812),
      topInset: 62,
      bottomInset: 34,
      textScale: 1.35,
    );
    tester.view.viewPadding = const FakeViewPadding(top: 62, bottom: 34);
    addTearDown(tester.view.resetViewPadding);
    await tester.tap(find.text('Continue with Email'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextFormField).first);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Close email sign in'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('auth-email-close'))).top,
        greaterThanOrEqualTo(62));
    await tester.tap(find.byTooltip('Close email sign in'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-email-sheet')), findsNothing);
    expect(find.byKey(const Key('auth-actions-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('iOS feedback clears the brand and keeps legal copy reachable',
      (tester) async {
    await _pumpAuth(
      tester,
      platform: TargetPlatform.iOS,
      theme: AppTheme.lightTheme(),
      size: const Size(402, 874),
      topInset: 62,
      bottomInset: 34,
    );

    final brand = find.byKey(const Key('auth-brand-mark'));
    final initialBrandTop = tester.getRect(brand).top;
    AppMessageController.instance.show(
      'Success',
      'Signed out successfully',
    );
    await tester.pump();
    await tester.pump(DesignTokens.durationMedium);

    final feedback = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          widget.properties.label == 'Success. Signed out successfully',
    );
    expect(feedback, findsOneWidget);
    expect(
      tester.getRect(feedback).bottom + DesignTokens.spacingS,
      lessThanOrEqualTo(tester.getRect(brand).top),
    );
    expect(tester.getRect(brand).top, greaterThan(initialBrandTop));

    final legal = find.text(
      'By continuing, you agree to our Terms of Service and Privacy Policy',
    );
    await tester.ensureVisible(legal);
    await tester.pump();
    expect(legal.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}

Future<void> _pumpAuth(
  WidgetTester tester, {
  required TargetPlatform platform,
  required ThemeData theme,
  required Size size,
  required double topInset,
  required double bottomInset,
  double textScale = 1,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = FakeViewPadding(
    top: topInset,
    bottom: bottomInset,
  );
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetPadding);

  await tester.pumpWidget(
    GetMaterialApp(
      builder: (context, child) => AppMessageHost(
        child: child ?? const SizedBox.shrink(),
      ),
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
          textScaler: TextScaler.linear(textScale),
        ),
        child: const AuthScreen(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 250));
}

Finder _buttonFor(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (widget) => widget is ElevatedButton || widget is OutlinedButton,
      ),
    );

void _expectButtonBorderContrast(
  WidgetTester tester,
  Finder button,
  ThemeData theme,
) {
  final widget = tester.widget<ButtonStyleButton>(button);
  final side = widget.style?.side?.resolve(<WidgetState>{});
  expect(side, isNotNull);
  expect(
    _contrast(side!.color, theme.colorScheme.surface),
    greaterThanOrEqualTo(3),
  );
}

void _expectEmailInputBorders(
  WidgetTester tester, {
  required int expectedCount,
  required Color expectedColor,
  required Color surface,
}) {
  final decorators =
      tester.widgetList<InputDecorator>(find.byType(InputDecorator)).toList();
  expect(decorators, hasLength(expectedCount));

  for (final decorator in decorators) {
    final border = decorator.decoration.enabledBorder;
    expect(border, isA<OutlineInputBorder>());
    final side = (border! as OutlineInputBorder).borderSide;
    expect(side.color, expectedColor);
    expect(_contrast(side.color, surface), greaterThanOrEqualTo(3));
  }
}

double _contrast(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  final bright =
      firstLuminance > secondLuminance ? firstLuminance : secondLuminance;
  final dark =
      firstLuminance > secondLuminance ? secondLuminance : firstLuminance;
  return (bright + 0.05) / (dark + 0.05);
}

class _LayoutFirebaseController extends FirebaseController {
  @override
  // Layout tests intentionally skip provider platform initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}
