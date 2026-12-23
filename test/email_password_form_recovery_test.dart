import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/widgets/auth/email_password_form.dart';

void main() {
  late _FormController controller;

  setUp(() {
    Get.testMode = true;
  });
  tearDown(Get.reset);

  Future<void> pumpForm(WidgetTester tester, {VoidCallback? onSuccess}) async {
    controller = _FormController();
    Get.put<FirebaseController>(controller);
    await tester.pumpWidget(GetMaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: EmailPasswordForm(onSuccess: onSuccess),
        ),
      ),
    ));
  }

  testWidgets('pending sign-in rejects duplicate keyboard submissions',
      (tester) async {
    var successes = 0;
    await pumpForm(tester, onSuccess: () => successes++);
    await tester.enterText(
        find.byType(TextFormField).first, ' person@example.com ');
    // Existing sign-in passwords are not subjected to the sign-up policy.
    await tester.enterText(find.byType(TextFormField).last, ' short ');
    final submit =
        tester.widget<TextField>(find.byType(TextField).last).onSubmitted!;
    submit(' short ');
    submit(' short ');
    await tester.pump();
    expect(controller.signIns, 1);
    expect(controller.email, 'person@example.com');
    expect(controller.password, ' short ');
    expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Sign Up'))
            .onPressed,
        isNull);
    expect(
        tester.widget<TextFormField>(find.byType(TextFormField).first).enabled,
        isFalse);
    controller.pending.complete(null);
    await tester.pumpAndSettle();
    expect(successes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dismissed form safely handles a late authentication failure',
      (tester) async {
    await pumpForm(tester);
    await tester.enterText(
        find.byType(TextFormField).first, 'person@example.com');
    await tester.enterText(find.byType(TextFormField).last, 'password');
    await tester.tap(find.text('Sign In'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    controller.pending.completeError(Exception('Unable to sign in.'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'password recovery remains visible and does not disclose accounts',
      (tester) async {
    await pumpForm(tester);
    await tester.enterText(
        find.byType(TextFormField).first, 'person@example.com');
    await tester.tap(find.text('Forgot password?'));
    await tester.pump();
    expect(find.text('Sending instructions…'), findsOneWidget);
    expect(controller.resets, 1);
    controller.resetPending.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-email-status')), findsOneWidget);
    expect(
        find.textContaining('If an account uses this email'), findsOneWidget);
    expect(find.text('Forgot password?'), findsOneWidget);
    await tester.tap(find.text('Sign Up'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-email-status')), findsNothing);
    expect(find.text('8+ characters with uppercase, lowercase and a number'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('sign-up IME next focuses confirmation on ${platform.name}',
        (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pumpForm(tester);
        await tester.tap(find.text('Sign Up'));
        await tester.pumpAndSettle();
        final password = find.byWidgetPredicate((widget) =>
            widget is TextField && widget.decoration?.labelText == 'Password');
        final confirmation = find.byWidgetPredicate((widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Confirm Password');
        await tester.tap(password);
        await tester.enterText(password, 'Qa123456');
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        var editable = tester.widget<EditableText>(find.descendant(
            of: confirmation, matching: find.byType(EditableText)));
        expect(editable.focusNode.hasFocus, isTrue);
        expect(tester.widget<TextField>(password).obscureText, isTrue);
        await tester.tap(find.widgetWithText(TextButton, 'Sign In'));
        await tester.pumpAndSettle();
        expect(confirmation, findsNothing);
        expect(tester.widget<TextField>(password).textInputAction,
            TextInputAction.done);
        await tester.tap(find.widgetWithText(TextButton, 'Sign Up'));
        await tester.pumpAndSettle();
        await tester.tap(password);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        editable = tester.widget<EditableText>(find.descendant(
            of: confirmation, matching: find.byType(EditableText)));
        expect(editable.focusNode.hasFocus, isTrue);
        expect(controller.signIns, 0);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}

class _FormController extends FirebaseController {
  final pending = Completer<UserCredential?>();
  final resetPending = Completer<void>();
  int signIns = 0;
  int resets = 0;
  String? email;
  String? password;

  @override
  // Component timing coverage does not initialize or claim real Firebase auth.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<UserCredential?> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) {
    signIns++;
    this.email = email;
    this.password = password;
    return pending.future;
  }

  @override
  Future<void> sendPasswordResetEmail(String email) {
    resets++;
    return resetPending.future;
  }
}
