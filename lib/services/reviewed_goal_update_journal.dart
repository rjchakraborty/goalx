import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

/// Finishes only a frozen reviewed goal transition. No DBHelper calls, schedule
/// evaluation, clock reads or owner inference are permitted during recovery.
class ReviewedGoalUpdateJournal {
  ReviewedGoalUpdateJournal({
    required this.goals,
    required this.occurrences,
    required this.transactions,
    required this.receipts,
    required this.outbox,
    required this.guard,
    this.afterDurableStep,
  });

  final Box<SavingsGoal> goals;
  final Box<GoalOccurrence> occurrences;
  final Box<AccountTransaction> transactions;
  final Box<Map> receipts;
  final Box<Map> outbox;
  final FinanceOwnerGuard guard;
  // A storage-boundary fault seam for real-Hive interruption tests.
  final Future<void> Function(String step)? afterDurableStep;

  static ReviewedGoalUpdateJournal _active({FinanceOwnerGuard? ownerGuard}) {
    final hive = HiveInitializer.instance;
    return ReviewedGoalUpdateJournal(
        goals: hive.goalBox,
        occurrences: hive.goalOccurrenceBox,
        transactions: hive.transactionBox,
        receipts: hive.reviewedActionReceiptBox,
        outbox: hive.syncOutboxBox,
        guard: ownerGuard ?? FinanceOwnerGuard.instance);
  }

  static Future<void> recoverActive() async {
    await HiveInitializer.instance.init();
    await _active().recover();
  }

  static Future<void> applyActive(ReviewedActionCommit commit) async {
    await HiveInitializer.instance.init();
    await commit.verifyBeforeMutation(ChatbotActionType.updateGoal);
    await _active(ownerGuard: commit.store.mutationOwnerGuard).apply(commit.origin.ownerUid,
        commit.origin.operationId(commit.rawActionIndex));
  }

  static Object? _canonical(Object? value) {
    if (value is num && value.isFinite && value == value.truncateToDouble()) {
      return value.toInt();
    }
    if (value is List) return value.map(_canonical).toList();
    if (value is Map) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    return value;
  }

  static Object? _storedDates(Object? value, [String key = '']) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key: _storedDates(entry.value, entry.key as String)
      };
    }
    if (value is List) return value.map((e) => _storedDates(e)).toList();
    if (value is String &&
        (key.endsWith('Date') ||
            key.endsWith('At') ||
            {'date', 'created_at', 'updated_at', 'windowStart'}
                .contains(key))) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.millisecondsSinceEpoch;
    }
    return value;
  }

  static bool same(Object? a, Object? b) =>
      jsonEncode(_canonical(_storedDates(a))) ==
      jsonEncode(_canonical(_storedDates(b)));
  static String _hash(Map value) =>
      sha256.convert(utf8.encode(jsonEncode(_canonical(value)))).toString();

  static bool hasPending(Box<Map> receipts) => receipts.values.any((r) =>
      r['actionType'] == 'update_goal' &&
      (r['state'] == 'uncertain' ||
          (r['state'] == 'prepared' && r['attemptStarted'] == true)));

  static bool isUploadIntent(Map entry) =>
      entry['reviewedGoalUpdateVersion'] == 1 &&
      {'goal', 'goalOccurrence'}.contains(entry['entity']);

  static Map<String, Map> _requiredUploads(
      Map plan, String receiptId, String owner) {
    final result = <String, Map>{};
    void add(String entity, Map data) {
      final uuid = data['uuid'];
      final id = '$receiptId:$entity:$uuid';
      result['operation:$id'] = {
        'entity': entity,
        'uuid': uuid,
        'operationId': id,
        'userId': owner,
        'createdAt': plan['asOf'],
        'reviewedGoalUpdateVersion': 1,
        'reviewedReceiptId': receiptId,
        'data': data,
      };
    }

    if (!same(plan['goalBefore'], plan['goalAfter'])) {
      add('goal', plan['goalAfter'] as Map);
    }
    for (final row in plan['occurrenceChanges'] as List) {
      add('goalOccurrence', row['after'] as Map);
    }
    return result;
  }

  /// Validate provenance without replacing later explicit manual edits with an
  /// older frozen payload. Normal goal synchronization remains authoritative.
  static void validateUploadIntent(Map entry, String owner, Box<Map> receipts) {
    final id = entry['reviewedReceiptId'];
    final receipt = receipts.get(id);
    final plan = receipt?['mutationPlan'];
    if (!isUploadIntent(entry) ||
        entry['userId'] != owner ||
        receipt == null ||
        receipt['ownerUid'] != owner ||
        receipt['operationId'] != id ||
        receipt['actionType'] != 'update_goal' ||
        receipt['state'] != 'committed' ||
        plan is! Map ||
        plan['version'] != 2 ||
        plan['kind'] != 'goalUpdate' ||
        receipt['mutationPlanHash'] != _hash(plan) ||
        !same(receipt['goalBinding'], plan['binding']) ||
        plan['binding']['ownerUid'] != owner ||
        plan['binding']['actionHash'] != receipt['payloadHash'] ||
        plan['binding']['goalUuid'] != receipt['targetUuid']) {
      throw StateError(
          'The reviewed goal upload is not a committed owner-bound intent.');
    }
    final required = _requiredUploads(plan, id as String, owner);
    final frozen = {
      for (final row in plan['outboxOperations'] as List)
        row['key'] as String: row['value'] as Map
    };
    if (!same(required, frozen) ||
        !same(required['operation:${entry['operationId']}'], entry)) {
      throw StateError('The reviewed goal upload content changed.');
    }
  }

  static void validateActiveUploadIntents(String owner) {
    final hive = HiveInitializer.instance;
    for (final entry in hive.syncOutboxBox.values) {
      if (entry.containsKey('reviewedGoalUpdateVersion')) {
        validateUploadIntent(entry, owner, hive.reviewedActionReceiptBox);
      }
    }
  }

  Future<void> recover() async {
    if (!hasPending(receipts)) return;
    final owner = guard.mutationOwnerUid;
    if (owner == null) {
      throw StateError(
          'Verify the financial owner before recovering this goal.');
    }
    await guard.runFinancialOwned(owner, () async {
      for (final key in receipts.keys.toList()) {
        final receipt = receipts.get(key);
        if (receipt == null ||
            receipt['actionType'] != 'update_goal' ||
            !(receipt['state'] == 'uncertain' ||
                receipt['state'] == 'prepared' &&
                    receipt['attemptStarted'] == true)) {
          continue;
        }
        await _transition(owner, key, force: false);
      }
    });
  }

  Future<void> apply(String owner, String operationId) =>
      guard.runFinancialOwned(
          owner, () => _transition(owner, operationId, force: true));

  Future<void> _step(String name) async => afterDurableStep?.call(name);

  Future<void> _transition(String owner, dynamic key,
      {required bool force}) async {
    guard.assertOwner(owner);
    final raw = receipts.get(key);
    if (raw == null ||
        raw['ownerUid'] != owner ||
        raw['operationId'] != key ||
        raw['actionType'] != 'update_goal' ||
        raw['version'] != 1 ||
        raw['state'] == 'invalidated') {
      throw StateError('The reviewed goal owner or origin changed.');
    }
    if (raw['state'] == 'committed') return;
    final plan = raw['mutationPlan'];
    if (plan is! Map ||
        plan['kind'] != 'goalUpdate' ||
        plan['version'] != 2 ||
        raw['mutationPlanHash'] != _hash(plan) ||
        plan['binding'] is! Map ||
        plan['goalBefore'] is! Map ||
        plan['goalAfter'] is! Map ||
        plan['occurrenceChanges'] is! List ||
        plan['outboxOperations'] is! List ||
        plan['occurrencesBefore'] is! List ||
        plan['transactionsBefore'] is! List ||
        plan['action'] is! Map ||
        plan['goalKey'] is! int ||
        (plan['goalKey'] as int) <= 0) {
      throw StateError('The reviewed goal recovery plan is incomplete.');
    }
    final binding = plan['binding'] as Map;
    final before = plan['goalBefore'] as Map, after = plan['goalAfter'] as Map;
    final target = raw['targetUuid'];
    final action = ChatbotAction.fromJson(
        Map<String, dynamic>.from(plan['action'] as Map));
    if (binding['ownerUid'] != owner ||
        binding['conversationId'] != raw['conversationId'] ||
        !same(binding, raw['goalBinding']) ||
        binding['goalUuid'] != target ||
        binding['actionHash'] != raw['payloadHash'] ||
        ReviewedActionReceiptStore.hashAction(action) != raw['payloadHash'] ||
        !same(raw['payload'], action.payload) ||
        before['uuid'] != target ||
        after['uuid'] != target ||
        before['id'] != plan['goalKey'] ||
        after['id'] != plan['goalKey']) {
      throw StateError('The reviewed goal recovery target changed.');
    }
    final changes = <int, Map>{};
    final expectedRows = <int, Map>{};
    for (final row in plan['occurrencesBefore'] as List) {
      if (row is! Map ||
          row['id'] is! int ||
          row['goalUuid'] != target ||
          expectedRows.containsKey(row['id'])) {
        throw StateError('Invalid reviewed cycle identity.');
      }
      expectedRows[row['id'] as int] = row;
    }
    for (final row in plan['occurrenceChanges'] as List) {
      if (row is! Map ||
          row['key'] is! int ||
          row['before'] is! Map ||
          row['after'] is! Map ||
          changes.containsKey(row['key']) ||
          !same(expectedRows[row['key']], row['before']) ||
          row['after']['id'] != row['key'] ||
          row['after']['uuid'] != row['before']['uuid'] ||
          row['after']['goalUuid'] != target ||
          row['after']['deletedAt'] == null) {
        throw StateError('Invalid reviewed cycle replacement.');
      }
      changes[row['key'] as int] = row;
    }
    final current = goals.get(plan['goalKey']);
    var anyAfter = !same(before, after) && same(current?.toJson(), after);
    var valid = current != null &&
        (same(current.toJson(), before) || same(current.toJson(), after)) &&
        goals.values.where((g) => g.uuid == target).length == 1;
    final actualRows =
        occurrences.values.where((r) => r.goalUuid == target).toList();
    valid = valid && actualRows.length == expectedRows.length;
    for (final row in actualRows) {
      final original = expectedRows[row.id], change = changes[row.id];
      final isAfter = change != null && same(row.toJson(), change['after']);
      anyAfter = anyAfter || isAfter;
      valid = valid &&
          occurrences.get(row.id)?.uuid == row.uuid &&
          (same(row.toJson(), original) || isAfter);
    }
    final actualTransactions = transactions.values
        .where((t) => t.goalUuid == target)
        .map((t) => t.toJson())
        .toList()
      ..sort((a, b) => (a['uuid'] as String).compareTo(b['uuid'] as String));
    final expectedTransactions = List<Map>.from(
        plan['transactionsBefore'] as List)
      ..sort((a, b) => (a['uuid'] as String).compareTo(b['uuid'] as String));
    valid = valid && same(actualTransactions, expectedTransactions);
    final operations = <String, Map>{};
    final requiredOperations = _requiredUploads(plan, key as String, owner);
    for (final item in plan['outboxOperations'] as List) {
      if (item is! Map ||
          item['key'] is! String ||
          item['value'] is! Map ||
          item['key'] != 'operation:${item['value']['operationId']}' ||
          !(item['value']['operationId'] as String).startsWith('$key:') ||
          !{'goal', 'goalOccurrence'}.contains(item['value']['entity']) ||
          operations.containsKey(item['key'])) {
        throw StateError('Invalid reviewed goal upload intent.');
      }
      operations[item['key'] as String] = item['value'] as Map;
      final existing = outbox.get(item['key']);
      anyAfter = anyAfter || existing != null;
      valid = valid && (existing == null || same(existing, item['value']));
    }
    if (!same(operations, requiredOperations)) {
      throw StateError(
          'The reviewed goal upload set is incomplete or targets another record.');
    }
    if (!valid) {
      await receipts.put(key, {...raw, 'state': 'uncertain'});
      await receipts.flush();
      throw StateError(
          'This goal changed outside its reviewed transition. Recovery needs review.');
    }
    if (!force && !anyAfter) {
      await receipts.put(key, {...raw, 'state': 'notApplied'});
      await receipts.flush();
      await _step('notApplied');
      return;
    }
    // The complete intent was already flushed by prepare/savePlan/beginAttempt.
    // Keep every write deterministic, including keys and millisecond timestamps.
    if (!same(current!.toJson(), after)) {
      await goals.put(
          plan['goalKey'],
          SavingsGoal.fromJson(Map<String, dynamic>.from(after))
            ..id = plan['goalKey'] as int);
      await goals.flush();
      await _step('goal');
    }
    for (final change in changes.entries) {
      await occurrences.put(
          change.key,
          GoalOccurrence.fromJson(
              Map<String, dynamic>.from(change.value['after'] as Map)));
      await occurrences.flush();
      await _step('occurrence:${change.key}');
    }
    for (final operation in operations.entries) {
      await outbox.put(operation.key, operation.value);
      await outbox.flush();
      await _step('outbox:${operation.key}');
    }
    await receipts.put(key, {...raw, 'state': 'committed'});
    await receipts.flush();
    await _step('committed');
  }
}
