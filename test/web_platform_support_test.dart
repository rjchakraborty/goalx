import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/modules/ai_chatbot/screens/plan_html_view.dart';
import 'package:goal_x/screens/auth_screen.dart';

void main() {
  tearDown(Get.reset);

  testWidgets(
    'web authentication exposes every configured provider',
    (tester) async {
      Get.put<FirebaseController>(FirebaseController());

      await tester.pumpWidget(
        const GetMaterialApp(home: AuthScreen()),
      );
      await tester.pump();

      expect(find.text('Continue with Google'), findsOneWidget);
      expect(find.text('Continue with Apple'), findsOneWidget);
      expect(find.text('Continue with Email'), findsOneWidget);
      expect(find.text('Continue as Guest'), findsOneWidget);
    },
    skip: !kIsWeb,
  );

  testWidgets(
    'web plan renderer mounts a browser HTML view',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlanHtmlView(
              htmlContent:
                  '<!doctype html><html><body>Plan ready</body></html>',
              onLoaded: () {},
              onError: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(HtmlElementView), findsOneWidget);
    },
    skip: !kIsWeb,
  );
}
