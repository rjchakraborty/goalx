import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/widgets/goal_plan_summary.dart';

void main() {
  testWidgets('preview separates near-due catch-up from steady monthly pace',
      (tester) async {
    final goal = _obligation(
      anchor: DateTime(2026, 7, 25),
      recurrence: RecurrenceFrequency.yearly,
      funding: FundingFrequency.monthly,
      target: 12000,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GoalPlanSummary(
            goal: goal,
            currencySymbol: '₹',
            asOf: DateTime(2026, 7, 20),
          ),
        ),
      ),
    );

    expect(
      find.text(
        'First-cycle catch-up: set aside ₹12,000 now for the cycle due 25 Jul 2026.',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Steady state: set aside ₹1,000 per month, based on at least 12 set-asides per cycle.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('preview names variable weekly targets before monthly funding',
      (tester) async {
    final goal = _obligation(
      anchor: DateTime(2026, 7, 27),
      recurrence: RecurrenceFrequency.weekly,
      funding: FundingFrequency.monthly,
      target: 8000,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GoalPlanSummary(
            goal: goal,
            currencySymbol: '₹',
            asOf: DateTime(2026, 7, 20),
          ),
        ),
      ),
    );

    expect(
      find.text(
        'Steady state: up to 5 weekly targets (₹40,000) can fall before the next monthly set-aside.',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Use the exact ₹8,000 for each due cycle; a fixed monthly division is not reliable.',
      ),
      findsOneWidget,
    );
  });
}

SavingsGoal _obligation({
  required DateTime anchor,
  required RecurrenceFrequency recurrence,
  required FundingFrequency funding,
  required double target,
}) =>
    SavingsGoal(
      title: 'Obligation',
      type: GoalType.custom.name,
      targetAmount: target,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: target,
      recurrenceFrequency: recurrence.name,
      recurrenceAnchorDate: anchor,
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      fundingFrequency: funding.name,
      created_at: DateTime(2026, 7, 20),
    );
