import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/widgets/compact_amount_feedback.dart';

void main() {
  testWidgets('rapid amount edits and dismissal keep transition keys unique',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CompactAmountFeedback(controller: controller)),
    ));

    // Empty states can recur before their outgoing fade has finished, just as
    // erase/replace input does while a real device keyboard is open.
    for (final text in ['1', '', '2', '', '3']) {
      controller.text = text;
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpAndSettle();
    expect(find.text('Three'), findsOneWidget);
    expect(find.text('One'), findsNothing);
    controller.clear();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows the interpreted shorthand amount in words',
      (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompactAmountFeedback(controller: controller),
        ),
      ),
    );

    controller.text = '45K';
    await tester.pumpAndSettle();

    expect(find.text('Forty Five Thousand'), findsOneWidget);
    expect(find.text('Try 45k, 1.2 L, or 1.2 cr'), findsOneWidget);

    controller.text = '2499.75';
    await tester.pumpAndSettle();
    expect(
      find.text('Two Thousand Four Hundred and Ninety Nine Point Seven Five'),
      findsOneWidget,
    );

    controller.text = 'not an amount';
    await tester.pumpAndSettle();
    expect(find.text('Forty Five Thousand'), findsNothing);
  });
}
