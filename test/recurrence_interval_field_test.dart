import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/widgets/recurrence_interval_field.dart';

void main() {
  testWidgets('interval field keeps value, unit, and controls together',
      (tester) async {
    final controller = TextEditingController(text: '1');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Form(
            child: RecurrenceIntervalField(
              controller: controller,
              frequency: RecurrenceFrequency.monthly,
              semanticsIdentifier: 'test-interval',
              fieldKey: const ValueKey('test-interval-field'),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Repeat every'), findsOneWidget);
    expect(find.text('month'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('test-interval-decrease')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('test-interval-increase')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('test-interval-increase')));
    await tester.pump();

    expect(controller.text, '2');
    expect(find.text('months'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('test-interval-decrease')));
    await tester.pump();

    expect(controller.text, '1');
    expect(find.text('month'), findsOneWidget);
  });

  testWidgets('interval field supports direct entry and validates its bounds',
      (tester) async {
    final controller = TextEditingController(text: '1');
    final formKey = GlobalKey<FormState>();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Form(
            key: formKey,
            child: RecurrenceIntervalField(
              controller: controller,
              frequency: RecurrenceFrequency.weekly,
              semanticsIdentifier: 'test-weekly-interval',
              fieldKey: const ValueKey('test-weekly-interval-field'),
            ),
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('test-weekly-interval-field')),
      '12',
    );
    await tester.pump();

    expect(find.text('weeks'), findsOneWidget);
    expect(formKey.currentState!.validate(), isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('test-weekly-interval-field')),
      '0',
    );
    expect(formKey.currentState!.validate(), isFalse);
  });
}
