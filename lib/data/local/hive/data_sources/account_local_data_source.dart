import 'package:hive/hive.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';

class AccountLocalDataSource {
  AccountLocalDataSource(this._box);

  final Box<Account> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureLegacyRecordsRepaired() {
    return _repairFuture ??= repairUuidEntities<Account>(
      box: _box,
      uuidOf: (account) => account.uuid,
      idOf: (account) => account.id,
      setId: (account, id) => account.id = id,
      updatedAtOf: (account) => account.updated_at,
    );
  }

  Future<List<Account>> fetchAll() async {
    await _ensureLegacyRecordsRepaired();
    return _box.values
        .where((account) => account.deletedAt == null && !account.archived)
        .toList();
  }

  Future<int> upsert(Account account, {bool bumpTimestamp = true}) async {
    await _ensureLegacyRecordsRepaired();
    if (bumpTimestamp) {
      account.touch();
    }
    return upsertUuidEntity<Account>(
      box: _box,
      entity: account,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
  }

  Future<void> delete(int id) async {
    await _box.delete(id);
  }

  Future<Account?> getByUuid(String uuid) async {
    await _ensureLegacyRecordsRepaired();
    try {
      return _box.values.firstWhere((account) => account.uuid == uuid);
    } catch (_) {
      return null;
    }
  }

  Future<List<Account>> fetchRecentlyCreated() async {
    await _ensureLegacyRecordsRepaired();
    final accounts = _box.values
        .where((account) => account.deletedAt == null && !account.archived)
        .toList();
    accounts.sort((a, b) => b.created_at.compareTo(a.created_at));
    return accounts;
  }

  Future<void> clear() async {
    await _box.clear();
  }

  Future<void> bulkInsert(List<Account> accounts) async {
    for (final account in accounts) {
      await upsert(account, bumpTimestamp: false);
    }
  }
}
