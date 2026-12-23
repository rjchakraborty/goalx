import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/services/goal_forecast_service.dart';

void main() {
  group('GoalForecastService', () {
    test('derives balance-weighted yield from linked funding accounts cleanly',
        () {
      final fd = Account(
        uuid: 'acct-fd',
        name: 'FD 7%',
        accountType: AccountType.fixedDeposit.name,
        currentBalance: 100000,
        interestRate: 7.0,
      );
      final mf = Account(
        uuid: 'acct-mf',
        name: 'Index MF 12%',
        accountType: AccountType.mutualFund.name,
        currentBalance: 100000,
        averageReturn: 12.0,
      );
      final goal = SavingsGoal(
        uuid: 'goal-1',
        title: 'House Down Payment',
        type: GoalType.housing.name,
        targetAmount: 1000000,
        targetDate: DateTime(2031, 12, 10),
        priority: Priority.high.name,
        monthlyCommitment: 10000,
      );

      final txs = [
        AccountTransaction(
          accountId: 1,
          accountUuid: fd.uuid,
          accountName: fd.name,
          goalUuid: goal.uuid,
          amount: 50000,
          date: DateTime(2026, 10, 1),
          type: 'credit',
        ),
        AccountTransaction(
          accountId: 2,
          accountUuid: mf.uuid,
          accountName: mf.name,
          goalUuid: goal.uuid,
          amount: 150000,
          date: DateTime(2026, 11, 1),
          type: 'credit',
        ),
      ];

      final derived = GoalForecastService.deriveExpectedReturnPercent(
        goal: goal,
        accounts: [fd, mf],
        transactions: txs,
      );
      // (50k * 7% + 150k * 12%) / 200k = 10.75 -> 10.8%
      expect(derived.ratePercent, 10.8);
      expect(derived.sourceLabel, 'Weighted from linked accounts');
    });

    test(
        'matches SaraFinanceCalculators.calculateGoalGap 1:1 without mutating goal.currentAmount',
        () {
      final now = DateTime(2026, 12, 10);
      final targetDate = DateTime(2029, 12, 10); // ~36 months
      final goal = SavingsGoal(
        uuid: 'goal-2',
        title: 'Education Corpus',
        type: GoalType.education.name,
        targetAmount: 600000,
        targetDate: targetDate,
        priority: Priority.high.name,
        monthlyCommitment: 10000,
      )..currentAmount = 120000;

      final forecast = GoalForecastService.projectGoal(
        goal: goal,
        cashTruthSaved: 120000,
        accounts: const <Account>[],
        transactions: const <AccountTransaction>[],
        now: now,
        returnPercentOverride: 10.0,
        inflationPercentOverride: 6.0,
      );

      final directGap = SaraFinanceCalculators.calculateGoalGap(
        targetAmount: 600000,
        currentSaved: 120000,
        monthsRemaining: forecast.projectedMonthsToTarget,
        annualInflationPercent: 6.0,
        expectedAnnualReturnPercent: 10.0,
      );

      expect(
        forecast.inflationAdjustedTarget,
        directGap.inflationAdjustedTarget,
      );
      expect(forecast.requiredMonthlySaving, directGap.requiredMonthlySaving);
      expect(
        forecast.disclaimer,
        'Projection assumes 10.0% return & 6.0% inflation — not guaranteed',
      );
      expect(forecast.curvePoints.length, greaterThanOrEqualTo(6));
      expect(goal.currentAmount, 120000); // Cash-Truth immutable
    });
  });
}
