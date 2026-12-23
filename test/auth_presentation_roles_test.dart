import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/screens/auth_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

void main() {
  tearDown(Get.reset);

  for (final entry in <String, ThemeData>{
    'light': AppTheme.lightTheme(),
    'dark': AppTheme.darkTheme(),
  }.entries) {
    testWidgets(
      'Auth uses neutral canvas and readable supporting text in ${entry.key} mode',
      (tester) async {
        Get.testMode = true;
        Get.put<FirebaseController>(_PresentationFirebaseController());

        await tester.pumpWidget(
          GetMaterialApp(
            theme: entry.value,
            home: const AuthScreen(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(scaffold.backgroundColor, entry.value.scaffoldBackgroundColor);
        expect(
            scaffold.backgroundColor, isNot(entry.value.colorScheme.surface));

        for (final copy in <String>[
          'Set goals and achieve them.',
          'OR',
          'By continuing, you agree to our Terms of Service and Privacy Policy',
        ]) {
          final text = tester.widget<Text>(find.text(copy));
          expect(text.style?.color, entry.value.colorScheme.onSurfaceVariant);
          expect(text.style?.color, isNot(entry.value.colorScheme.secondary));
          expect(
            _contrast(
              text.style!.color!,
              entry.value.scaffoldBackgroundColor,
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  }
}

class _PresentationFirebaseController extends FirebaseController {
  @override
  // Presentation tests intentionally skip provider platform initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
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
