import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/services/financial_sync_operation.dart';

void main() {
  final account = Account(
      uuid: 'account',
      name: 'Cash',
      accountType: 'bankSavings',
      currentBalance: 2100.25,
      created_at: DateTime.utc(2026),
      updated_at: DateTime.utc(2026));
  Map<String, dynamic> credit(String id, double amount) => AccountTransaction(
          uuid: id,
          accountId: 0,
          accountUuid: account.uuid,
          goalUuid: 'goal',
          amount: amount,
          type: 'credit',
          date: DateTime.utc(2026),
          created_at: DateTime.utc(2026),
          updated_at: DateTime.utc(2026))
      .toJson();
  Map<String, dynamic> operation(String id, double amount,
          {Map<String, dynamic>? before, Map<String, dynamic>? after}) =>
      FinancialSyncOperation.fromJournal({
        'operationId': id,
        'userId': 'owner',
        'accountUuid': account.uuid,
        'beforeAccount': account.toJson(),
        'afterAccount': {
          ...account.toJson(),
          'currentBalance': 2100.25 + amount
        },
        'beforeTransaction': before,
        'afterTransaction': after ?? credit(id, amount),
      });

  test(
      'independent offline credits merge with remote balance, never snapshot LWW',
      () {
    final first = FinancialSyncOperation.resolve(operation('online', 3),
        ownerUid: 'owner',
        remoteAccount: account.toJson(),
        remoteTransaction: null);
    final second = FinancialSyncOperation.resolve(operation('offline', 2),
        ownerUid: 'owner',
        remoteAccount: first.account,
        remoteTransaction: null);
    expect(second.account['currentBalance'], 2105.25);
    expect(second.event['previousBalance'], 2103.25);
    expect(second.event['newBalance'], 2105.25);
  });

  test(
      'same operation retry returns no second effect; changed intent is rejected',
      () {
    final intent = operation('one', 2);
    final first = FinancialSyncOperation.resolve(intent,
        ownerUid: 'owner',
        remoteAccount: account.toJson(),
        remoteTransaction: null);
    expect(
        FinancialSyncOperation.resolve(intent,
                ownerUid: 'owner',
                remoteAccount: first.account,
                remoteTransaction: first.transaction,
                existingEvent: first.event)
            .alreadyApplied,
        isTrue);
    expect(
        () => FinancialSyncOperation.resolve(operation('one', 4),
            ownerUid: 'owner',
            remoteAccount: first.account,
            remoteTransaction: first.transaction,
            existingEvent: first.event),
        throwsStateError);
  });

  test('old receipt cannot acknowledge an intent against a replaced account',
      () {
    final intent = operation('old-receipt', 2);
    final first = FinancialSyncOperation.resolve(intent,
        ownerUid: 'owner',
        remoteAccount: account.toJson(),
        remoteTransaction: null);
    expect(
        () => FinancialSyncOperation.resolve(intent,
            ownerUid: 'owner',
            remoteAccount: {
              ...first.account,
              'syncGeneration': 'restored-generation'
            },
            remoteTransaction: first.transaction,
            existingEvent: first.event),
        throwsA(isA<FinancialSyncRevisionConflict>()));
  });

  test(
      'edit/delete use stored legacy sign and exact prior transaction revision',
      () {
    final before = {...credit('legacy', 10), 'schemaVersion': 3};
    final after = {...before, 'amount': 15.0};
    final edit = operation('edit', -5, before: before, after: after);
    final result = FinancialSyncOperation.resolve(edit,
        ownerUid: 'owner',
        remoteAccount: account.toJson(),
        remoteTransaction: before);
    expect(result.account['currentBalance'], 2095.25);
    final deletion = operation('delete', 10, before: before, after: {
      ...before,
      'deletedAt': DateTime.utc(2026, 2).toIso8601String()
    });
    expect(
        FinancialSyncOperation.resolve(deletion,
                ownerUid: 'owner',
                remoteAccount: account.toJson(),
                remoteTransaction: before)
            .account['currentBalance'],
        2110.25);
    expect(
        () => FinancialSyncOperation.resolve(edit,
            ownerUid: 'owner',
            remoteAccount: account.toJson(),
            remoteTransaction: {...before, 'amount': 12}),
        throwsStateError);
  });

  test(
      'legacy omitted defaults and integral Firestore amounts preserve revisions',
      () {
    final expected = {...credit('legacy-default', 10), 'schemaVersion': 1};
    final remote = {...expected, 'amount': 10}
      ..remove('schemaVersion')
      ..remove('note')
      ..remove('goalOccurrenceKey')
      ..remove('accountName');
    final edit = operation('legacy-edit', -5,
        before: expected, after: {...expected, 'amount': 15.0});
    expect(
        FinancialSyncOperation.resolve(edit,
                ownerUid: 'owner',
                remoteAccount: account.toJson(),
                remoteTransaction: remote)
            .account['currentBalance'],
        2095.25);
    expect(
        FinancialSyncOperation.same({'currentBalance': 1000, 'uuid': 'a'},
            {'currentBalance': 1000.0, 'uuid': 'a'}),
        isTrue);
  });

  test('durable bootstrap validates owner and freezes the initial ledger', () {
    final receipt = {
      'entity': FinancialSyncOperation.bootstrapEntity,
      'version': 1,
      'operationId': 'initial',
      'userId': 'owner',
      'uuid': account.uuid,
      'account': account.toJson(),
      'transactions': [credit('historical', 100.25)]
    };
    FinancialSyncOperation.validateBootstrap(receipt, 'owner');
    expect(() => FinancialSyncOperation.validateBootstrap(receipt, 'other'),
        throwsStateError);
    expect(
        () => FinancialSyncOperation.resolve(operation('new', 2),
            ownerUid: 'owner',
            remoteAccount: {
              ...account.toJson(),
              'ledgerBootstrapPending': true
            },
            remoteTransaction: null),
        throwsStateError);
  });

  test(
      'owner, generation, negative balance and inconsistent journal fail closed',
      () {
    final intent = operation('credit', 2);
    expect(
        () => FinancialSyncOperation.resolve(intent,
            ownerUid: 'other',
            remoteAccount: account.toJson(),
            remoteTransaction: null),
        throwsStateError);
    expect(
        () => FinancialSyncOperation.resolve(intent,
            ownerUid: 'owner',
            remoteAccount: {...account.toJson(), 'syncGeneration': 'restored'},
            remoteTransaction: null),
        throwsStateError);
    expect(
        () => FinancialSyncOperation.resolve({
              ...intent,
              'accountAfter': {...account.toJson(), 'currentBalance': 123}
            },
                ownerUid: 'owner',
                remoteAccount: account.toJson(),
                remoteTransaction: null),
        throwsStateError);
    final debit = operation('debit', -2200,
        after: {...credit('debit', 2200), 'transactionType': 'debit'});
    expect(
        () => FinancialSyncOperation.resolve(debit,
            ownerUid: 'owner',
            remoteAccount: account.toJson(),
            remoteTransaction: null),
        throwsStateError);
  });
}
