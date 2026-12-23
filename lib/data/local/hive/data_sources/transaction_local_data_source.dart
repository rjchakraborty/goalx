import 'package:hive/hive.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';

class TransactionLocalDataSource {
  TransactionLocalDataSource(this._box);

  final Box<AccountTransaction> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureLegacyRecordsRepaired() {
    return _repairFuture ??= repairUuidEntities<AccountTransaction>(
      box: _box,
      uuidOf: (transaction) => transaction.uuid,
      idOf: (transaction) => transaction.id,
      setId: (transaction, id) => transaction.id = id,
      updatedAtOf: (transaction) => transaction.updated_at,
    );
  }

  Future<List<AccountTransaction>> fetchAll() async {
    await _ensureLegacyRecordsRepaired();
    final transactions = _box.values
        .where((transaction) => transaction.deletedAt == null)
        .toList();
    transactions.sort((a, b) => b.date.compareTo(a.date));
    return transactions;
  }

  Future<int> upsert(AccountTransaction transaction,
      {bool bumpTimestamp = true}) async {
    await _ensureLegacyRecordsRepaired();
    if (bumpTimestamp) {
      transaction.touch();
    }
    return upsertUuidEntity<AccountTransaction>(
      box: _box,
      entity: transaction,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
  }

  Future<AccountTransaction?> getByUuid(String uuid) async {
    await _ensureLegacyRecordsRepaired();
    try {
      return _box.values.firstWhere((tx) => tx.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  Future<List<AccountTransaction>> fetchByAccountId(int accountId) async {
    await _ensureLegacyRecordsRepaired();
    final transactions = _box.values
        .where((tx) => tx.deletedAt == null && tx.accountId == accountId)
        .toList();
    transactions.sort((a, b) => b.date.compareTo(a.date));
    return transactions;
  }

  Future<List<AccountTransaction>> fetchByAccountUuid(
      String accountUuid) async {
    await _ensureLegacyRecordsRepaired();
    final transactions = _box.values
        .where((tx) => tx.deletedAt == null && tx.accountUuid == accountUuid)
        .toList();
    transactions.sort((a, b) => b.date.compareTo(a.date));
    return transactions;
  }

  Future<List<AccountTransaction>> fetchByGoalUuid(String goalUuid) async {
    await _ensureLegacyRecordsRepaired();
    final transactions = _box.values
        .where((tx) => tx.deletedAt == null && tx.goalUuid == goalUuid)
        .toList();
    transactions.sort((a, b) => b.date.compareTo(a.date));
    return transactions;
  }

  Future<void> clear() async {
    await _box.clear();
  }

  Future<void> delete(int id) async {
    await _box.delete(id);
  }

  Future<void> bulkInsert(List<AccountTransaction> transactions) async {
    for (final transaction in transactions) {
      await upsert(transaction);
    }
  }
}
