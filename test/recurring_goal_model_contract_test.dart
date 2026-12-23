import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';

void main() {
  test('legacy one-time goal JSON receives safe recurrence defaults', () {
    final restored = SavingsGoal.fromJson({
      'uuid': 'legacy-goal',
      'title': 'Emergency fund',
      'type': GoalType.emergency.name,
      'targetAmount': 500000,
      'targetDate': '2027-07-20T00:00:00.000',
      'priority': Priority.high.name,
      'schemaVersion': 3,
      'created_at': '2026-07-20T00:00:00.000',
      'updated_at': '2026-07-20T00:00:00.000',
    });

    expect(restored.schemaVersion, 3);
    expect(restored.goalMode, GoalMode.oneTime.name);
    expect(restored.isRecurring, isFalse);
    expect(restored.cycleTargetAmount, isNull);
    expect(restored.overallTargetAmount, isNull);
    expect(restored.recurrenceFrequency, isNull);
    expect(restored.recurrenceInterval, 1);
    expect(restored.recurrenceAnchorDate, isNull);
    expect(restored.recurrenceEndType, isNull);
    expect(restored.recurrenceEndDate, isNull);
    expect(restored.recurrenceCount, isNull);
    expect(restored.fundingFrequency, FundingFrequency.manual.name);
    expect(restored.carryForward, isTrue);
    expect(restored.remindersMuted, isFalse);
    expect(restored.scheduleVersion, 1);
  });

  test('recurring goal JSON round trip keeps the complete v4 contract', () {
    final original = SavingsGoal(
      uuid: 'recurring-goal',
      title: 'Child education SIP',
      type: GoalType.investment.name,
      targetAmount: 1000000,
      targetDate: null,
      priority: Priority.high.name,
      schemaVersion: 4,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      overallTargetAmount: 1000000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceInterval: 2,
      recurrenceAnchorDate: DateTime.utc(2026, 8, 5),
      recurrenceEndType: RecurrenceEndType.endDate.name,
      recurrenceEndDate: DateTime.utc(2036, 8, 5),
      recurrenceCount: null,
      fundingFrequency: FundingFrequency.weekly.name,
      carryForward: false,
      remindersMuted: true,
      scheduleVersion: 3,
      created_at: DateTime.utc(2026, 7, 20),
      updated_at: DateTime.utc(2026, 7, 21),
    );

    final json = original.toJson();
    final restored = SavingsGoal.fromJson(json);

    expect(json['targetDate'], isNull);
    expect(restored.schemaVersion, 4);
    expect(restored.goalMode, GoalMode.recurringContribution.name);
    expect(restored.isRecurringContribution, isTrue);
    expect(restored.cycleTargetAmount, 5000);
    expect(restored.overallTargetAmount, 1000000);
    expect(restored.recurrenceFrequency, RecurrenceFrequency.monthly.name);
    expect(restored.recurrenceInterval, 2);
    expect(restored.recurrenceAnchorDate, DateTime.utc(2026, 8, 5));
    expect(restored.recurrenceEndType, RecurrenceEndType.endDate.name);
    expect(restored.recurrenceEndDate, DateTime.utc(2036, 8, 5));
    expect(restored.recurrenceCount, isNull);
    expect(restored.fundingFrequency, FundingFrequency.weekly.name);
    expect(restored.carryForward, isFalse);
    expect(restored.remindersMuted, isTrue);
    expect(restored.scheduleVersion, 3);
  });

  test('transaction occurrence key survives backup JSON round trip', () {
    final original = AccountTransaction(
      id: 19,
      uuid: 'transaction-1',
      accountId: 4,
      accountUuid: 'account-1',
      accountName: 'Salary account',
      amount: 12000,
      date: DateTime.utc(2026, 8, 1),
      type: TransactionType.credit.name,
      note: 'August EMI reserve',
      goalOccurrenceKey: 'occurrence-2026-08',
      goalUuid: 'goal-1',
      schemaVersion: 3,
      created_at: DateTime.utc(2026, 8, 1),
      updated_at: DateTime.utc(2026, 8, 2),
    );

    final restored = AccountTransaction.fromJson(original.toJson());

    expect(restored.id, 0);
    expect(restored.uuid, 'transaction-1');
    expect(restored.goalUuid, 'goal-1');
    expect(restored.goalOccurrenceKey, 'occurrence-2026-08');
    expect(restored.schemaVersion, 3);
  });
}
