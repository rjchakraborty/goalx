import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_pulse_service.dart';

void main() {
  SavingsGoal goal({double target = 50000, double commitment = 6000}) =>
      SavingsGoal(
        title: 'Emergency fund',
        type: GoalType.emergency.name,
        targetAmount: target,
        targetDate: DateTime(2026, 12, 31),
        priority: Priority.high.name,
        uuid: 'goal-1',
        monthlyCommitment: commitment,
        pulseStartedAt: DateTime(2026, 7, 1),
      );

  AccountTransaction tx(double amount, DateTime date,
          {String type = 'credit'}) =>
      AccountTransaction(
        accountId: 1,
        accountUuid: 'account-1',
        amount: amount,
        date: date,
        type: type,
        goalUuid: 'goal-1',
      );

  test('uses verified current-month net activity', () {
    final pulse = GoalPulseService.calculate(
      goal: goal(),
      transactions: [
        tx(10000, DateTime(2026, 6, 20)),
        tx(2000, DateTime(2026, 7, 3)),
        tx(1500, DateTime(2026, 7, 5), type: 'debit'),
        tx(9000, DateTime(2026, 8, 1)),
      ],
      now: DateTime(2026, 7, 12),
    );

    expect(pulse.monthOpeningProgress, 10000);
    expect(pulse.monthTarget, 6000);
    expect(pulse.currentMonthActual, 500);
    expect(pulse.gap, 5500);
    expect(pulse.achieved, isFalse);
  });

  test('caps the final month target at remaining goal amount', () {
    final pulse = GoalPulseService.calculate(
      goal: goal(target: 12000),
      transactions: [tx(10000, DateTime(2026, 6, 20))],
      now: DateTime(2026, 7, 12),
    );

    expect(pulse.monthTarget, 2000);
  });

  test(
      'edits deletes and future entries are represented by current records only',
      () {
    final deleted = tx(5000, DateTime(2026, 7, 2))
      ..deletedAt = DateTime(2026, 7, 4);
    final pulse = GoalPulseService.calculate(
      goal: goal(),
      transactions: [
        deleted,
        tx(6000, DateTime(2026, 7, 8)),
        tx(1000, DateTime(2026, 7, 20))
      ],
      now: DateTime(2026, 7, 12),
    );

    expect(pulse.currentMonthActual, 6000);
    expect(pulse.gap, 0);
    expect(pulse.achieved, isTrue);
  });

  test('round trip keeps pulse fields', () {
    final original = goal();
    original.checkInDay = 5;
    original.pulsePaused = true;

    final restored = SavingsGoal.fromJson(original.toJson());
    expect(restored.monthlyCommitment, 6000);
    expect(restored.checkInDay, 5);
    expect(restored.pulseStartedAt, DateTime(2026, 7, 1));
    expect(restored.pulsePaused, isTrue);
    expect(restored.schemaVersion, 4);
    expect(restored.goalMode, GoalMode.oneTime.name);
    expect(restored.isRecurring, isFalse);
    expect(restored.recurrenceFrequency, isNull);
    expect(restored.recurrenceAnchorDate, isNull);
  });
}
