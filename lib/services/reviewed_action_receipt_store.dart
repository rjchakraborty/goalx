import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';

import '../modules/ai_chatbot/models/chatbot_action.dart';
import 'finance_owner_guard.dart';
import '../data/local/hive/hive_initializer.dart';
import 'reviewed_goal_update.dart';
import 'reviewed_goal_update_journal.dart';
import 'reviewed_preference_update.dart';
import 'reviewed_record_update.dart';

class ReviewedActionOrigin {
  const ReviewedActionOrigin({
    required this.ownerUid,
    required this.conversationId,
    required this.messageStorageId,
  });

  final String ownerUid;
  final String conversationId;
  final String messageStorageId;

  String operationId(int rawActionIndex) {
    if (ownerUid.trim().isEmpty ||
        conversationId.trim().isEmpty ||
        messageStorageId.trim().isEmpty ||
        rawActionIndex < 0) {
      throw ArgumentError('A reviewed action requires its complete origin.');
    }
    return sha256
        .convert(utf8.encode(jsonEncode([
          'goalx-reviewed-action-v1',
          ownerUid,
          conversationId,
          messageStorageId,
          rawActionIndex,
        ])))
        .toString();
  }
}

enum ReviewedActionState {
  prepared,
  committed,
  notApplied,
  uncertain,
  invalidated
}

class ReviewedActionReceipt {
  ReviewedActionReceipt._(Map<String, dynamic> fields)
      : _fields = Map<String, dynamic>.unmodifiable(
            jsonDecode(jsonEncode(fields)) as Map<String, dynamic>);

  final Map<String, dynamic> _fields;
  String get operationId => _fields['operationId'] as String;
  String get payloadHash => _fields['payloadHash'] as String;
  String get targetUuid => _fields['targetUuid'] as String;
  bool get attemptStarted => _fields['attemptStarted'] as bool;
  Map<String, dynamic>? get mutationPlan {
    final plan = _fields['mutationPlan'];
    return plan == null
        ? null
        : jsonDecode(jsonEncode(plan)) as Map<String, dynamic>;
  }

  ReviewedActionState get state => ReviewedActionState.values
      .singleWhere((state) => state.name == _fields['state']);
  Map<String, dynamic> toMap() =>
      jsonDecode(jsonEncode(_fields)) as Map<String, dynamic>;
}

/// Durable local replay decisions. This is not cross-device write authority.
/// The executor must reconcile prepared outcomes with the actual entity/journal
/// before deciding whether a mutation can run again.
class ReviewedActionReceiptStore {
  ReviewedActionReceiptStore({
    required Box<Map> box,
    required FinanceOwnerGuard ownerGuard,
  })  : _box = box,
        _ownerGuard = ownerGuard;

  final Box<Map> _box;
  final FinanceOwnerGuard _ownerGuard;
  FinanceOwnerGuard get mutationOwnerGuard => _ownerGuard;

  static Future<ReviewedActionReceiptStore> forActiveSession() async {
    await HiveInitializer.instance.init();
    await ReviewedGoalUpdateJournal.recoverActive();
    return ReviewedActionReceiptStore(
      box: HiveInitializer.instance.reviewedActionReceiptBox,
      ownerGuard: FinanceOwnerGuard.instance,
    );
  }

  ReviewedActionCommit commitFor({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required ReviewedActionReceipt receipt,
  }) {
    if (receipt.operationId != origin.operationId(rawActionIndex)) {
      throw StateError('The action receipt belongs to another origin.');
    }
    return ReviewedActionCommit._(
      store: this,
      origin: origin,
      rawActionIndex: rawActionIndex,
      payloadHash: receipt.payloadHash,
      targetUuid: receipt.targetUuid,
      mutationPlan: receipt.mutationPlan,
      retryOfNotApplied: receipt.state == ReviewedActionState.notApplied,
    );
  }

  Future<ReviewedActionReceipt?> verifyJournal(Map journal) async {
    final raw = journal['reviewedAction'];
    if (raw == null) return null;
    if (raw is! Map ||
        raw['ownerUid'] is! String ||
        raw['conversationId'] is! String ||
        raw['messageStorageId'] is! String ||
        raw['rawActionIndex'] is! int ||
        raw['payloadHash'] is! String) {
      throw StateError('The action journal needs recovery.');
    }
    final origin = ReviewedActionOrigin(
      ownerUid: raw['ownerUid'] as String,
      conversationId: raw['conversationId'] as String,
      messageStorageId: raw['messageStorageId'] as String,
    );
    final receipt = await read(origin, raw['rawActionIndex'] as int);
    if (receipt == null ||
        receipt.payloadHash != raw['payloadHash'] ||
        receipt.targetUuid !=
            journal[journal['kind'] == 'account'
                ? 'accountUuid'
                : 'transactionUuid'] ||
        (journal['kind'] == 'account' &&
            receipt.toMap()['actionType'] != 'update_account') ||
        receipt.state == ReviewedActionState.invalidated) {
      throw StateError('No matching action receipt exists for this journal.');
    }
    return receipt;
  }

  Future<void> settleJournal(Map journal, ReviewedActionState state) async {
    final receipt = await verifyJournal(journal);
    if (receipt == null) return;
    final raw = journal['reviewedAction'] as Map;
    await recordOutcome(
      origin: ReviewedActionOrigin(
        ownerUid: raw['ownerUid'] as String,
        conversationId: raw['conversationId'] as String,
        messageStorageId: raw['messageStorageId'] as String,
      ),
      rawActionIndex: raw['rawActionIndex'] as int,
      payloadHash: raw['payloadHash'] as String,
      state: state,
    );
  }

  // Multiple callers sharing one box must not overwrite a prepared payload
  // between its read and put. Expando does not retain closed test/session boxes.
  static final Expando<Future<void>> _tails = Expando<Future<void>>();
  static final Object _leaseKey = Object();

  /// Shares the action queue with destructive finance replacement. The caller
  /// must retain its finance-owner lease for this entire operation.
  static Future<T> runDatasetReplacement<T>(
      Box<Map> box, Future<T> Function() operation) {
    final inherited = Zone.current[_leaseKey] as _ReceiptLease?;
    if (inherited != null &&
        inherited.active &&
        identical(inherited.box, box)) {
      if (!inherited.replacingDataset) {
        throw StateError(
            'Finish the reviewed action before replacing finance.');
      }
      return operation();
    }
    final previous = _tails[box] ?? Future<void>.value();
    final next = previous.then((_) async {
      final lease = _ReceiptLease(box, replacingDataset: true);
      try {
        return await runZoned(operation, zoneValues: {_leaseKey: lease});
      } finally {
        lease.active = false;
      }
    });
    _tails[box] =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  static Future<void> invalidateForDatasetReplacement(Box<Map> box) async {
    final lease = Zone.current[_leaseKey] as _ReceiptLease?;
    if (lease == null ||
        !lease.active ||
        !lease.replacingDataset ||
        !identical(lease.box, box)) {
      throw StateError('Finance replacement requires the action queue.');
    }
    final updates = _replacementUpdates(box);
    // Keep tombstones before any finance is cleared. A failed replacement must
    // restore its captured receipts alongside the previous financial dataset.
    await box.putAll(updates);
    await box.flush();
  }

  static void assertDatasetReplacementSafe(Box<Map> box) {
    _replacementUpdates(box);
  }

  static Map<dynamic, Map> _replacementUpdates(Box<Map> box) {
    final updates = <dynamic, Map>{};
    for (final key in box.keys.toList()) {
      final raw = box.get(key)!;
      if (raw['ownerUid'] is! String ||
          raw['conversationId'] is! String ||
          raw['messageStorageId'] is! String ||
          raw['rawActionIndex'] is! int) {
        throw StateError('Reviewed action receipt needs recovery.');
      }
      final origin = ReviewedActionOrigin(
        ownerUid: raw['ownerUid'] as String,
        conversationId: raw['conversationId'] as String,
        messageStorageId: raw['messageStorageId'] as String,
      );
      final index = raw['rawActionIndex'] as int;
      if (key != origin.operationId(index)) {
        throw StateError('Reviewed action receipt needs recovery.');
      }
      final receipt = _readFromBox(box, origin, index)!;
      if (receipt.state == ReviewedActionState.uncertain ||
          (receipt.state == ReviewedActionState.prepared &&
              receipt.attemptStarted)) {
        throw StateError(
            'Recover the reviewed action before replacing finance.');
      }
      updates[key] = {
        ...receipt.toMap(),
        'state': ReviewedActionState.invalidated.name
      };
    }
    return updates;
  }

  Future<T> runFinancialExclusive<T>(
          ReviewedActionOrigin origin, Future<T> Function() operation) =>
      runExclusive(origin, operation);

  Future<T> runExclusive<T>(
          ReviewedActionOrigin origin, Future<T> Function() operation) =>
      _ownerGuard.runFinancialOwned(
          origin.ownerUid, () => _owned(origin, operation));

  Future<T> _owned<T>(
      ReviewedActionOrigin origin, Future<T> Function() operation) {
    final inherited = Zone.current[_leaseKey] as _ReceiptLease?;
    if (inherited != null &&
        inherited.active &&
        identical(inherited.box, _box)) {
      return _ownerGuard.runOwned(origin.ownerUid, operation);
    }
    final previous = _tails[_box] ?? Future<void>.value();
    final next = previous.then(
      (_) => _ownerGuard.runOwned(origin.ownerUid, () async {
        final lease = _ReceiptLease(_box);
        try {
          return await runZoned(operation, zoneValues: {_leaseKey: lease});
        } finally {
          lease.active = false;
        }
      }),
    );
    _tails[_box] =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  static String hashAction(ChatbotAction action) => sha256
      .convert(utf8.encode(jsonEncode({
        'type': action.typeName,
        'payload': _canonical(action.payload),
      })))
      .toString();

  /// Navigation metadata only: never authorizes another mutation.
  Future<List<Map<String, dynamic>>> committedViewTargets(
          ReviewedActionOrigin origin, List<IndexedChatbotAction> entries) =>
      _owned(origin, () async {
        final targets = <Map<String, dynamic>>[];
        for (final entry in entries) {
          final kind = viewTargetKind(entry.action.type);
          if (kind == null) continue;
          final receipt = _read(origin, entry.rawActionIndex);
          if (receipt == null) continue; // A review applied on another device.
          if (receipt.state != ReviewedActionState.committed ||
              receipt.payloadHash != hashAction(entry.action)) {
            throw StateError('The saved action is unavailable.');
          }
          targets.add({
            'rawActionIndex': entry.rawActionIndex,
            'actionHash': receipt.payloadHash,
            'kind': kind,
            'uuid': receipt.targetUuid,
          });
        }
        return targets;
      });

  static String? viewTargetKind(ChatbotActionType type) => switch (type) {
        ChatbotActionType.createGoal || ChatbotActionType.updateGoal => 'goal',
        ChatbotActionType.createAccount ||
        ChatbotActionType.updateAccount =>
          'account',
        _ => null,
      };

  /// Accept only targets tied to an original applied action. Resolve UUIDs
  /// against the current owner's finance snapshot before opening any page.
  static List<Map<String, dynamic>> validatedViewTargets(
      ReviewedActionOrigin origin,
      List<IndexedChatbotAction> entries,
      Object? raw) {
    origin.operationId(0);
    final targets = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final entry in entries) {
      final kind = viewTargetKind(entry.action.type);
      if (kind == null) continue;
      final matches = (raw is List ? raw : const [])
          .whereType<Map>()
          .where((target) =>
              target['rawActionIndex'] == entry.rawActionIndex &&
              target['actionHash'] == hashAction(entry.action) &&
              target['kind'] == kind &&
              target['uuid'] is String &&
              (target['uuid'] as String).trim().isNotEmpty &&
              !(target['uuid'] as String).contains('/'))
          .toList();
      String? uuid;
      if (matches.length == 1) {
        uuid = matches.single['uuid'] as String;
      } else if (matches.isEmpty &&
          (entry.action.type == ChatbotActionType.createGoal ||
              entry.action.type == ChatbotActionType.createAccount)) {
        // Existing creation receipts already use this origin-derived UUID.
        uuid =
            _targetUuid(entry.action, origin.operationId(entry.rawActionIndex));
      }
      // A mixed review must not silently open only its recoverable subset.
      if (uuid == null) return const [];
      if (seen.add('$kind:$uuid')) {
        targets.add({'kind': kind, 'uuid': uuid});
      }
    }
    return targets;
  }

  /// Hive stores dates at millisecond precision and assigns local integer IDs.
  /// Those representation differences must not change stable finance identity.
  static bool sameEntity(Map actual, Map expected) {
    Map comparable(Map source) => {
          for (final entry in source.entries)
            if (!{'id', 'accountId', 'updated_at'}.contains(entry.key))
              entry.key: entry.value is String &&
                      (entry.key.toString().endsWith('Date') ||
                          entry.key.toString().endsWith('At') ||
                          entry.key == 'date' ||
                          entry.key == 'created_at') &&
                      DateTime.tryParse(entry.value as String) != null
                  ? DateTime.parse(entry.value as String).millisecondsSinceEpoch
                  : entry.value,
        };
    return _hashPlan(comparable(actual)) == _hashPlan(comparable(expected));
  }

  static dynamic _canonical(dynamic value) {
    if (value == null || value is String || value is bool) return value;
    if (value is num) {
      if (!value.isFinite) {
        throw ArgumentError('Action numbers must be finite.');
      }
      if (value.abs() <= 9007199254740991 &&
          value == value.truncateToDouble()) {
        return value.toInt();
      }
      return value;
    }
    if (value is List) return value.map(_canonical).toList();
    if (value is Map && value.keys.every((key) => key is String)) {
      final keys = value.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: _canonical(value[key])};
    }
    throw ArgumentError('Action payload must contain JSON values.');
  }

  ReviewedActionReceipt? _read(ReviewedActionOrigin origin, int index) =>
      _readFromBox(_box, origin, index);

  static ReviewedActionReceipt? _readFromBox(
      Box<Map> box, ReviewedActionOrigin origin, int index) {
    final id = origin.operationId(index);
    final raw = box.get(id);
    if (raw == null) return null;
    final fields = Map<String, dynamic>.from(raw);
    if (fields['version'] != 1 ||
        fields['operationId'] != id ||
        fields['ownerUid'] != origin.ownerUid ||
        fields['conversationId'] != origin.conversationId ||
        fields['messageStorageId'] != origin.messageStorageId ||
        fields['rawActionIndex'] != index ||
        fields['payloadHash'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(fields['payloadHash'] as String) ||
        fields['payload'] is! Map ||
        fields['attemptStarted'] is! bool ||
        !ReviewedActionState.values
            .any((state) => state.name == fields['state'])) {
      throw StateError('Reviewed action receipt needs recovery.');
    }
    final action = ChatbotAction.fromJson({
      'type': fields['actionType'],
      'payload': fields['payload'],
    });
    final expectedTarget = _targetUuid(action, id,
        binding: (fields['goalBinding'] ?? fields['recordBinding']) as Map?);
    if (action.type == ChatbotActionType.updateGoal &&
        (fields['goalBinding']['ownerUid'] != origin.ownerUid ||
            fields['goalBinding']['conversationId'] != origin.conversationId)) {
      throw StateError('The reviewed goal binding belongs to another origin.');
    }
    if (isReviewedRecordAction(action) &&
        (fields['recordBinding'] is! Map ||
            fields['recordBinding']['ownerUid'] != origin.ownerUid ||
            fields['recordBinding']['conversationId'] !=
                origin.conversationId)) {
      throw StateError(
          'The reviewed record binding belongs to another origin.');
    }
    if (fields['payloadHash'] != hashAction(action) ||
        fields['targetUuid'] != expectedTarget) {
      throw StateError('Reviewed action receipt content changed.');
    }
    final plan = fields['mutationPlan'];
    if ((plan == null && fields['mutationPlanHash'] != null) ||
        (plan != null &&
            (plan is! Map || fields['mutationPlanHash'] != _hashPlan(plan)))) {
      throw StateError('Reviewed mutation plan changed.');
    }
    return ReviewedActionReceipt._(fields);
  }

  static String _targetUuid(ChatbotAction action, String operationId,
      {Map? binding}) {
    if (isReviewedRecordAction(action)) {
      if (binding == null ||
          binding['targetUuid'] is! String ||
          (binding['targetUuid'] as String).isEmpty ||
          binding['actionHash'] != hashAction(action)) {
        throw StateError('A current record binding is required.');
      }
      return binding['targetUuid'] as String;
    }
    if (action.type == ChatbotActionType.updateGoal) {
      if (binding == null ||
          binding['contractVersion'] != 2 ||
          binding['goalUuid'] is! String ||
          (binding['goalUuid'] as String).isEmpty ||
          binding['actionHash'] != hashAction(action) ||
          binding['goalRef'] != action.payload['goalRef']) {
        throw StateError('A trusted existing-goal binding is required.');
      }
      return binding['goalUuid'] as String;
    }
    if (action.type == ChatbotActionType.updateTransaction) {
      final target =
          (action.payload['transactionUuid'] ?? '').toString().trim();
      if (target.isEmpty) {
        throw StateError('Missing reviewed transaction UUID.');
      }
      return target;
    }
    return const Uuid().v5(Namespace.url.value, 'goalx/action/$operationId');
  }

  static String _hashPlan(Map plan) =>
      sha256.convert(utf8.encode(jsonEncode(_canonical(plan)))).toString();

  Future<ReviewedActionReceipt> savePlan({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required String payloadHash,
    required Map<String, dynamic> mutationPlan,
  }) =>
      _owned(origin, () async {
        final receipt = _read(origin, rawActionIndex);
        if (receipt == null ||
            receipt.payloadHash != payloadHash ||
            (receipt.state != ReviewedActionState.prepared &&
                receipt.state != ReviewedActionState.notApplied)) {
          throw StateError(
              'The reviewed action cannot accept a mutation plan.');
        }
        final hash = _hashPlan(mutationPlan);
        if (receipt.mutationPlan != null) {
          if (receipt.toMap()['mutationPlanHash'] != hash) {
            throw StateError('The prepared mutation plan cannot be replaced.');
          }
          return receipt;
        }
        if (receipt.attemptStarted) {
          throw StateError(
              'An attempted action has no recoverable mutation plan.');
        }
        final next = ReviewedActionReceipt._({
          ...receipt.toMap(),
          'mutationPlan': _canonical(mutationPlan),
          'mutationPlanHash': hash
        });
        await _box.put(receipt.operationId, next.toMap());
        await _box.flush();
        return next;
      });

  Future<ReviewedActionReceipt> beginAttempt({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required String payloadHash,
  }) =>
      _owned(origin, () async {
        final receipt = _read(origin, rawActionIndex);
        if (receipt == null ||
            receipt.payloadHash != payloadHash ||
            receipt.mutationPlan == null ||
            (receipt.state != ReviewedActionState.notApplied &&
                (receipt.state != ReviewedActionState.prepared ||
                    receipt.attemptStarted))) {
          throw StateError('Reconcile this action before another attempt.');
        }
        final next = ReviewedActionReceipt._({
          ...receipt.toMap(),
          'state': ReviewedActionState.prepared.name,
          'attemptStarted': true
        });
        await _box.put(receipt.operationId, next.toMap());
        await _box.flush();
        return next;
      });

  Future<ReviewedActionReceipt?> read(ReviewedActionOrigin origin, int index) =>
      _owned(origin, () async => _read(origin, index));

  Future<bool> hasCommittedReview(
          ReviewedActionOrigin origin, List<IndexedChatbotAction> entries) =>
      _owned(
          origin,
          () async =>
              entries.isNotEmpty &&
              entries.every((entry) {
                final receipt = _read(origin, entry.rawActionIndex);
                return receipt?.state == ReviewedActionState.committed &&
                    receipt?.payloadHash == hashAction(entry.action);
              }));

  Future<void> prepareRecordProposal(
          {required ReviewedActionOrigin origin,
          required ChatbotAction action,
          required ReviewedRecordUpdate update,
          required bool Function() isCurrent}) =>
      runFinancialExclusive(origin, () async {
        if (!isCurrent() ||
            update.binding['ownerUid'] != origin.ownerUid ||
            update.binding['conversationId'] != origin.conversationId ||
            update.binding['ownerEpoch'] != _ownerGuard.sessionEpoch ||
            update.actionHash != hashAction(action)) {
          throw StateError('This record review changed.');
        }
        final existing = _read(origin, 0);
        if (existing != null) {
          if (existing.payloadHash != update.actionHash ||
              existing.state == ReviewedActionState.invalidated) {
            throw StateError('The original record proposal changed.');
          }
        } else {
          final id = origin.operationId(0);
          await _box.put(id, {
            'version': 1,
            'operationId': id,
            'ownerUid': origin.ownerUid,
            'conversationId': origin.conversationId,
            'messageStorageId': origin.messageStorageId,
            'rawActionIndex': 0,
            'payloadHash': update.actionHash,
            'actionType': action.typeName,
            'payload': _canonical(action.payload),
            'recordBinding': update.binding,
            'targetUuid': _targetUuid(action, id, binding: update.binding),
            'attemptStarted': false,
            'state': 'prepared'
          });
          await _box.flush();
        }
        if (_read(origin, 0)!.mutationPlan == null) {
          await savePlan(
              origin: origin,
              rawActionIndex: 0,
              payloadHash: update.actionHash,
              mutationPlan: update.plan);
        }
        if (!isCurrent()) throw StateError('This conversation changed.');
      });

  Future<void> preparePreferenceProposal(
          {required ReviewedActionOrigin origin,
          required ChatbotAction action,
          required bool Function() isCurrent}) =>
      runFinancialExclusive(origin, () async {
        if (!isCurrent()) throw StateError('This conversation changed.');
        final receipt =
            await prepare(origin: origin, rawActionIndex: 0, action: action);
        if (receipt.state == ReviewedActionState.invalidated) {
          throw StateError('This settings proposal needs a new review.');
        }
        if (receipt.mutationPlan == null) {
          final update = ReviewedPreferenceUpdate.prepare(
              action: action, origin: origin, rawActionIndex: 0);
          await savePlan(
              origin: origin,
              rawActionIndex: 0,
              payloadHash: receipt.payloadHash,
              mutationPlan: update.plan);
        }
        if (!isCurrent()) throw StateError('This conversation changed.');
      });

  /// Remote presentation work holds neither the financial nor receipt lease.
  /// Revalidate the exact proof afterwards so owner/dataset replacement can
  /// proceed during an offline request without resurrecting invalidated state.
  /// Prepare private goal plans before publishing the original response.
  /// Retries reuse the durable plan and timestamp; this never starts Apply.
  Future<DateTime> prepareGoalProposals({
    required ReviewedActionOrigin origin,
    required List<ChatbotAction> actions,
    required Map<int, ReviewedGoalUpdate> updates,
    required bool Function() isCurrent,
  }) =>
      runFinancialExclusive(origin, () async {
        if (updates.isEmpty ||
            actions
                    .where((a) => a.type == ChatbotActionType.updateGoal)
                    .length !=
                updates.length ||
            updates.keys.any((index) =>
                index < 0 ||
                index >= actions.length ||
                actions[index].type != ChatbotActionType.updateGoal ||
                updates[index]!.actionHash != hashAction(actions[index]))) {
          throw StateError(
              'The original goal proposals could not be verified.');
        }
        DateTime? timestamp;
        for (final entry in updates.entries) {
          if (!isCurrent()) throw StateError('This conversation changed.');
          final receipt = await prepare(
              origin: origin,
              rawActionIndex: entry.key,
              action: actions[entry.key],
              goalUpdate: entry.value);
          if (receipt.state == ReviewedActionState.invalidated ||
              receipt.targetUuid != entry.value.targetUuid) {
            throw StateError('The original goal proposal needs a new review.');
          }
          if (!isCurrent()) throw StateError('This conversation changed.');
          if (receipt.mutationPlan == null) {
            await savePlan(
                origin: origin,
                rawActionIndex: entry.key,
                payloadHash: receipt.payloadHash,
                mutationPlan:
                    entry.value.freezeForOperation(receipt.operationId));
          }
          if (!isCurrent()) throw StateError('This conversation changed.');
          final frozen = (await read(origin, entry.key))!.mutationPlan!;
          timestamp ??= DateTime.parse(frozen['asOf'] as String);
        }
        if (!isCurrent()) throw StateError('This conversation changed.');
        return timestamp!;
      });

  /// Persist only a prepared destination plan after portable evidence validation.
  Future<ReviewedActionReceipt> preparePortableGoalProposal({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required ChatbotAction action,
    required ReviewedGoalUpdate update,
    required bool Function() isCurrent,
  }) => runFinancialExclusive(origin, () async {
    final binding = update.binding;
    if (!isCurrent() || binding['ownerUid'] != origin.ownerUid ||
        binding['conversationId'] != origin.conversationId ||
        binding['ownerEpoch'] != _ownerGuard.sessionEpoch ||
        binding['actionHash'] != hashAction(action)) {
      throw StateError('This conversation changed.');
    }
    final receipt = await prepare(origin: origin, rawActionIndex: rawActionIndex,
        action: action, goalUpdate: update);
    if (!isCurrent() || receipt.attemptStarted ||
        receipt.state != ReviewedActionState.prepared ||
        receipt.targetUuid != update.targetUuid) {
      throw StateError('The original goal proposal needs recovery.');
    }
    final plan = update.freezeForOperation(receipt.operationId);
    if (receipt.mutationPlan == null) {
      // Preparation may have stopped before its plan was saved in an earlier
      // session. Rebind only an unattempted, prepared receipt, atomically with
      // its validated destination plan; never transfer execution authority.
      final saved = ReviewedActionReceipt._({
        ...receipt.toMap(),
        'goalBinding': binding,
        'mutationPlan': _canonical(plan),
        'mutationPlanHash': _hashPlan(plan),
      });
      await _box.put(receipt.operationId, saved.toMap());
      await _box.flush();
      return saved;
    }
    return savePlan(origin: origin, rawActionIndex: rawActionIndex,
        payloadHash: receipt.payloadHash,
        mutationPlan: plan);
  });

  /// Derive presentation from every original action's durable local proof.
  /// Legacy reviews still require their saved acknowledgment.
  Future<({bool applied, bool needsAcknowledgment})> reviewState({
    required ReviewedActionOrigin origin,
    required List<IndexedChatbotAction> entries,
    int? reviewedActionContractVersion,
  }) =>
      _owned(origin, () async {
        if (entries.isEmpty ||
            entries.map((e) => e.rawActionIndex).toSet().length !=
                entries.length) {
          return (applied: false, needsAcknowledgment: false);
        }
        final localGoalProof =
            const [2, 3].contains(reviewedActionContractVersion) &&
                entries.any((e) =>
                    e.action.type == ChatbotActionType.updateGoal ||
                    reviewedActionContractVersion == 3 &&
                        const {
                          ChatbotActionType.updatePreferences,
                          ChatbotActionType.updateAccount,
                          ChatbotActionType.deleteTransaction
                        }.contains(e.action.type) ||
                    reviewedActionContractVersion == 3 &&
                        isReviewedRecordAction(e.action));
        var needsAcknowledgment = false;
        for (final entry in entries) {
          final receipt = _read(origin, entry.rawActionIndex);
          if (receipt == null ||
              receipt.state != ReviewedActionState.committed ||
              receipt.payloadHash != hashAction(entry.action)) {
            return (applied: false, needsAcknowledgment: false);
          }
          if (receipt.toMap()['reviewAcknowledged'] != true) {
            if (!localGoalProof) {
              return (applied: false, needsAcknowledgment: false);
            }
            needsAcknowledgment = true;
          }
        }
        return (applied: true, needsAcknowledgment: needsAcknowledgment);
      });

  Future<void> acknowledgeReview({
    required ReviewedActionOrigin origin,
    required List<IndexedChatbotAction> entries,
    required Future<void> Function() saveMarker,
  }) async {
    final committed = await _owned(origin, () async {
      if (entries.isEmpty ||
          entries.map((entry) => entry.rawActionIndex).toSet().length !=
              entries.length) {
        throw StateError('A review requires unique original actions.');
      }
      final committed = <ReviewedActionReceipt>[];
      for (final entry in entries) {
        final receipt = _read(origin, entry.rawActionIndex);
        if (receipt == null ||
            receipt.state != ReviewedActionState.committed ||
            receipt.payloadHash != hashAction(entry.action)) {
          throw StateError('Finish saving every reviewed action first.');
        }
        committed.add(receipt);
      }
      return committed;
    });
    await saveMarker();
    await _owned(origin, () async {
      for (var index = 0; index < entries.length; index++) {
        final current = _read(origin, entries[index].rawActionIndex);
        final proof = committed[index];
        if (current == null ||
            current.state != ReviewedActionState.committed ||
            current.operationId != proof.operationId ||
            current.payloadHash != proof.payloadHash ||
            current.targetUuid != proof.targetUuid ||
            _hashPlan(current.mutationPlan ?? {}) !=
                _hashPlan(proof.mutationPlan ?? {})) {
          throw StateError(
              'The dataset changed while acknowledging its saved review.');
        }
      }
      await _box.putAll({
        for (final receipt in committed)
          receipt.operationId: {
            ...receipt.toMap(),
            'reviewAcknowledged': true,
          },
      });
      await _box.flush();
    });
  }

  Future<ReviewedActionReceipt> prepare({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required ChatbotAction action,
    ReviewedGoalUpdate? goalUpdate,
  }) =>
      _owned(origin, () async {
        final hash = hashAction(action);
        final existing = _read(origin, rawActionIndex);
        if (existing != null) {
          if (existing.payloadHash != hash) {
            throw StateError('The reviewed action changed after preparation.');
          }
          return existing;
        }
        final id = origin.operationId(rawActionIndex);
        final binding = goalUpdate?.binding;
        if (action.type == ChatbotActionType.updateGoal &&
            (binding == null ||
                binding['ownerUid'] != origin.ownerUid ||
                binding['conversationId'] != origin.conversationId ||
                binding['ownerEpoch'] != _ownerGuard.sessionEpoch ||
                binding['actionHash'] != hash)) {
          throw StateError(
              'The existing goal must be resolved before preparation.');
        }
        final receipt = ReviewedActionReceipt._({
          'version': 1,
          'operationId': id,
          'ownerUid': origin.ownerUid,
          'conversationId': origin.conversationId,
          'messageStorageId': origin.messageStorageId,
          'rawActionIndex': rawActionIndex,
          'payloadHash': hash,
          'actionType': action.typeName,
          'payload': _canonical(action.payload),
          'targetUuid': _targetUuid(action, id, binding: binding),
          if (binding != null) 'goalBinding': binding,
          'attemptStarted': false,
          'state': ReviewedActionState.prepared.name,
        });
        await _box.put(id, receipt.toMap());
        await _box.flush();
        return receipt;
      });

  Future<ReviewedActionReceipt> recordOutcome({
    required ReviewedActionOrigin origin,
    required int rawActionIndex,
    required String payloadHash,
    required ReviewedActionState state,
  }) =>
      _owned(origin, () async {
        final existing = _read(origin, rawActionIndex);
        if (existing == null || existing.payloadHash != payloadHash) {
          throw StateError('No matching prepared action exists.');
        }
        if (state == ReviewedActionState.prepared ||
            existing.state == ReviewedActionState.invalidated ||
            (existing.state == ReviewedActionState.committed &&
                state != ReviewedActionState.committed &&
                state != ReviewedActionState.invalidated)) {
          throw StateError('A durable action outcome cannot become retryable.');
        }
        final updated = ReviewedActionReceipt._({
          ...existing.toMap(),
          'state': state.name,
        });
        await _box.put(existing.operationId, updated.toMap());
        await _box.flush();
        return updated;
      });
}

/// Captured before a mutation; presentation code cannot acknowledge another
/// message or owner by reading mutable current selection after the write.
class ReviewedActionCommit {
  const ReviewedActionCommit._({
    required this.store,
    required this.origin,
    required this.rawActionIndex,
    required this.payloadHash,
    required this.targetUuid,
    required this.mutationPlan,
    required this.retryOfNotApplied,
  });

  final ReviewedActionReceiptStore store;
  final ReviewedActionOrigin origin;
  final int rawActionIndex;
  final String payloadHash;
  final String targetUuid;
  final Map<String, dynamic>? mutationPlan;
  final bool retryOfNotApplied;

  Future<void> verifyBeforeMutation(ChatbotActionType type) async {
    final receipt = await store.read(origin, rawActionIndex);
    if (receipt == null ||
        receipt.payloadHash != payloadHash ||
        receipt.targetUuid != targetUuid ||
        receipt.toMap()['actionType'] !=
            ChatbotAction(type: type, payload: const {}).typeName ||
        (receipt.mutationPlan == null
            ? mutationPlan != null
            : mutationPlan == null ||
                ReviewedActionReceiptStore._hashPlan(receipt.mutationPlan!) !=
                    ReviewedActionReceiptStore._hashPlan(mutationPlan!)) ||
        (receipt.state != ReviewedActionState.prepared &&
            receipt.state != ReviewedActionState.notApplied)) {
      throw StateError('This reviewed action cannot be replayed.');
    }
  }

  void verifyLedgerPlan(
      {required Map account,
      required Map goal,
      required Map transaction,
      Map? beforeTransaction}) {
    final plan = mutationPlan;
    if (plan == null || plan['version'] != 1) return;
    final expectedAccount = plan['accountBefore'];
    final expectedGoal = plan['goalBefore'];
    final expectedBefore = plan['transactionBefore'];
    final action = plan['action'];
    if (expectedAccount is! Map ||
        expectedGoal is! Map ||
        action is! Map ||
        action['payload'] is! Map ||
        !ReviewedActionReceiptStore.sameEntity(account, expectedAccount) ||
        !ReviewedActionReceiptStore.sameEntity(goal, expectedGoal) ||
        (expectedBefore == null
            ? beforeTransaction != null
            : expectedBefore is! Map ||
                beforeTransaction == null ||
                !ReviewedActionReceiptStore.sameEntity(
                    beforeTransaction, expectedBefore))) {
      throw StateError('Finance changed after this action was reviewed.');
    }
    final payload =
        plan['kind'] == 'recordUpdate' && action['type'] == 'update_transaction'
            ? plan['resolvedPayload'] as Map
            : action['payload'] as Map;
    if (action['type'] == 'delete_transaction') {
      final expected = Map<String, dynamic>.from(expectedBefore as Map);
      final actual = Map<String, dynamic>.from(transaction);
      actual['deletedAt'] = expected['deletedAt'];
      if (transaction['uuid'] != targetUuid ||
          transaction['deletedAt'] == null ||
          !ReviewedActionReceiptStore.sameEntity(actual, expected)) {
        throw StateError('The reviewed deletion changed.');
      }
      return;
    }
    final date = DateTime.tryParse(payload['date']?.toString() ?? '');
    final actualDate = DateTime.tryParse(transaction['date']?.toString() ?? '');
    if (transaction['uuid'] != targetUuid ||
        transaction['accountUuid'] != payload['accountUuid'] ||
        transaction['goalUuid'] != payload['goalUuid'] ||
        transaction['amount'] != payload['amount'] ||
        transaction['transactionType'] != payload['type'] ||
        date == null ||
        actualDate == null ||
        date.millisecondsSinceEpoch != actualDate.millisecondsSinceEpoch ||
        (transaction['note'] ?? '') != (payload['note'] ?? '')) {
      throw StateError('The reviewed transaction plan changed.');
    }
  }

  Map<String, dynamic> toJournal() => {
        'ownerUid': origin.ownerUid,
        'conversationId': origin.conversationId,
        'messageStorageId': origin.messageStorageId,
        'rawActionIndex': rawActionIndex,
        'payloadHash': payloadHash,
      };

  Future<void> settle(ReviewedActionState state) async {
    await store.recordOutcome(
      origin: origin,
      rawActionIndex: rawActionIndex,
      payloadHash: payloadHash,
      state: state,
    );
  }
}

class _ReceiptLease {
  _ReceiptLease(this.box, {this.replacingDataset = false});
  final Box<Map> box;
  final bool replacingDataset;
  bool active = true;
}
