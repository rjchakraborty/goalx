import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';

void main() {
  test('account backup keeps simplified goal-availability fields', () {
    final availableOn = DateTime.utc(2027, 4, 1);
    final account = Account(
      name: 'Emergency FD',
      accountType: AccountType.fixedDeposit.name,
      currentBalance: 50000,
      goalAvailability: GoalAvailability.availableFromDate.name,
      availableOn: availableOn,
      note: 'Available after maturity',
      schemeCode: 'legacy-scheme',
      interestRate: 8.0,
    );

    final json = account.toJson();
    final restored = Account.fromJson(json);

    expect(restored.goalAvailability, GoalAvailability.availableFromDate.name);
    expect(restored.availableOn, availableOn);
    expect(restored.note, 'Available after maturity');
    expect(json, isNot(contains('schemeCode')));
    expect(json, isNot(contains('interestRate')));
  });

  test('transaction tombstone survives backup round trip', () {
    final deletedAt = DateTime.utc(2026, 7, 12);
    final transaction = AccountTransaction(
      accountId: 1,
      accountUuid: 'account-1',
      amount: 1000,
      date: DateTime.utc(2026, 7, 1),
      type: TransactionType.credit.name,
      goalUuid: 'goal-1',
      deletedAt: deletedAt,
    );

    final restored = AccountTransaction.fromJson(transaction.toJson());
    expect(restored.deletedAt, deletedAt);
    expect(restored.schemaVersion, 4);
  });
}
