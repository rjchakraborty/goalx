import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/bills_radar_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';

void main() {
  group('BillsRadarService', () {
    test(
        'builds 12 calendar months, classifies Ready/OnTrack/Gap, and captures overdue cycle + FD maturities',
        () {
      final now = DateTime(2026, 12, 10);

      // 1. Funded near-term obligation (Ready)
      final insuranceGoal = SavingsGoal(
        uuid: 'goal-ins',
        title: 'Health Insurance',
        type: GoalType.insurance.name,
        targetAmount: 0,
        targetDate: null,
        priority: Priority.high.name,
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 24000,
        recurrenceFrequency: RecurrenceFrequency.yearly.name,
        recurrenceAnchorDate: DateTime(2027, 1, 5),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
      );
      final insWindow = GoalScheduleService.currentWindow(insuranceGoal, now)!;

      // 2. Underfunded near-term obligation (Gap, due within 45d)
      final carGoal = SavingsGoal(
        uuid: 'goal-car',
        title: 'Car Service',
        type: GoalType.custom.name,
        targetAmount: 0,
        targetDate: null,
        priority: Priority.medium.name,
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 15000,
        recurrenceFrequency: RecurrenceFrequency.yearly.name,
        recurrenceAnchorDate: DateTime(2027, 1, 15),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
      );

      // 3. Future obligation far enough ahead (On Track)
      final taxGoal = SavingsGoal(
        uuid: 'goal-tax',
        title: 'Property Tax',
        type: GoalType.housing.name,
        targetAmount: 0,
        targetDate: null,
        priority: Priority.medium.name,
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 18000,
        recurrenceFrequency: RecurrenceFrequency.yearly.name,
        recurrenceAnchorDate: DateTime(2027, 8, 20),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
      );

      // 4. Overdue obligation (single unfulfilled occurrence due last month)
      final overdueGoal = SavingsGoal(
        uuid: 'goal-overdue',
        title: 'Club Renewal',
        type: GoalType.custom.name,
        targetAmount: 0,
        targetDate: null,
        priority: Priority.high.name,
        goalMode: GoalMode.recurringObligation.name,
        cycleTargetAmount: 5000,
        recurrenceFrequency: RecurrenceFrequency.yearly.name,
        recurrenceAnchorDate: DateTime(2026, 11, 20),
        recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
        recurrenceCount: 1,
      );

      // 5. Optional recurring contribution habit + maturing FD account
      final habitGoal = SavingsGoal(
        uuid: 'goal-sip',
        title: 'Index SIP',
        type: GoalType.investment.name,
        targetAmount: 0,
        targetDate: null,
        priority: Priority.medium.name,
        goalMode: GoalMode.recurringContribution.name,
        cycleTargetAmount: 10000,
        recurrenceFrequency: RecurrenceFrequency.monthly.name,
        recurrenceAnchorDate: DateTime(2026, 12, 15),
        recurrenceEndType: RecurrenceEndType.ongoing.name,
      );

      final fdAccount = Account(
        uuid: 'acct-fd',
        name: 'ICICI FD',
        accountType: AccountType.fixedDeposit.name,
        currentBalance: 120000,
        maturityDate: DateTime(2027, 4, 12),
      );

      final tx = AccountTransaction(
        accountId: 1,
        accountUuid: fdAccount.uuid,
        accountName: fdAccount.name,
        goalUuid: insuranceGoal.uuid,
        goalOccurrenceKey: insWindow.occurrenceUuid,
        amount: 24000,
        date: now,
        type: 'credit',
      );

      final radarDefault = BillsRadarService.build12MonthRadar(
        goals: [insuranceGoal, carGoal, taxGoal, overdueGoal, habitGoal],
        accounts: [fdAccount],
        transactions: [tx],
        occurrences: const <GoalOccurrence>[],
        now: now,
      );

      expect(radarDefault.months.length, 12);
      expect(radarDefault.months.first.year, 2026);
      expect(radarDefault.months.first.month, 12);

      // Month 0 holds overdue bill (5000) + next upcoming cycle of overdueGoal doesn't duplicate past end.
      expect(
        radarDefault.months[0].entries
            .any((e) => e.goal?.uuid == 'goal-overdue' && e.isOverdue),
        isTrue,
      );

      // Month 1 (Jan 2027) holds Ready insurance + Gap car service
      final janEntries = radarDefault.months[1].entries;
      expect(
        janEntries
            .firstWhere((e) => e.goal?.uuid == 'goal-ins')
            .status,
        BillFundingStatus.ready,
      );
      expect(
        janEntries
            .firstWhere((e) => e.goal?.uuid == 'goal-car')
            .status,
        BillFundingStatus.gap,
      );

      // August 2027 (index 8) holds On Track property tax
      final augEntries = radarDefault.months[8].entries;
      expect(
        augEntries
            .firstWhere((e) => e.goal?.uuid == 'goal-tax')
            .status,
        BillFundingStatus.onTrack,
      );

      // By default habits and FD maturities are excluded
      expect(
        radarDefault.months.expand((m) => m.entries).any(
            (e) => e.kind == RadarEntryKind.accountMaturity),
        isFalse,
      );
      expect(
        radarDefault.months.expand((m) => m.entries).any(
            (e) => e.kind == RadarEntryKind.recurringHabit),
        isFalse,
      );

      // Overlaying maturities + habits includes both in correct months
      final radarFull = BillsRadarService.build12MonthRadar(
        goals: [insuranceGoal, carGoal, taxGoal, overdueGoal, habitGoal],
        accounts: [fdAccount],
        transactions: [tx],
        occurrences: const <GoalOccurrence>[],
        now: now,
        includeMaturities: true,
        includeRecurringHabits: true,
      );
      expect(
        radarFull.months[4].entries.any((e) =>
            e.kind == RadarEntryKind.accountMaturity &&
            e.expectedAmount == 120000),
        isTrue,
      );
      expect(
        radarFull.months[0].entries
            .any((e) => e.kind == RadarEntryKind.recurringHabit),
        isTrue,
      );
    });
  });
}
