import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  setUp(() => Get.testMode = true);
  tearDown(() {
    AppMessageController.instance.reset();
    Get.reset();
  });

  for (final modal in ['none', 'dialog', 'sheet']) {
    testWidgets('invalidated session removes private routes, modal=$modal',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final focus = FocusNode();
      final draft = TextEditingController(text: 'Private draft 1.23');
      try {
        await tester.pumpWidget(GetMaterialApp(
          builder: (context, child) =>
              AppMessageHost(child: child ?? const SizedBox.shrink()),
          initialRoute: '/',
          getPages: [
            GetPage(
                name: '/',
                page: () => const Scaffold(body: Text('Private overview'))),
            GetPage(
              name: '/details',
              transition: Transition.noTransition,
              page: () => PopScope(
                canPop: false,
                child: Scaffold(
                  body: Column(children: [
                    const Text('Private account balance 1.23'),
                    TextField(focusNode: focus, controller: draft),
                  ]),
                ),
              ),
            ),
            GetPage(
                name: '/auth',
                transition: Transition.noTransition,
                transitionDuration: Duration.zero,
                page: () => const Scaffold(body: Text('Sign in again'))),
          ],
        ));
        await tester.pumpAndSettle();
        Get.toNamed<void>('/details');
        await tester.pumpAndSettle();
        await tester.tap(find.byType(TextField));
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        AppMessageController.instance.show(
            'Private account', 'Private feedback 1.23',
            duration: const Duration(minutes: 1));
        if (modal == 'dialog') {
          Get.dialog<void>(
              const AlertDialog(content: Text('Private account confirmation')));
        } else if (modal == 'sheet') {
          Get.bottomSheet<void>(const Material(
              child: Text('Private bottom sheet balance 1.23')));
        }
        await tester.pumpAndSettle();

        // Exercise the real presentation cleanup without initializing SDKs.
        // Real Auth event delivery and financial preservation need native QA.
        FirebaseController().closeInvalidatedSessionRoutes();
        await tester.pump();
        expect(find.text('Sign in again'), findsOneWidget);
        expect(find.textContaining('Private'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('.*Private.*')), findsNothing);
        expect(focus.hasFocus, isFalse);
        expect(tester.testTextInput.isVisible, isFalse);
        expect(AppMessageController.instance.current.value, isNull);
        await tester.pumpAndSettle();
        expect(Get.key.currentState!.canPop(), isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        focus.dispose();
        draft.dispose();
        semantics.dispose();
      }
    });
  }

  test('no navigator during startup is safe', () {
    expect(() => FirebaseController().closeInvalidatedSessionRoutes(),
        returnsNormally);
  });
}
