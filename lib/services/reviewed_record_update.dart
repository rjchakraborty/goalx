import 'dart:convert';
import '../models/account.dart';
import '../modules/ai_chatbot/models/chatbot_action.dart';
import '../modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'reviewed_action_receipt_store.dart';

bool isReviewedRecordAction(ChatbotAction action) =>
    action.type == ChatbotActionType.updateAccount ||
    action.type == ChatbotActionType.deleteTransaction ||
    (action.type == ChatbotActionType.updateTransaction &&
        action.payload.containsKey('activityRef'));

/// Strict references from the current read session; no model-supplied UUIDs.
void validateReviewedRecordAction(ChatbotAction action) {
  final payload = action.payload;
  final account = action.type == ChatbotActionType.updateAccount;
  final correction = action.type == ChatbotActionType.updateTransaction;
  final key = account ? 'accountRef' : 'activityRef';
  if (!isReviewedRecordAction(action) ||
      payload.length != (account || correction ? 2 : 1) ||
      payload[key] is! String ||
      !RegExp(r'^sr_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
          .hasMatch(payload[key] as String)) {
    throw const FormatException('Choose the record from current app results.');
  }
  if (!account && !correction) return;
  if (payload['patch'] is! Map || (payload['patch'] as Map).isEmpty) {
    throw const FormatException('Choose a record change.');
  }
  final patch = payload['patch'] as Map;
  if (correction) {
    for (final entry in patch.entries) {
      final value = entry.value;
      final valid = switch (entry.key) {
        'amount' => value is num && value.isFinite && value > 0,
        'type' => value == 'credit' || value == 'debit',
        'note' => value is String && value.length <= 1000,
        'date' => value is String &&
            RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) &&
            DateTime.tryParse(value)?.toIso8601String().substring(0, 10) ==
                value,
        _ => false,
      };
      if (!valid) throw const FormatException('Invalid activity correction.');
    }
    return;
  }
  if ((patch.containsKey('archived') || patch.containsKey('remove')) &&
      patch.length != 1) {
    throw const FormatException(
        'Review archive, restore or removal separately.');
  }
  for (final entry in patch.entries) {
    final key = entry.key, value = entry.value;
    if (key == 'name') {
      if (value is! String || value.trim().isEmpty || value.length > 200) {
        throw const FormatException('Invalid account name.');
      }
    } else if (key == 'type') {
      if (!AccountType.values.any((type) => type.name == value)) {
        throw const FormatException('Invalid account type.');
      }
    } else if (key == 'note') {
      if (value is! String || value.length > 1000) {
        throw const FormatException('Invalid account note.');
      }
    } else if (key == 'archived') {
      if (value is! bool) {
        throw const FormatException('Invalid archive choice.');
      }
    } else if (key == 'remove') {
      if (value != true) throw const FormatException('Invalid removal choice.');
    } else {
      throw const FormatException('Unsupported account change.');
    }
  }
}

class ReviewedRecordUpdate {
  ReviewedRecordUpdate._(this._encoded);
  final String _encoded;
  Map<String, dynamic> get plan => jsonDecode(_encoded) as Map<String, dynamic>;
  Map<String, dynamic> get binding =>
      Map<String, dynamic>.from(plan['binding'] as Map);
  String get targetUuid => binding['targetUuid'] as String;
  String get actionHash => binding['actionHash'] as String;

  factory ReviewedRecordUpdate.prepare(
      {required SaraFinanceSnapshot snapshot,
      required String targetUuid,
      required ChatbotAction action}) {
    validateReviewedRecordAction(action);
    final accountAction = action.type == ChatbotActionType.updateAccount;
    final asOf = DateTime.fromMillisecondsSinceEpoch(
        snapshot.asOf.millisecondsSinceEpoch,
        isUtc: snapshot.asOf.isUtc);
    final body = <String, dynamic>{};
    if (accountAction) {
      final matches = snapshot.accounts
          .where((row) => row.uuid == targetUuid && row.deletedAt == null)
          .toList();
      if (matches.length != 1) {
        throw StateError('This account is no longer available.');
      }
      final before = matches.single;
      final after = Account.fromJson(before.toJson())..id = before.id;
      final patch = action.payload['patch'] as Map;
      if (patch.containsKey('name')) {
        after.name = (patch['name'] as String).trim();
      }
      if (patch.containsKey('type')) {
        after.accountType = patch['type'] as String;
      }
      if (patch.containsKey('note')) after.note = patch['note'] as String;
      if (patch.containsKey('archived')) {
        after.archived = patch['archived'] as bool;
      }
      if (patch['remove'] == true) {
        if (snapshot.transactions.any(
            (row) => row.accountUuid == targetUuid && row.deletedAt == null)) {
          throw StateError(
              'This account has activity. Ask to archive it instead.');
        }
        after.deletedAt = asOf;
      }
      if (snapshot.accounts.any((row) =>
          row.uuid != targetUuid &&
          row.deletedAt == null &&
          row.name.trim().toLowerCase() == after.name.toLowerCase() &&
          row.accountType == after.accountType)) {
        throw StateError('An account with that name and type already exists.');
      }
      after.updated_at = asOf;
      body.addAll({
        'accountBefore': before.toJson(),
        'accountAfter': after.toJson(),
        'accountKey': before.id
      });
    } else {
      final rows = snapshot.transactions
          .where((row) => row.uuid == targetUuid && row.deletedAt == null)
          .toList();
      if (rows.length != 1) {
        throw StateError('This activity is no longer available.');
      }
      final transaction = rows.single;
      final accounts = snapshot.accounts
          .where((row) =>
              row.uuid == transaction.accountUuid && row.deletedAt == null)
          .toList();
      final goals = snapshot.goals
          .where((row) =>
              row.uuid == transaction.goalUuid && row.deletedAt == null)
          .toList();
      if (accounts.length != 1 || goals.length != 1) {
        throw StateError('This activity has missing linked records.');
      }
      body.addAll({
        'accountBefore': accounts.single.toJson(),
        'goalBefore': goals.single.toJson(),
        'transactionBefore': transaction.toJson()
      });
      if (action.type == ChatbotActionType.updateTransaction) {
        final patch = action.payload['patch'] as Map;
        body['resolvedPayload'] = {
          'transactionUuid': transaction.uuid,
          'accountUuid': transaction.accountUuid,
          'goalUuid': transaction.goalUuid,
          'amount': patch['amount'] ?? transaction.amount,
          'type': patch['type'] ?? transaction.type,
          'date': patch['date'] ?? transaction.date.toIso8601String(),
          'note': patch['note'] ?? transaction.note,
        };
      }
    }
    return ReviewedRecordUpdate._(jsonEncode({
      'version': 1,
      'kind': 'recordUpdate',
      'action': action.toJson(),
      'asOf': asOf.toIso8601String(),
      'binding': {
        'ownerUid': snapshot.ownerUid,
        'conversationId': snapshot.conversationId,
        'ownerEpoch': snapshot.sessionEpoch,
        'snapshotRevision': snapshot.revision,
        'targetUuid': targetUuid,
        'actionHash': ReviewedActionReceiptStore.hashAction(action)
      },
      ...body
    }));
  }

  factory ReviewedRecordUpdate.restore(
      {required Map<String, dynamic> plan,
      required ReviewedActionOrigin origin,
      required ChatbotAction action}) {
    validateReviewedRecordAction(action);
    final binding = plan['binding'];
    if (plan['kind'] != 'recordUpdate' ||
        plan['version'] != 1 ||
        binding is! Map ||
        binding['ownerUid'] != origin.ownerUid ||
        binding['conversationId'] != origin.conversationId ||
        binding['targetUuid'] is! String ||
        binding['actionHash'] !=
            ReviewedActionReceiptStore.hashAction(action) ||
        plan['action'] is! Map ||
        ReviewedActionReceiptStore.hashAction(ChatbotAction.fromJson(
                Map<String, dynamic>.from(plan['action'] as Map))) !=
            binding['actionHash']) {
      throw StateError('The original record review could not be verified.');
    }
    return ReviewedRecordUpdate._(jsonEncode(plan));
  }
}
