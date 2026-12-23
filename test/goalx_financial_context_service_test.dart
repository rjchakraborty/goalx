import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/services/goalx_financial_context_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';

void main() {
  test('local balance formats only explicit finite current facts and currency', () {
    final context = <String, dynamic>{'accounts': {'namedBalance': {
      'name': 'Wallet', 'recordedBalance': 1.25, 'matchCount': 1,
      'source': 'current_full_snapshot',
    }}};
    expect(GoalXFinancialContextService.localBalanceReply(context, currency: 'USD'),
        'Wallet has a recorded balance of USD 1.25.');
    for (final currency in [null, '', 'US', 'usd', '<script>']) {
      expect(GoalXFinancialContextService.localBalanceReply(context, currency: currency), isNull);
    }
    expect(GoalXFinancialContextService.localBalanceReply({}, currency: 'USD'), isNull);
    final fact = context['accounts']['namedBalance'] as Map;
    for (final invalid in [double.nan, double.infinity, '1.25']) {
      fact['recordedBalance'] = invalid;
      expect(GoalXFinancialContextService.localBalanceReply(context, currency: 'USD'), isNull);
    }
    fact['recordedBalance'] = -2;
    expect(GoalXFinancialContextService.localBalanceReply(context, currency: 'INR'),
        'Wallet has a recorded balance of INR -2.00.');
    fact['matchCount'] = 2;
    expect(GoalXFinancialContextService.localBalanceReply(context, currency: 'USD'), isNull);
  });
  test('named balance checks the full snapshot without disclosing private fields', () async {
    final accounts = List.generate(55, (i) => Account(name: 'Account $i',
        accountType: 'bankSavings', currentBalance: i.toDouble()));
    accounts.add(Account(name: 'Unique reserve', accountType: 'bankSavings',
        currentBalance: 12.3456, uuid: 'private-id', note: 'private note'));
    final service = GoalXFinancialContextService(loadAccounts: () async => accounts,
        loadGoals: () async => [], loadTransactions: () async => [],
        loadOccurrences: () async => []);
    final ordinary = await service.build();
    expect((ordinary['accounts'] as Map).containsKey('namedBalance'), isFalse);
    final result = await service.build(namedRecordQuery: 'Balance of "Unique reserve"?');
    expect(result['accounts']['namedBalance'], {
      'name': 'Unique reserve', 'recordedBalance': 12.3456,
      'matchCount': 1, 'source': 'current_full_snapshot',
    });
    expect(jsonEncode(result), isNot(contains('private-id')));
    expect(jsonEncode(result), isNot(contains('private note')));
    expect(accounts.last.currentBalance, 12.3456);
    for (final question in [
      'What is the recorded balance of my account named "Unique reserve"? Do not change any records.',
      'Show me the current balance of Unique reserve',
      "What is Unique reserve's balance?",
      'What is Unique reserve’s recorded balance?',
      'Show me my account named "Unique reserve" balance.',
      'Unique reserve balance',
      "What's Unique reserve current balance? Do not change any records.",
    ]) {
      expect((await service.build(namedRecordQuery: question))['accounts']['namedBalance'],
          result['accounts']['namedBalance']);
    }
    for (final query in [
      'Record a deposit of 1 into Unique reserve with note balance lookup.',
      'Rename Unique reserve to New reserve.',
      'What is the balance of Unique reserve? Then deposit 1.',
      'Show the transaction history of Unique reserve.',
      "What is Unique reserve's balance? Then deposit 1.",
      'Change Unique reserve balance to 20',
      'Show Unique reserve balance history',
      'What is Unique reserve balance yesterday?',
    ]) {
      expect(await service.build(namedRecordQuery: query), ordinary);
    }
  });

  test('ambiguous archived missing and partial names do not supply direct facts', () async {
    Future<Map> fact(List<Account> accounts, String query) async =>
        (await GoalXFinancialContextService(loadAccounts: () async => accounts,
          loadGoals: () async => [], loadTransactions: () async => [],
          loadOccurrences: () async => []).build(namedRecordQuery: query))['accounts'];
    Account account(String name, {bool archived = false, DateTime? deletedAt,
        double balance = 10}) => Account(name: name, accountType: 'bankSavings',
          currentBalance: balance, archived: archived, deletedAt: deletedAt);
    for (final accounts in [
      [account('Reserve'), account('reserve')],
      [account('Reserve'), account('Reserve', archived: true)],
      [account('Reserve', archived: true)],
      [account('Reserve', deletedAt: DateTime(2026))],
      [account('Reserve', balance: double.nan)],
      [account('Reserve fund')],
    ]) {
      for (final question in ['Balance of Reserve?', "What is Reserve's balance?"]) {
        expect((await fact(accounts, question)).containsKey('namedBalance'), isFalse);
      }
    }
    expect((await fact([account('Reserve')], 'Balance of Reserves?')).containsKey('namedBalance'), isFalse);
    expect((await fact([account('Reserve'), account('Holiday')],
        'Compare Reserve and Holiday')).containsKey('namedBalance'), isFalse);
  });

  test('builds read-only one-time and recurring context without private fields',
      () async {
    final asOf = DateTime(2026, 8, 1, 18, 30);
    final oneTime = SavingsGoal(
      uuid: 'goal-one-time-secret-id',
      title: 'Emergency fund',
      type: GoalType.emergency.name,
      targetAmount: 100000,
      targetDate: DateTime(2027, 1, 31),
      priority: Priority.high.name,
    );
    final obligation = SavingsGoal(
      uuid: 'goal-obligation-secret-id',
      title: 'Home loan EMI',
      type: GoalType.loanPrepayment.name,
      targetAmount: 0,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 32000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 6, 5),
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      fundingFrequency: FundingFrequency.monthly.name,
      created_at: DateTime(2026, 6, 1),
    );
    final contribution = SavingsGoal(
      uuid: 'goal-contribution-secret-id',
      title: 'Festival fund',
      type: GoalType.custom.name,
      targetAmount: 0,
      targetDate: null,
      priority: Priority.medium.name,
      goalMode: GoalMode.recurringContribution.name,
      cycleTargetAmount: 5000,
      overallTargetAmount: 100000,
      recurrenceFrequency: RecurrenceFrequency.monthly.name,
      recurrenceAnchorDate: DateTime(2026, 7, 31),
      recurrenceEndType: RecurrenceEndType.occurrenceCount.name,
      recurrenceCount: 20,
      fundingFrequency: FundingFrequency.weekly.name,
      carryForward: false,
      created_at: DateTime(2026, 7, 1),
    );
    final archivedGoal = SavingsGoal(
      uuid: 'archived-goal-secret-id',
      title: 'Archived secret goal',
      type: GoalType.custom.name,
      targetAmount: 1,
      targetDate: DateTime(2026, 9),
      priority: Priority.low.name,
      archived: true,
    );

    final juneWindow = GoalScheduleService.currentWindow(
      obligation,
      DateTime(2026, 6, 5),
    )!;
    final fulfilledJune = GoalScheduleService.occurrenceForWindow(
      obligation,
      juneWindow,
    )
      ..status = GoalOccurrenceStatus.fulfilled.name
      ..fulfilledAmount = 32000
      ..note = 'private occurrence note';

    final service = GoalXFinancialContextService(
      clock: () => asOf,
      loadAccounts: () async => <Account>[
        Account(
          uuid: 'account-salary-secret-id',
          name: '  Salary\n Account  ',
          accountType: AccountType.bankSavings.name,
          currentBalance: 100000,
          note: 'PAN 1234 must never leave this record',
        ),
        Account(
          uuid: 'account-fd-secret-id',
          name: 'Fixed deposit',
          accountType: AccountType.fixedDeposit.name,
          currentBalance: 50000,
          goalAvailability: GoalAvailability.availableFromDate.name,
          availableOn: DateTime(2026, 9, 1),
        ),
        Account(
          uuid: 'account-tracking-secret-id',
          name: 'Tracked portfolio',
          accountType: AccountType.mutualFund.name,
          currentBalance: 75000,
          goalAvailability: GoalAvailability.trackingOnly.name,
        ),
        Account(
          uuid: 'archived-account-secret-id',
          name: 'Archived account',
          accountType: AccountType.other.name,
          currentBalance: 999999,
          archived: true,
        ),
      ],
      loadGoals: () async => <SavingsGoal>[
        obligation,
        archivedGoal,
        oneTime,
        contribution,
      ],
      loadTransactions: () async => <AccountTransaction>[
        _transaction(
          uuid: 'transaction-credit-secret-id',
          goalUuid: oneTime.uuid,
          amount: 20000,
          type: TransactionType.credit,
          date: DateTime(2026, 7, 1),
          note: 'private transaction note',
        ),
        _transaction(
          uuid: 'transaction-debit-secret-id',
          goalUuid: oneTime.uuid,
          amount: 5000,
          type: TransactionType.debit,
          date: DateTime(2026, 7, 10),
        ),
        _transaction(
          uuid: 'transaction-emi-secret-id',
          goalUuid: obligation.uuid,
          amount: 50000,
          type: TransactionType.credit,
          date: DateTime(2026, 6, 1),
        ),
        _transaction(
          uuid: 'transaction-festival-secret-id',
          goalUuid: contribution.uuid,
          amount: 2000,
          type: TransactionType.credit,
          date: DateTime(2026, 8, 1, 12),
        ),
      ],
      loadOccurrences: () async => <GoalOccurrence>[fulfilledJune],
    );

    final context = await service.build();

    expect(context['asOfDate'], '2026-08-01');
    expect(
      context['recordingSemantics'],
      <String, dynamic>{
        'manualRecords': true,
        'bankConnected': false,
        'movesMoney': false,
        'balancesMayDifferFromRealAccounts': true,
        'newSavingsIncreaseAccountBalance': true,
        'goalProgressMayIncludeLegacyAllocations': false,
      },
    );

    final accountSummary = context['accounts'] as Map<String, dynamic>;
    expect(accountSummary['activeCount'], 3);
    expect(accountSummary['totalRecordedBalance'], 225000);
    expect(accountSummary['availableForGoalsNow'], 100000);
    expect(accountSummary['trackingOnlyBalance'], 75000);
    final accountItems = accountSummary['items'] as List<dynamic>;
    expect(
      accountItems.map((item) => (item as Map<String, dynamic>)['name']),
      <String>['Fixed deposit', 'Salary Account', 'Tracked portfolio'],
    );
    expect(
      (accountItems.first as Map<String, dynamic>)['availableOn'],
      '2026-09-01',
    );

    final goalSummary = context['goals'] as Map<String, dynamic>;
    expect(goalSummary['activeCount'], 3);
    expect(goalSummary['oneTimeCount'], 1);
    expect(goalSummary['recurringContributionCount'], 1);
    expect(goalSummary['recurringObligationCount'], 1);
    final goals = goalSummary['items'] as List<dynamic>;

    final oneTimeContext = _goalNamed(goals, 'Emergency fund');
    expect(oneTimeContext['savedAmount'], 15000);
    expect(oneTimeContext['targetAmount'], 100000);
    expect(oneTimeContext['targetDate'], '2027-01-31');
    expect(oneTimeContext['gap'], 85000);

    final contributionContext = _goalNamed(goals, 'Festival fund');
    expect(contributionContext['overallCorpusTarget'], 100000);
    expect(contributionContext['lifetimeNetRecorded'], 2000);
    expect(
      contributionContext['cadence'],
      containsPair('fundingFrequency', FundingFrequency.weekly.name),
    );
    expect(
      contributionContext['endPolicy'],
      <String, dynamic>{'type': 'occurrenceCount', 'occurrenceCount': 20},
    );
    expect(
      contributionContext['currentCycle'],
      containsPair('dueDate', '2026-07-31'),
    );
    expect(
      contributionContext['currentCycle'],
      containsPair('status', GoalOccurrenceStatus.overdue.name),
    );

    final obligationContext = _goalNamed(goals, 'Home loan EMI');
    expect(obligationContext['lifetimeNetRecorded'], 50000);
    expect(obligationContext['availableReserve'], 18000);
    expect(
      obligationContext['currentCycle'],
      containsPair('dueDate', '2026-07-05'),
    );
    expect(
      obligationContext['currentCycle'],
      containsPair('status', GoalOccurrenceStatus.overdue.name),
    );
    expect(
      obligationContext['currentCycle'],
      containsPair('recordedAmount', 18000),
    );
    expect(obligationContext['currentCycle'], containsPair('gap', 14000));

    final encoded = jsonEncode(context);
    expect(encoded, isNot(contains('private transaction note')));
    expect(encoded, isNot(contains('private occurrence note')));
    expect(encoded, isNot(contains('PAN 1234')));
    expect(encoded, isNot(contains('secret-id')));
    expect(encoded, isNot(contains('Archived secret goal')));
    expect(encoded, isNot(contains('Archived account')));
  });
}

AccountTransaction _transaction({
  required String uuid,
  required String goalUuid,
  required double amount,
  required TransactionType type,
  required DateTime date,
  String? note,
}) =>
    AccountTransaction(
      uuid: uuid,
      accountId: 1,
      accountUuid: 'account-relationship-secret-id',
      amount: amount,
      date: date,
      type: type.name,
      note: note,
      goalUuid: goalUuid,
    );

Map<String, dynamic> _goalNamed(List<dynamic> goals, String title) =>
    goals.cast<Map<String, dynamic>>().singleWhere(
          (goal) => goal['title'] == title,
        );
