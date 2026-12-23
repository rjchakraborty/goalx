import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/data_sources/account_local_data_source.dart';
import 'package:goal_x/models/account.dart';
import 'package:hive/hive.dart';

void main() {
  late Directory tempDirectory;
  late String boxName;

  setUp(() async {
    tempDirectory =
        await Directory.systemTemp.createTemp('goalx-account-restart-test-');
    Hive.init(tempDirectory.path);
    if (!Hive.isAdapterRegistered(AccountAdapter.typeIdValue)) {
      Hive.registerAdapter(AccountAdapter());
    }
    boxName = 'accounts_${DateTime.now().microsecondsSinceEpoch}';
  });

  tearDown(() async {
    if (Hive.isBoxOpen(boxName)) {
      await Hive.box<Account>(boxName).close();
    }
    await Hive.deleteBoxFromDisk(boxName);
    await tempDirectory.delete(recursive: true);
  });

  test('completed account save survives store reopen with the same UUID',
      () async {
    const expectedUuid = 'account-created-before-termination';
    var box = await Hive.openBox<Account>(boxName);
    var source = AccountLocalDataSource(box);
    final account = Account(
      uuid: expectedUuid,
      name: 'Emergency account',
      accountType: AccountType.bankSavings.name,
      currentBalance: 45000,
      syncGeneration: 'restored-generation',
      created_at: DateTime.utc(2026, 7, 15, 3),
      updated_at: DateTime.utc(2026, 7, 15, 3),
    );

    final localId = await source.upsert(account, bumpTimestamp: false);
    expect(localId, greaterThan(0));

    await box.close();
    box = await Hive.openBox<Account>(boxName);
    source = AccountLocalDataSource(box);
    final accountsAfterRestart = await source.fetchAll();

    expect(accountsAfterRestart, hasLength(1));
    expect(accountsAfterRestart.single.id, localId);
    expect(accountsAfterRestart.single.uuid, expectedUuid);
    expect(accountsAfterRestart.single.currentBalance, 45000);
    expect(accountsAfterRestart.single.syncGeneration, 'restored-generation');
  });

  test('concurrent UUID upserts cannot reuse and overwrite the same Hive key',
      () async {
    final box = await Hive.openBox<Account>(boxName);
    final source = AccountLocalDataSource(box);
    final accounts = List<Account>.generate(
      30,
      (index) => Account(
        uuid: 'concurrent-account-$index',
        name: 'Concurrent account $index',
        accountType: AccountType.bankSavings.name,
        currentBalance: 1000 + index.toDouble(),
        created_at: DateTime.utc(2026, 7, 21, 8, 30, index),
        updated_at: DateTime.utc(2026, 7, 21, 8, 30, index),
      ),
    );

    final ids = await Future.wait(
      accounts.map((account) => source.upsert(account, bumpTimestamp: false)),
    );
    final stored = await source.fetchAll();

    expect(ids.toSet(), hasLength(accounts.length));
    expect(stored, hasLength(accounts.length));
    expect(
      stored.map((account) => account.uuid).toSet(),
      accounts.map((account) => account.uuid).toSet(),
    );
  });
}
