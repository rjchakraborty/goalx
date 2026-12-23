import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/services/account_maturity_service.dart';
import 'package:hive/hive.dart';

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('goalx_acct_maturity_test_');
    Hive.init(tempDir.path);
    if (!Hive.isAdapterRegistered(AccountAdapter.typeIdValue)) {
      Hive.registerAdapter(AccountAdapter());
    }
  });

  tearDownAll(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Account metadata persistence & AccountMaturityService', () {
    test('AccountAdapter round-trips all 7 optional metadata fields through Hive',
        () async {
      final box = await Hive.openBox<Account>('acct_roundtrip_box');
      final maturity = DateTime(2027, 3, 15);
      final original = Account(
        uuid: 'fd-acct-1',
        name: 'HDFC 1Y FD',
        accountType: AccountType.fixedDeposit.name,
        currentBalance: 250000,
        lockingPeriod: 12,
        maturityDate: maturity,
        schemeCode: 'FD-HDFC-01',
        averageReturn: 7.25,
        expenseRatio: 0.0,
        interestRate: 7.1,
        penalty: 1.0,
      )..id = 42;

      await box.put('k1', original);
      await box.flush();
      await box.close();

      final reopened = await Hive.openBox<Account>('acct_roundtrip_box');
      final loaded = reopened.get('k1');
      expect(loaded, isNotNull);
      expect(loaded!.id, 42);
      expect(loaded.lockingPeriod, 12);
      expect(loaded.maturityDate, maturity);
      expect(loaded.schemeCode, 'FD-HDFC-01');
      expect(loaded.averageReturn, 7.25);
      expect(loaded.expenseRatio, 0.0);
      expect(loaded.interestRate, 7.1);
      expect(loaded.penalty, 1.0);
      await reopened.close();
    });

    test('Account.toJson omits null metadata keys and preserves non-null keys',
        () {
      final plain = Account(
        uuid: 'plain-1',
        name: 'Salary Bank',
        accountType: AccountType.bankSavings.name,
        currentBalance: 50000,
      );
      final plainJson = plain.toJson();
      expect(plainJson.containsKey('lockingPeriod'), isFalse);
      expect(plainJson.containsKey('maturityDate'), isFalse);
      expect(plainJson.containsKey('schemeCode'), isFalse);
      expect(plainJson.containsKey('averageReturn'), isFalse);
      expect(plainJson.containsKey('expenseRatio'), isFalse);
      expect(plainJson.containsKey('interestRate'), isFalse);
      expect(plainJson.containsKey('penalty'), isFalse);

      final enriched = Account(
        uuid: 'fd-2',
        name: 'SBI FD',
        accountType: AccountType.fixedDeposit.name,
        currentBalance: 100000,
        interestRate: 7.4,
        maturityDate: DateTime(2027, 6, 1),
        lockingPeriod: 24,
        penalty: 1.0,
      );
      final json = enriched.toJson();
      expect(json['interestRate'], 7.4);
      expect(json['maturityDate'], DateTime(2027, 6, 1).toIso8601String());
      expect(json['lockingPeriod'], 24);
      expect(json['penalty'], 1.0);
      final restored = Account.fromJson(json);
      expect(restored.interestRate, 7.4);
      expect(restored.maturityDate, DateTime(2027, 6, 1));
      expect(restored.lockingPeriod, 24);
      expect(restored.penalty, 1.0);
    });

    test('AccountMaturityService evaluates summary badge and 30d/7d reminders',
        () {
      final now = DateTime(2026, 12, 10, 10, 0);
      final acct = Account(
        uuid: 'fd-3',
        name: 'Axis FD',
        accountType: AccountType.fixedDeposit.name,
        currentBalance: 300000,
        interestRate: 7.1,
        maturityDate: DateTime(2027, 1, 25),
        lockingPeriod: 12,
        penalty: 1.0,
        created_at: DateTime(2026, 2, 1),
      );

      final info = AccountMaturityService.evaluate(acct, now);
      expect(info.annualYieldPercent, 7.1);
      expect(info.daysToMaturity, 46);
      expect(info.isLocked, isTrue);
      expect(info.summaryBadge, contains('7.1% p.a.'));
      expect(info.summaryBadge, contains('Matures in 46d'));
      expect(info.summaryBadge, contains('1% penalty'));

      final reminders =
          AccountMaturityService.reminderDates(acct.maturityDate!, now);
      expect(reminders.length, 2);
      expect(reminders[0].daysBefore, 30);
      expect(reminders[0].when, DateTime(2026, 12, 26, 9));
      expect(reminders[1].daysBefore, 7);
      expect(reminders[1].when, DateTime(2027, 1, 18, 9));
    });
  });
}
