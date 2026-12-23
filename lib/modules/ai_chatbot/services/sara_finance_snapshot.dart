import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/finance_restore_journal.dart';
import 'package:goal_x/services/flow_diagnostics.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';
import 'package:goal_x/storage/storage_manager.dart';

/// Detached data for one conversation. No live Hive objects escape a capture.
/// The revision covers local edits as well as cloud dataset replacement.
class SaraFinanceSnapshot {
  SaraFinanceSnapshot._withClock(SaraFinanceSnapshot source, this.asOf)
      : ownerUid = source.ownerUid,
        conversationId = source.conversationId,
        sessionEpoch = source.sessionEpoch,
        _encoded = source._encoded;

  SaraFinanceSnapshot withAsOf(DateTime original) =>
      SaraFinanceSnapshot._withClock(this, original);

  SaraFinanceSnapshot.fromRecords({
    required this.ownerUid,
    required this.conversationId,
    required this.sessionEpoch,
    required this.asOf,
    required List<SavingsGoal> goals,
    required List<Account> accounts,
    required List<AccountTransaction> transactions,
    required List<GoalOccurrence> occurrences,
    required Map<String, dynamic> preferences,
    Map<String, dynamic> datasetState = const {},
    Map<String, dynamic> storageIdentity = const {},
  }) : _encoded = jsonEncode(_canonical({
          'goals': goals.map((e) => e.toJson()).toList(),
          'accounts': accounts
              .map((e) => {
                    ...e.toJson(),
                    'id': e.id,
                    'lockingPeriod': e.lockingPeriod,
                    'maturityDate': e.maturityDate?.toIso8601String(),
                    'schemeCode': e.schemeCode,
                    'averageReturn': e.averageReturn,
                    'expenseRatio': e.expenseRatio,
                    'interestRate': e.interestRate,
                    'penalty': e.penalty,
                  })
              .toList(),
          'transactions':
              transactions.map((e) => {...e.toJson(), 'id': e.id}).toList(),
          'occurrences': occurrences.map((e) => e.toJson()).toList(),
          'preferences': preferences,
          'datasetState': datasetState,
          'storageIdentity': storageIdentity,
        })) {
    if (ownerUid.isEmpty || conversationId.isEmpty || sessionEpoch < 0) {
      throw ArgumentError('A resolved owner and conversation are required.');
    }
  }

  final String ownerUid;
  final String conversationId;
  final int sessionEpoch;
  final DateTime asOf;
  final String _encoded;
  // The encoded snapshot is immutable. Reuse its digest across admission and
  // persistence checks; fresh captures still compute their own revision.
  late final String revision = sha256.convert(utf8.encode(_encoded)).toString();

  /// A frozen goal edit may outlive unrelated rows changing in the same batch.
  /// Its display preferences and finance dataset must still match the review.
  String get goalReviewContextRevision => sha256
      .convert(utf8.encode(jsonEncode(_canonical({
        'preferences': _data['preferences'],
        'datasetState': _data['datasetState'],
      }))))
      .toString();

  Map<String, dynamic> get _data =>
      jsonDecode(_encoded) as Map<String, dynamic>;
  List<SavingsGoal> get goals => List.unmodifiable((_data['goals'] as List)
      .map((e) => SavingsGoal.fromJson(Map<String, dynamic>.from(e))
        ..id = e['id'] as int
        // Backup import normalizes these fields. Queries retain actual values
        // so an invalid schedule does not become a valid projected schedule.
        ..goalMode = e['goalMode'] as String
        ..fundingFrequency = e['fundingFrequency'] as String
        ..recurrenceInterval = e['recurrenceInterval'] as int
        ..scheduleVersion = e['scheduleVersion'] as int));
  List<Account> get accounts =>
      List.unmodifiable((_data['accounts'] as List).map((e) =>
          Account.fromJson(Map<String, dynamic>.from(e))..id = e['id'] as int));
  List<AccountTransaction> get transactions =>
      List.unmodifiable((_data['transactions'] as List).map((e) =>
          AccountTransaction.fromJson(Map<String, dynamic>.from(e))
            ..id = e['id'] as int));
  List<GoalOccurrence> get occurrences =>
      List.unmodifiable((_data['occurrences'] as List)
          .map((e) => GoalOccurrence.fromJson(Map<String, dynamic>.from(e))));
  Map<String, dynamic> get preferences =>
      Map.unmodifiable(_data['preferences'] as Map<String, dynamic>);

  static Object? _canonical(Object? value) {
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    if (value is Iterable) return value.map(_canonical).toList();
    return value;
  }
}

/// Takes a short owner/financial lease, copies the already-open stores, and
/// releases it before any provider request. It never initializes, recovers,
/// repairs legacy IDs, materializes occurrences, or writes preferences.
class SaraFinanceSnapshotStore {
  SaraFinanceSnapshotStore({
    required this.guard,
    required this.goals,
    required this.accounts,
    required this.transactions,
    required this.occurrences,
    required this.ledger,
    required this.outbox,
    required this.ownerState,
    required this.readPreferences,
    this.reviewedReceipts,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  factory SaraFinanceSnapshotStore.fromOpenHive() {
    const names = [
      HiveBoxNames.savingsGoals,
      HiveBoxNames.accounts,
      HiveBoxNames.transactions,
      HiveBoxNames.goalOccurrences,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.financeOwnerState,
      HiveBoxNames.reviewedActionReceipts,
    ];
    if (names.any((name) => !Hive.isBoxOpen(name))) {
      throw StateError('Financial records are not ready for queries.');
    }
    return SaraFinanceSnapshotStore(
      guard: FinanceOwnerGuard.instance,
      goals: Hive.box<SavingsGoal>(HiveBoxNames.savingsGoals),
      accounts: Hive.box<Account>(HiveBoxNames.accounts),
      transactions: Hive.box<AccountTransaction>(HiveBoxNames.transactions),
      occurrences: Hive.box<GoalOccurrence>(HiveBoxNames.goalOccurrences),
      ledger: Hive.box<Map>(HiveBoxNames.ledgerMutations),
      outbox: Hive.box<Map>(HiveBoxNames.syncOutbox),
      ownerState: Hive.box<Map>(HiveBoxNames.financeOwnerState),
      readPreferences: _storedPreferences,
      reviewedReceipts: Hive.box<Map>(HiveBoxNames.reviewedActionReceipts),
    );
  }

  final FinanceOwnerGuard guard;
  final Box<SavingsGoal> goals;
  final Box<Account> accounts;
  final Box<AccountTransaction> transactions;
  final Box<GoalOccurrence> occurrences;
  final Box<Map> ledger;
  final Box<Map> outbox;
  final Box<Map> ownerState;
  final Map<String, dynamic> Function() readPreferences;
  final DateTime Function() clock;
  final Box<Map>? reviewedReceipts;

  Future<void> recoverReviewedGoalUpdates() async {
    final receipts = reviewedReceipts;
    if (receipts == null) return;
    await ReviewedGoalUpdateJournal(
            goals: goals,
            occurrences: occurrences,
            transactions: transactions,
            receipts: receipts,
            outbox: outbox,
            guard: guard)
        .recover();
  }

  Future<SaraFinanceSnapshot> capture({
    required String ownerUid,
    required String conversationId,
  }) {
    final timing = kIsWeb ? FlowDiagnostics('sara.finance_snapshot') : null;
    final epoch = guard.sessionEpoch;
    return guard.runFinancialOwned(ownerUid, () async {
      timing?.event('queue_admitted');
      guard.assertOwner(ownerUid);
      if (epoch != guard.sessionEpoch ||
          (reviewedReceipts != null &&
              ReviewedGoalUpdateJournal.hasPending(reviewedReceipts!)) ||
          ledger.isNotEmpty ||
          outbox.containsKey(FinanceRestoreJournal.key) ||
          outbox.values.any((entry) =>
              entry['entity'] ==
                  SyncOutboxContract.authoritativeRestoreEntity ||
              entry['uuid'] == SyncOutboxContract.authoritativeRestoreUuid)) {
        throw StateError('Financial recovery must finish before querying.');
      }
      final goalRows = goals.values.toList(growable: false);
      final accountRows = accounts.values.toList(growable: false);
      final transactionRows = transactions.values.toList(growable: false);
      final occurrenceRows = occurrences.values.toList(growable: false);
      _identities(goals, goalRows.map((e) => (e.id, e.uuid)));
      _identities(accounts, accountRows.map((e) => (e.id, e.uuid)));
      _identities(transactions, transactionRows.map((e) => (e.id, e.uuid)));
      _identities(occurrences, occurrenceRows.map((e) => (e.id, e.uuid)));
      timing?.event('records_checked');
      final result = SaraFinanceSnapshot.fromRecords(
        ownerUid: ownerUid,
        conversationId: conversationId,
        sessionEpoch: epoch,
        asOf: clock(),
        goals: goalRows,
        accounts: accountRows,
        transactions: transactionRows,
        occurrences: occurrenceRows,
        preferences: readPreferences(),
        datasetState: Map<String, dynamic>.from(
            ownerState.get('cloudDataset:$ownerUid') ?? const {}),
        storageIdentity: {
          'goals': goals.keys.toList(),
          'accounts': accounts.keys.toList(),
          'transactions': transactions.keys.toList(),
          'occurrences': occurrences.keys.toList(),
        },
      );
      if (!guard.isActiveFor(ownerUid) || epoch != guard.sessionEpoch) {
        throw StateError('The financial owner changed while querying.');
      }
      timing?.event('ready');
      return result;
    });
  }

  static void _identities(Box box, Iterable<(int, String)> rows) {
    final uuids = <String>{};
    final keys = box.keys.toList();
    var index = 0;
    for (final (id, uuid) in rows) {
      if (id <= 0 || keys[index++] != id || uuid.isEmpty || !uuids.add(uuid)) {
        throw StateError('Financial record identity needs recovery.');
      }
    }
  }

  static Map<String, dynamic> _storedPreferences() {
    final storage = StorageManager();
    final encoded = storage.readData<String>('selected_currency');
    // Unconfigured is explicit: getCurrency() would persist locale detection.
    final currency = encoded == null ? null : jsonDecode(encoded);
    if (currency != null && (currency is! Map || currency['name'] is! String)) {
      throw StateError('The saved currency preference is invalid.');
    }
    return {
      'currency': currency == null ? null : currency['name'],
      'currencyConfigured': currency != null,
      'notifications': {
        'enabled': storage.readData<bool>('notifications_enabled') ?? false,
        'goalReminders':
            storage.readData<bool>('notifications_goal_reminders_enabled') ??
                true,
        'milestones':
            storage.readData<bool>('notifications_milestones_enabled') ?? true,
        'permission': 'notQueried',
      },
      'smartSuggestions': storage.isAiSuggestionsEnabled(),
    };
  }
}
