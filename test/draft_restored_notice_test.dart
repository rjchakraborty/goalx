import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/draft_restored_notice.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  tearDown(AppMessageController.instance.reset);

  testWidgets('shows one draft notice and dismisses only its owned notice',
      (tester) async {
    final controller = DraftRestoredNoticeController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => AppMessageHost(
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );

    expect(controller.show(onClear: () {}), isTrue);
    expect(controller.show(onClear: () {}), isFalse);
    await tester.pump();

    expect(find.text('Draft restored'), findsOneWidget);
    expect(
      find.text('Your unfinished form is ready to continue.'),
      findsOneWidget,
    );

    controller.dismiss();
    await tester.pumpAndSettle();

    expect(find.text('Draft restored'), findsNothing);
  });
}
