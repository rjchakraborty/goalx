import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/screens/auth_screen.dart';

void main() {
  testWidgets('email sign-in waits for the sheet to leave before home appears',
      (tester) async {
    Get.testMode = true;
    Get.put<FirebaseController>(_SuccessfulEmailFirebaseController());
    addTearDown(Get.reset);

    await tester.pumpWidget(
      GetMaterialApp(
        initialRoute: '/auth',
        getPages: <GetPage<void>>[
          GetPage<void>(name: '/auth', page: () => const AuthScreen()),
          GetPage<void>(
            name: '/home',
            page: () => const Scaffold(
              body: Text('Authenticated home'),
            ),
          ),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Continue with Email'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.bySemanticsIdentifier('auth-email-input'),
      'person@example.com',
    );
    await tester.enterText(
      find.bySemanticsIdentifier('auth-password-input'),
      'valid-password',
    );
    await tester.tap(find.text('Sign In'));

    await tester.pump();
    expect(find.byKey(const Key('auth-email-sheet')), findsOneWidget);
    expect(find.text('Authenticated home'), findsNothing);

    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Authenticated home'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.byKey(const Key('auth-email-sheet')), findsNothing);
    expect(find.text('Authenticated home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _SuccessfulEmailFirebaseController extends FirebaseController {
  @override
  // The transition test intentionally skips Firebase platform initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<UserCredential?> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async =>
      null;
}
