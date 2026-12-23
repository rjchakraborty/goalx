import 'dart:async';

import '../data/local/hive/hive_initializer.dart';
import '../models/account.dart';
import '../models/account_transaction.dart';
import '../models/goal_occurrence.dart';
import '../models/savings_goal.dart';
import 'finance_owner_guard.dart';

class _RestoreLease {
  bool active = true;
}

/// Before-images use the existing Hive adapters, preserving local keys and
/// fields that a portable backup intentionally omits. The outbox is restored
/// last, so an interrupted rollback always retains its recovery record.
class FinanceRestoreJournal {
  static const key = '__finance_restore_journal__';
  static final _zoneKey = Object();

  static List<FinanceOwnerDataBox> _boxes() {
    final hive = HiveInitializer.instance;
    return [
      FinanceOwnerDataBox.fromBox('goals', hive.goalBox),
      FinanceOwnerDataBox.fromBox('accounts', hive.accountBox),
      FinanceOwnerDataBox.fromBox('transactions', hive.transactionBox),
      FinanceOwnerDataBox.fromBox('occurrences', hive.goalOccurrenceBox),
      FinanceOwnerDataBox.fromBox('events', hive.accountBalanceEventBox),
      FinanceOwnerDataBox.fromBox('receipts', hive.reviewedActionReceiptBox),
      FinanceOwnerDataBox.fromBox('outbox', hive.syncOutboxBox),
    ];
  }

  static bool get _applying =>
      (Zone.current[_zoneKey] as _RestoreLease?)?.active == true;

  static Future<T> replace<T>(Future<T> Function() operation,
      {String? datasetStateKey, FinanceOwnerGuard? ownerGuard}) {
    final guard = ownerGuard ?? FinanceOwnerGuard.instance;
    return guard.runFinancial(() async {
      await recover(ownerGuard: guard);
      final hive = HiveInitializer.instance;
      final ownerUid = guard.mutationOwnerUid;
      if (datasetStateKey != null &&
          (ownerUid == null ||
              ownerUid.isEmpty ||
              datasetStateKey != 'cloudDataset:$ownerUid')) {
        throw StateError('Cloud dataset metadata belongs to another owner.');
      }
      if (hive.ledgerMutationBox.isNotEmpty) {
        throw StateError('Recover pending finance before restoring a backup.');
      }
      final outbox = hive.syncOutboxBox;
      final before = {for (final box in _boxes()) box.name: box.rows()};
      await outbox.put(key, {
        'version': 1,
        'ownerUid': ownerUid,
        'before': before,
        if (datasetStateKey != null)
          'datasetState': {
            'key': datasetStateKey,
            'before': hive.financeOwnerStateBox.get(datasetStateKey) == null
                ? null
                : Map.from(hive.financeOwnerStateBox.get(datasetStateKey)!),
          },
      });
      await outbox.flush();
      final lease = _RestoreLease();
      try {
        final result = await runZoned(operation, zoneValues: {_zoneKey: lease});
        // Acknowledgement is allowed only after every replaced box is durable.
        await hive.goalBox.flush();
        await hive.accountBox.flush();
        await hive.transactionBox.flush();
        await hive.goalOccurrenceBox.flush();
        await hive.accountBalanceEventBox.flush();
        await hive.reviewedActionReceiptBox.flush();
        if (datasetStateKey != null) {
          await hive.financeOwnerStateBox.flush();
        }
        await outbox.flush();
        await outbox.delete(key);
        await outbox.flush();
        return result;
      } catch (_) {
        await _rollback(guard);
        rethrow;
      } finally {
        lease.active = false;
      }
    });
  }

  static Future<void> recover({FinanceOwnerGuard? ownerGuard}) async {
    if (_applying) return;
    await HiveInitializer.instance.init();
    if (!HiveInitializer.instance.syncOutboxBox.containsKey(key)) return;
    final guard = ownerGuard ?? FinanceOwnerGuard.instance;
    await guard.runFinancial(() async {
      if (HiveInitializer.instance.syncOutboxBox.containsKey(key)) {
        await _rollback(guard);
      }
    });
  }

  static Future<void> _rollback(FinanceOwnerGuard guard) async {
    final outbox = HiveInitializer.instance.syncOutboxBox;
    final journal = outbox.get(key);
    final boxes = _boxes();
    final before = journal?['before'];
    if (journal?['version'] != 1 ||
        journal?['ownerUid'] != guard.mutationOwnerUid ||
        before is! Map ||
        before.length != boxes.length ||
        !boxes.every((box) => before.containsKey(box.name))) {
      throw StateError('The interrupted backup restore needs recovery.');
    }
    final datasetState = journal?['datasetState'];
    if (datasetState != null &&
        (datasetState is! Map ||
            datasetState.length != 2 ||
            !datasetState.containsKey('before') ||
            guard.mutationOwnerUid == null ||
            datasetState['key'] != 'cloudDataset:${guard.mutationOwnerUid}' ||
            (datasetState['before'] != null &&
                datasetState['before'] is! Map))) {
      throw StateError('Invalid cloud dataset restore metadata.');
    }
    final snapshots = <String, List<Map<String, dynamic>>>{};
    // Validate the complete record before clearing any live data.
    for (final box in boxes) {
      final rows = before[box.name];
      if (rows is! List) throw StateError('Invalid restore before-image.');
      final keys = <dynamic>{};
      snapshots[box.name] = [
        for (final row in rows)
          if (row is Map &&
              row.length == 2 &&
              (row['key'] is int || row['key'] is String) &&
              keys.add(row['key']) &&
              !(box.name == 'outbox' && row['key'] == key) &&
              _validValue(box.name, row['value']))
            {'key': row['key'], 'value': row['value']}
          else
            throw StateError('Invalid restore before-image.'),
      ];
    }
    for (final box in boxes.where((box) => box.name != 'outbox')) {
      await box.clear();
      await box.restore(snapshots[box.name]!);
    }
    if (datasetState is Map) {
      final stateBox = HiveInitializer.instance.financeOwnerStateBox;
      final stateKey = datasetState['key'] as String;
      final previous = datasetState['before'];
      if (previous == null) {
        await stateBox.delete(stateKey);
      } else {
        await stateBox.put(stateKey, Map.from(previous as Map));
      }
      await stateBox.flush();
    }
    await outbox.deleteAll(outbox.keys.where((item) => item != key).toList());
    for (final row in snapshots['outbox']!) {
      await outbox.put(row['key'], row['value']);
    }
    await outbox.flush();
    await outbox.delete(key);
    await outbox.flush();
  }

  static bool _validValue(String box, dynamic value) => switch (box) {
        'goals' => value is SavingsGoal,
        'accounts' => value is Account,
        'transactions' => value is AccountTransaction,
        'occurrences' => value is GoalOccurrence,
        _ => value is Map,
      };
}
