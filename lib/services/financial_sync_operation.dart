import 'dart:convert';

import 'ledger_math.dart';

class FinancialSyncRevisionConflict extends StateError {
  FinancialSyncRevisionConflict(super.message);
}

class FinancialOperationCloudConflict extends StateError {
  FinancialOperationCloudConflict(
      {required this.ownerUid,
      required this.ownerEpoch,
      required List<Map<String, dynamic>> pending,
      required String reason})
      : pendingOperations = List<Map<String, dynamic>>.from(
            (jsonDecode(jsonEncode(pending)) as List)
                .map((v) => Map<String, dynamic>.from(v))),
        super(reason);
  final String ownerUid;
  final int ownerEpoch;
  final List<Map<String, dynamic>> pendingOperations;
}

/// Durable ledger intent. Local IDs and transport metadata are not revisions.
/// The account balance and its transaction are committed in one cloud transaction.
class FinancialSyncOperation {
  const FinancialSyncOperation._();
  static const entity = 'ledgerOperation';
  static const version = 1;
  static const bootstrapEntity = 'accountBootstrap';
  static bool isBootstrap(Map<dynamic, dynamic>? value) =>
      value?['entity'] == bootstrapEntity;

  static void validateBootstrap(Map value, String ownerUid) {
    if (!isBootstrap(value) ||
        value['version'] != version ||
        value['userId'] != ownerUid ||
        value['operationId'] is! String ||
        (value['operationId'] as String).isEmpty ||
        value['uuid'] is! String ||
        value['account'] is! Map ||
        value['account']['uuid'] != value['uuid'] ||
        value['transactions'] is! List) {
      throw StateError('The initial account sync receipt is invalid.');
    }
    _balance(value['account']);
    final seen = <String>{};
    for (final tx in value['transactions'] as List) {
      if (tx is! Map || !seen.add(tx['uuid'])) {
        throw StateError('The initial account ledger is invalid.');
      }
      _effect(tx, value['uuid']);
    }
  }

  static bool isOperation(Map<dynamic, dynamic>? value) =>
      value?['entity'] == entity;

  static Map<String, dynamic> fromJournal(Map journal) => {
        'entity': entity,
        'version': version,
        'operationId': journal['operationId'],
        'userId': journal['userId'],
        'uuid': journal['accountUuid'],
        'accountBefore': journal['beforeAccount'],
        'accountAfter': journal['afterAccount'],
        'beforeTransaction': journal['beforeTransaction'],
        'afterTransaction': journal['afterTransaction'],
      };

  static dynamic _canonical(dynamic value, {String? key}) {
    if (value is Map) {
      final data = <String, dynamic>{...Map<String, dynamic>.from(value)};
      if (data.containsKey('currentBalance') && data.containsKey('uuid')) {
        data['syncGeneration'] ??= data['uuid'];
        data['schemaVersion'] ??= 1;
        data['goalAvailability'] ??= 'availableNow';
        data['archived'] ??= false;
        for (final field in ['availableOn', 'note', 'deletedAt']) {
          data.putIfAbsent(field, () => null);
        }
      } else if (data.containsKey('accountUuid') &&
          data.containsKey('goalUuid') &&
          data.containsKey('amount')) {
        data['schemaVersion'] ??= 1;
        for (final field in [
          'note',
          'deletedAt',
          'goalOccurrenceKey',
          'accountName'
        ]) {
          data.putIfAbsent(field, () => null);
        }
      }
      final keys = data.keys.toList()..sort();
      return {
        for (final k in keys)
          if (!const {
            'id',
            'accountId',
            'ledgerOperationId',
            'ledgerProtocolVersion',
            'ledgerBootstrapId',
            'ledgerBootstrapPending',
            'restoreId'
          }.contains(k))
            k: _canonical(data[k], key: k)
      };
    }
    if (value is List) return value.map((v) => _canonical(v)).toList();
    // Firestore may return an integral amount as int while model JSON uses
    // double. All supported balances/amounts are below the exact integer limit.
    if (value is num) return value.toDouble();
    if (value is String &&
        const {
          'created_at',
          'updated_at',
          'date',
          'deletedAt',
          'availableOn',
        }.contains(key)) {
      return DateTime.tryParse(value)?.millisecondsSinceEpoch ?? value;
    }
    return value;
  }

  static bool same(Map? left, Map? right) =>
      jsonEncode(_canonical(left)) == jsonEncode(_canonical(right));

  static double _balance(Map account) {
    final value = account['currentBalance'];
    if (value is! num || !value.isFinite || value < 0 || value > 999999999999) {
      throw StateError('The account balance is invalid.');
    }
    return value.toDouble();
  }

  static double _effect(Map? tx, String accountUuid) {
    if (tx == null) return 0;
    if (tx['uuid'] is! String ||
        tx['accountUuid'] != accountUuid ||
        tx['amount'] is! num ||
        !(tx['amount'] as num).isFinite ||
        (tx['amount'] as num) <= 0 ||
        !const ['credit', 'debit'].contains(tx['transactionType']) ||
        tx['schemaVersion'] is! int) {
      throw StateError('The financial operation has an invalid transaction.');
    }
    if (tx['deletedAt'] != null) return 0;
    return LedgerMath.accountEffect(
        transactionType: tx['transactionType'],
        amount: (tx['amount'] as num).toDouble(),
        schemaVersion: tx['schemaVersion']);
  }

  static void validate(Map intent, String? ownerUid) {
    if (!isOperation(intent) ||
        intent['version'] != version ||
        intent['userId'] != ownerUid ||
        intent['operationId'] is! String ||
        (intent['operationId'] as String).isEmpty ||
        intent['uuid'] is! String ||
        intent['accountBefore'] is! Map ||
        intent['accountAfter'] is! Map) {
      throw StateError('The financial operation owner or version is invalid.');
    }
    final before = intent['accountBefore'] as Map;
    final after = intent['accountAfter'] as Map;
    final uuid = intent['uuid'] as String;
    if (uuid.isEmpty ||
        before['uuid'] != uuid ||
        after['uuid'] != uuid ||
        before['syncGeneration'] != after['syncGeneration']) {
      throw StateError('The financial operation account changed.');
    }
    final delta = LedgerMath.subtractAmounts(_balance(after), _balance(before));
    final oldTx = intent['beforeTransaction'];
    final newTx = intent['afterTransaction'];
    if ((oldTx != null && oldTx is! Map) ||
        (newTx != null && newTx is! Map) ||
        (oldTx != null && (newTx == null || oldTx['uuid'] != newTx['uuid']))) {
      throw StateError('The financial operation transaction changed.');
    }
    if (newTx != null &&
        delta !=
            LedgerMath.subtractAmounts(
                _effect(newTx, uuid), _effect(oldTx, uuid))) {
      throw StateError('The journal balance does not match its ledger effect.');
    }
  }

  static FinancialSyncResolution resolve(
    Map intent, {
    required String ownerUid,
    required Map<String, dynamic> remoteAccount,
    required Map<String, dynamic>? remoteTransaction,
    Map<String, dynamic>? existingEvent,
  }) {
    validate(intent, ownerUid);
    final before = Map<String, dynamic>.from(intent['accountBefore']);
    final after = Map<String, dynamic>.from(intent['accountAfter']);
    final uuid = intent['uuid'] as String;
    // A historical receipt is not authority to acknowledge a write against a
    // replacement dataset, even when the operation was applied in the old one.
    if (remoteAccount['uuid'] != uuid ||
        (remoteAccount['syncGeneration'] ?? uuid) !=
            (before['syncGeneration'] ?? uuid)) {
      throw FinancialSyncRevisionConflict(
          'This account was replaced. Reconcile pending finance first.');
    }
    if (existingEvent != null) {
      if (existingEvent['financialOperationVersion'] != version ||
          !same(existingEvent['intent'] as Map?, intent)) {
        throw StateError('The financial operation identity was reused.');
      }
      return FinancialSyncResolution(
          remoteAccount, remoteTransaction, existingEvent,
          alreadyApplied: true);
    }
    if (remoteAccount['ledgerBootstrapPending'] == true) {
      throw StateError(
          'Initial account sync is still pending. Reconnect and retry.');
    }
    final oldTx = intent['beforeTransaction'] as Map?;
    final newTx = intent['afterTransaction'] as Map?;
    if (newTx != null) {
      if (!same(remoteTransaction, oldTx)) {
        throw FinancialSyncRevisionConflict(
            'This transaction changed on another device. Sync requires review.');
      }
      if (remoteAccount['deletedAt'] != null ||
          (remoteAccount['archived'] == true && newTx['deletedAt'] == null)) {
        throw FinancialSyncRevisionConflict(
            'The cloud account is unavailable for this transaction.');
      }
    } else {
      // A manual reconciliation is an absolute user choice. Do not silently
      // reinterpret it as a delta against unseen concurrent activity.
      if (!same(remoteAccount, before)) {
        throw FinancialSyncRevisionConflict(
            'This account changed on another device. Review the update again.');
      }
    }
    final balance = _balance(remoteAccount);
    final nextBalance = LedgerMath.addAmounts(
        balance, LedgerMath.subtractAmounts(_balance(after), _balance(before)));
    final next = <String, dynamic>{
      ...remoteAccount,
      if (newTx == null) ...after,
      'currentBalance': nextBalance,
      'syncGeneration': remoteAccount['syncGeneration'] ?? uuid,
      'ledgerProtocolVersion': version,
      'ledgerOperationId': intent['operationId'],
    };
    try {
      _balance(next);
    } on StateError {
      throw FinancialSyncRevisionConflict(
          'The cloud balance cannot cover this change.');
    }
    final remoteTime = DateTime.parse(remoteAccount['updated_at']);
    final intentTime = DateTime.parse(after['updated_at']);
    next['updated_at'] = (intentTime.isAfter(remoteTime)
            ? intentTime
            : remoteTime.add(const Duration(milliseconds: 1)))
        .toIso8601String();
    final tx = newTx == null
        ? null
        : <String, dynamic>{
            ...Map<String, dynamic>.from(newTx),
            'ledgerProtocolVersion': version,
            'ledgerOperationId': intent['operationId'],
          };
    return FinancialSyncResolution(next, tx, {
      'uuid': intent['operationId'],
      'accountUuid': uuid,
      'previousBalance': balance,
      'newBalance': nextBalance,
      'financialOperationVersion': version,
      'intent': jsonDecode(jsonEncode(intent)),
      'reason': newTx == null ? 'manualReconciliation' : 'ledgerMutation',
      'createdAt': after['updated_at'],
      'updatedAt': next['updated_at'],
      'schemaVersion': 3,
    });
  }
}

class FinancialSyncResolution {
  const FinancialSyncResolution(this.account, this.transaction, this.event,
      {this.alreadyApplied = false});
  final Map<String, dynamic> account;
  final Map<String, dynamic>? transaction;
  final Map<String, dynamic> event;
  final bool alreadyApplied;
}
