import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/screens/auth_screen.dart';
import 'package:goal_x/widgets/premium/premium_button.dart';

void main() {
  test('auth operation lock rejects an overlapping provider operation',
      () async {
    final lock = AuthOperationLock();
    final releaseFirst = Completer<void>();

    final first = lock.run(() async {
      await releaseFirst.future;
      return 'signed-in';
    });

    expect(lock.isLocked, isTrue);
    await expectLater(
      lock.run(() async => 'second-provider'),
      throwsA(isA<AuthOperationInProgressException>()),
    );

    releaseFirst.complete();
    expect(await first, 'signed-in');
    expect(lock.isLocked, isFalse);
  });

  test('auth operation lock releases after a failed operation', () async {
    final lock = AuthOperationLock();

    await expectLater(
      lock.run<void>(() async => throw StateError('provider failed')),
      throwsStateError,
    );

    expect(lock.isLocked, isFalse);
    expect(await lock.run(() async => 'retry succeeded'), 'retry succeeded');
  });

  testWidgets('auth screen disables every provider during one operation',
      (tester) async {
    Get.testMode = true;
    final controller = _FakeFirebaseController();
    Get.put<FirebaseController>(controller);

    await tester.pumpWidget(const GetMaterialApp(home: AuthScreen()));
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Continue with Google'));
    await tester.pump();

    expect(controller.googleCalls, 1);
    expect(
      tester
          .widget<PremiumButton>(
            find.widgetWithText(PremiumButton, 'Continue with Email'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<PremiumButton>(
            find.widgetWithText(PremiumButton, 'Continue as Guest'),
          )
          .onPressed,
      isNull,
    );

    controller.googleGate.complete();
    await tester.pump();
    expect(controller.isAuthOperationInProgress.value, isFalse);

    Get.reset();
  });

  testWidgets('disabled Apple action stays legible in light mode',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    Get.testMode = true;
    final controller = _FakeFirebaseController();
    controller.isAuthOperationInProgress.value = true;
    Get.put<FirebaseController>(controller);
    addTearDown(Get.reset);

    await tester.pumpWidget(const GetMaterialApp(home: AuthScreen()));
    await tester.pump(const Duration(milliseconds: 250));

    final apple = tester.widget<ElevatedButton>(
      find.descendant(
        of: find.widgetWithText(PremiumButton, 'Continue with Apple'),
        matching: find.byType(ElevatedButton),
      ),
    );
    final disabledStates = <WidgetState>{WidgetState.disabled};
    final foreground = apple.style?.foregroundColor?.resolve(disabledStates);
    final background = apple.style?.backgroundColor?.resolve(disabledStates);
    expect(foreground, isNotNull);
    expect(background, isNotNull);
    expect(_contrast(foreground!, background!), greaterThanOrEqualTo(4.5));

    debugDefaultTargetPlatformOverride = null;
    Get.reset();
  });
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

class _FakeFirebaseController extends FirebaseController {
  final Completer<void> googleGate = Completer<void>();
  int googleCalls = 0;

  @override
  // Test fake intentionally skips Google platform initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<UserCredential?> signInWithGoogle() async {
    googleCalls++;
    isAuthOperationInProgress.value = true;
    isGoogleSignInLoading.value = true;
    try {
      await googleGate.future;
      return null;
    } finally {
      isGoogleSignInLoading.value = false;
      isAuthOperationInProgress.value = false;
    }
  }
}
