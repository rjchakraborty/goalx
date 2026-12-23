import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/screens/auth_screen.dart';

void main() {
  setUp(() => Get.testMode = true);
  tearDown(Get.reset);

  Future<void> mount(WidgetTester tester, _Auth auth,
      {String destination = '/home'}) async {
    Get.put<FirebaseController>(auth);
    await tester.pumpWidget(GetMaterialApp(
      initialRoute: '/auth',
      getPages: [
        GetPage(name: '/auth', page: () => AuthScreen(destination: destination)),
        GetPage(name: '/sara',
            page: () => const Scaffold(body: Text('Ready Sara'))),
        GetPage(
            name: '/home',
            page: () => const Scaffold(body: Text('Ready home'))),
      ],
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('settled session navigates even without a provider result',
      (tester) async {
    final auth = _Auth();
    await mount(tester, auth);
    await tester.tap(find.text('Continue with Google'));
    await tester.pump();
    auth.firebaseUser.value = _User();
    await tester.pump();
    expect(find.text('Ready home'), findsNothing);
    auth.ownerReady = true;
    auth.firebaseUser.refresh();
    await tester.pump();
    expect(find.text('Ready home'), findsNothing,
        reason: 'The provider operation must settle even when data is ready');
    auth.settle();
    await tester.pumpAndSettle();
    expect(find.text('Ready home'), findsOneWidget);
    auth.result.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Ready home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelled provider with no session stays on sign-in',
      (tester) async {
    final auth = _Auth();
    await mount(tester, auth, destination: '/sara');
    await tester.tap(find.text('Continue with Google'));
    await tester.pump();
    auth.isAuthOperationInProgress.value = false;
    auth.result.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Ready home'), findsNothing);
    expect(find.text('Ready Sara'), findsNothing);
    auth.isAuthOperationInProgress.value = true;
    await tester.pump();
    auth.settle();
    await tester.pumpAndSettle();
    expect(find.text('Ready Sara'), findsOneWidget);
  });

  testWidgets('Sara intent waits for provider and owner settlement', (tester) async {
    final auth = _Auth();
    await mount(tester, auth, destination: '/sara');
    await tester.tap(find.text('Continue with Google'));
    await tester.pump();
    auth.firebaseUser.value = _User();
    await tester.pump();
    expect(find.text('Ready Sara'), findsNothing);
    auth.ownerReady = true;
    auth.firebaseUser.refresh();
    await tester.pump();
    expect(find.text('Ready Sara'), findsNothing);
    auth.settle();
    await tester.pumpAndSettle();
    expect(find.text('Ready Sara'), findsOneWidget);
    auth.result.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Ready Sara'), findsOneWidget);
    expect(tester.takeException(), isNull);
    // A later ordinary auth screen cannot reuse this launch's destination.
    Get.offAll(() => const AuthScreen());
    await tester.pumpAndSettle();
    expect(find.text('Ready home'), findsOneWidget);
    expect(find.text('Ready Sara'), findsNothing);
  });

  testWidgets('invalid auth return destination falls back to home', (tester) async {
    await mount(tester, _Auth()..settle(), destination: 'https://evil.example');
    expect(find.text('Ready home'), findsOneWidget);
    expect(find.text('Ready Sara'), findsNothing);
  });

  testWidgets('replacement auth screen recovers an already settled session',
      (tester) async {
    final auth = _Auth()..settle();
    await mount(tester, auth);
    expect(find.text('Ready home'), findsOneWidget);
  });

  testWidgets('settled email session waits for its sheet to finish',
      (tester) async {
    final auth = _Auth();
    await mount(tester, auth);
    await tester.tap(find.text('Continue with Email'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.bySemanticsIdentifier('auth-email-input'), 'person@example.com');
    await tester.enterText(
        find.bySemanticsIdentifier('auth-password-input'), 'ValidPassword1');
    await tester.tap(find.text('Sign In'));
    await tester.pump();
    auth.settle();
    await tester.pump();
    expect(find.byKey(const Key('auth-email-sheet')), findsOneWidget);
    expect(find.text('Ready home'), findsNothing);
    auth.result.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Ready home'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-email-sheet')), findsNothing);
    expect(find.text('Ready home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _Auth extends FirebaseController {
  final result = Completer<UserCredential?>();
  bool ownerReady = false;
  _Auth() {
    isInitialized.value = true;
  }
  @override
  // The UI regression controls native Auth and owner-settlement timing.
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
  @override
  bool get hasSettledSignedInUser =>
      ownerReady &&
      !isAuthOperationInProgress.value &&
      firebaseUser.value != null;
  void settle() {
    ownerReady = true;
    firebaseUser.value = _User();
    isAuthOperationInProgress.value = false;
  }

  @override
  Future<UserCredential?> signInWithGoogle() {
    isAuthOperationInProgress.value = true;
    return result.future;
  }

  @override
  Future<UserCredential?> signInWithEmailAndPassword(
      {required String email, required String password}) {
    isAuthOperationInProgress.value = true;
    return result.future;
  }
}

class _User extends Fake implements User {
  @override
  String get uid => 'signed-in-test-owner';
  @override
  bool get isAnonymous => false;
}
