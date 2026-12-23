import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/chatbot_action_executor.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';

void main() {
  SavingsGoal depositGoal(String uuid) => SavingsGoal(uuid: uuid,
      title: 'QA goal', type: 'custom', targetAmount: 100,
      targetDate: DateTime(2027, 12, 31), priority: 'low');
  test('deposit accepts exact unique names without rewriting the proposal', () {
    final action = ChatbotAction(type: ChatbotActionType.addTransaction,
        payload: {'accountName': 'QA account', 'goalTitle': 'QA goal',
          'amount': 1, 'type': 'credit', 'date': '2026-10-25'});
    final before = action.toJson();
    ChatbotActionEntityResolver.requireCurrentTransactionTargets(
        actions: [action], transactions: [],
        accounts: [Account(uuid: 'account-1', name: 'QA account',
            accountType: 'bankSavings', currentBalance: 0)],
        goals: [depositGoal('goal-1')]);
    expect(action.toJson(), before);
  });

  test('deposit rejects opaque UUIDs, mismatched labels and ambiguous records', () {
    final account = Account(uuid: 'account-1', name: 'QA account',
        accountType: 'bankSavings', currentBalance: 0);
    final goal = depositGoal('goal-1');
    void check(Map<String, dynamic> extra, {List<Account>? accounts,
        List<SavingsGoal>? goals}) {
      final action = ChatbotAction(type: ChatbotActionType.addTransaction,
          payload: {'accountName': 'QA account', 'goalTitle': 'QA goal',
            'amount': 1, 'type': 'credit', 'date': '2026-10-25', ...extra});
      expect(() => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
          actions: [action], transactions: [], accounts: accounts ?? [account],
          goals: goals ?? [goal]), throwsStateError);
    }
    check({'goalUuid': 'sr_c09cd585-76b2-4c83-890d-a499e521af7d'});
    check({'accountUuid': 'sr_unknown'});
    check({'goalUuid': 'goal-1', 'goalTitle': 'Another goal'});
    check({'accountUuid': 'account-1', 'accountName': 'Another account'});
    check({'goalUuid': 1});
    check({}, goals: []);
    check({}, accounts: []);
    check({}, goals: [goal, depositGoal('goal-2')]);
    check({}, accounts: [account, Account(uuid: 'account-2', name: 'QA account',
        accountType: 'bankSavings', currentBalance: 0)]);
    goal.archived = true;
    check({});
    goal.archived = false;
    account.deletedAt = DateTime(2026, 10, 25);
    check({});
  });

  AccountTransaction transaction(
          {String uuid = 'transaction-1', DateTime? deletedAt}) =>
      AccountTransaction(
          uuid: uuid,
          accountId: 1,
          accountUuid: 'account-1',
          goalUuid: 'goal-1',
          amount: 2500,
          date: DateTime(2026, 10, 13),
          type: 'credit',
          deletedAt: deletedAt);
  ChatbotAction update(Object? uuid) => ChatbotAction(
      type: ChatbotActionType.updateTransaction,
      payload: {'transactionUuid': uuid, 'amount': 675});

  test(
      'real provider goal-title-as-transaction proposal is rejected before review',
      () {
    final records = [transaction()];
    for (final uuid in [
      null,
      '',
      1,
      'Sara Step-up QA 20261020',
      'goal-1',
      'unknown'
    ]) {
      expect(
          () => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
              actions: [update(uuid)], transactions: records),
          throwsStateError);
    }
    expect(records.single.amount, 2500);
  });

  test('transaction review requires exactly one nondeleted identity', () {
    for (final records in [
      <AccountTransaction>[],
      [transaction(), transaction()],
      [transaction(deletedAt: DateTime(2026, 10, 20))],
      [transaction(), transaction(deletedAt: DateTime(2026, 10, 20))],
    ]) {
      expect(
          () => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
              actions: [update('transaction-1')], transactions: records),
          throwsStateError);
    }
  });

  test(
      'valid transaction target survives without rewriting amounts or action type',
      () {
    final action = update('transaction-1');
    final record = transaction();
    final beforeAction = action.toJson();
    final beforeRecord = record.toJson();
    expect(
        () => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
            actions: [action], transactions: [record]),
        returnsNormally);
    expect(action.toJson(), beforeAction);
    expect(record.toJson(), beforeRecord);
  });

  test(
      'mixed proposal cannot hide an invalid transaction behind a valid target',
      () {
    expect(
        () => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
            actions: [update('transaction-1'), update('goal-1')],
            transactions: [transaction()]),
        throwsStateError);
    expect(
        () => ChatbotActionEntityResolver.requireCurrentTransactionTargets(
                actions: [
                  ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
                    'goalRef': 'sr_goal',
                    'patch': {'cycleTargetAmount': 675}
                  })
                ],
                transactions: []),
        returnsNormally);
  });

  test('rejects malformed transaction edits before controller or ledger access',
      () async {
    for (final payload in <Map<String, dynamic>>[
      {
        'transactionUuid': 'existing',
        'targetAmount': 1.25,
        'goalMode': 'oneTime',
        'recurrenceFrequency': 'monthly'
      },
      {'transactionUuid': 'existing'},
      {'transactionUuid': 'existing', 'amount': 1.25, 'targetAmount': 1.25},
      {'transactionUuid': 'existing', 'amount': double.infinity},
      {'transactionUuid': 'existing', 'note': 42},
    ]) {
      final result = await ChatbotActionExecutor().execute(ChatbotAction(
          type: ChatbotActionType.updateTransaction, payload: payload));
      expect(result.success, isFalse);
      expect(result.message, contains('incomplete or invalid'));
    }
  });
}
