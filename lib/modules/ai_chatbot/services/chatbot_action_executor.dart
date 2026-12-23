import 'dart:async';
import 'dart:convert';

import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/services/reviewed_preference_update.dart';
import 'package:goal_x/services/reviewed_record_update.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:get/get.dart';

class ActionEntityResolution<T> {
  const ActionEntityResolution._({this.value, this.error});

  final T? value;
  final String? error;

  bool get isResolved => value != null && error == null;

  const ActionEntityResolution.resolved(T value) : this._(value: value);
  const ActionEntityResolution.failure(String error) : this._(error: error);
}

class ChatbotActionEntityResolver {
  const ChatbotActionEntityResolver._();

  /// Bind transaction proposals before displaying a review. A goal title or an
  /// invented ID must never be presented as an existing transaction identity.
  static void requireCurrentTransactionTargets({
    required Iterable<ChatbotAction> actions,
    required Iterable<AccountTransaction> transactions,
    Iterable<Account> accounts = const [],
    Iterable<SavingsGoal> goals = const [],
  }) {
    for (final action in actions) {
      if (action.type == ChatbotActionType.addTransaction) {
        final payload = action.payload;
        void requireTarget<T>(Iterable<T> records,
            String Function(T) uuidOf, String Function(T) labelOf,
            bool Function(T) unavailable, String kind, String labelField) {
          final uuid = payload['${kind}Uuid'];
          final label = payload[labelField];
          if ((uuid != null && uuid is! String) ||
              (label != null && label is! String)) {
            throw StateError('This transaction target is invalid.');
          }
          final resolved = resolve<T>(
              candidates: records, uuidOf: uuidOf, labelOf: labelOf,
              requestedUuid: (uuid as String?) ?? '',
              requestedLabel: (label as String?) ?? '',
              entityName: kind, uuidField: '${kind}Uuid', labelField: labelField);
          if (!resolved.isResolved || unavailable(resolved.value as T) ||
              (label is String && label.trim().isNotEmpty &&
                  labelOf(resolved.value as T).trim().toLowerCase() !=
                      label.trim().toLowerCase())) {
            throw StateError('This proposal does not identify one current $kind.');
          }
        }
        requireTarget<Account>(accounts, (a) => a.uuid, (a) => a.name,
            (a) => a.deletedAt != null || a.archived, 'account', 'accountName');
        requireTarget<SavingsGoal>(goals, (g) => g.uuid, (g) => g.title ?? '',
            (g) => g.deletedAt != null || g.archived, 'goal', 'goalTitle');
        continue;
      }
      if (action.type != ChatbotActionType.updateTransaction ||
          isReviewedRecordAction(action)) continue;
      final uuid = action.payload['transactionUuid'];
      final matches = uuid is String && uuid.trim().isNotEmpty
          ? transactions.where((row) => row.uuid == uuid.trim()).toList()
          : <AccountTransaction>[];
      if (matches.length != 1 || matches.single.deletedAt != null) {
        throw StateError(
            'This proposal does not identify one current transaction. View your records and request a new change.');
      }
    }
  }

  static ActionEntityResolution<T> resolve<T>({
    required Iterable<T> candidates,
    required String Function(T) uuidOf,
    required String Function(T) labelOf,
    required String requestedUuid,
    required String requestedLabel,
    required String entityName,
    required String uuidField,
    required String labelField,
  }) {
    final uuid = requestedUuid.trim();
    final label = requestedLabel.trim();

    if (uuid.isNotEmpty) {
      final matches = candidates.where((item) => uuidOf(item) == uuid).toList();
      if (matches.length == 1) {
        return ActionEntityResolution<T>.resolved(matches.single);
      }
      if (matches.length > 1) {
        return ActionEntityResolution<T>.failure(
            'More than one $entityName has UUID "$uuid". Resolve the duplicate before applying this action.');
      }
      return ActionEntityResolution<T>.failure(
          'Could not find $entityName with UUID "$uuid".');
    }

    if (label.isEmpty) {
      return ActionEntityResolution<T>.failure(
          'Specify $uuidField or $labelField before applying this action.');
    }

    final normalizedLabel = label.toLowerCase();
    final matches = candidates
        .where((item) => labelOf(item).trim().toLowerCase() == normalizedLabel)
        .toList();
    if (matches.length == 1) {
      return ActionEntityResolution<T>.resolved(matches.single);
    }
    if (matches.length > 1) {
      return ActionEntityResolution<T>.failure(
          'More than one $entityName is named "$label". Select the exact $entityName before applying this action.');
    }
    return ActionEntityResolution<T>.failure(
        'Could not find $entityName named "$label".');
  }
}

class ChatbotActionExecutionResult {
  const ChatbotActionExecutionResult({
    required this.success,
    required this.message,
    this.details,
  });

  final bool success;
  final String message;
  final Map<String, dynamic>? details;

  factory ChatbotActionExecutionResult.success(String message,
      {Map<String, dynamic>? details}) {
    return ChatbotActionExecutionResult(
        success: true, message: message, details: details);
  }

  factory ChatbotActionExecutionResult.failure(String message,
      {Map<String, dynamic>? details}) {
    return ChatbotActionExecutionResult(
        success: false, message: message, details: details);
  }
}

/// Executes chatbot actions with validation and better error handling.
///
/// Key improvements:
/// - Validates ALL actions before executing ANY
/// - Provides detailed error messages
/// - Tracks successes for potential rollback
/// - Better logging for debugging
class ChatbotActionExecutor {
  /// Freeze resolved transaction targets before the user sees Review. Original
  /// action hashes remain the receipt identity; reopening never replaces a plan.
  Future<void> prepareTransactionsForReview({
    required List<IndexedChatbotAction> entries,
    required ReviewedActionOrigin origin,
    required bool Function() isCurrent,
    ReviewedActionReceiptStore? receiptStore,
  }) async {
    final store = receiptStore ?? await ReviewedActionReceiptStore.forActiveSession();
    await store.runFinancialExclusive(origin, () async {
      for (final entry in entries) {
        if (entry.action.type != ChatbotActionType.addTransaction) continue;
        if (!isCurrent()) throw StateError('This transaction review changed.');
        final receipt = await store.prepare(origin: origin,
            rawActionIndex: entry.rawActionIndex, action: entry.action);
        if (receipt.mutationPlan != null) continue;
        if (receipt.state != ReviewedActionState.prepared || receipt.attemptStarted) {
          throw StateError('Recover the original transaction before reviewing it.');
        }
        final plan = await _reviewedPlan(entry.action, receipt.targetUuid);
        if (!isCurrent()) throw StateError('This transaction review changed.');
        await store.savePlan(origin: origin, rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash, mutationPlan: plan);
      }
      if (!isCurrent()) throw StateError('This transaction review changed.');
    });
  }

  /// Durable review execution. A stopped batch keeps the original response
  /// indices and never infers an unapplied outcome from a missing UI marker.
  Future<ChatbotActionExecutionResult> executeReviewedBatch({
    required List<IndexedChatbotAction> entries,
    required ReviewedActionOrigin origin,
    ReviewedActionReceiptStore? receiptStore,
    Map<int, ReviewedGoalUpdate> goalUpdates = const {},
    Map<int, ReviewedPreferenceUpdate> preferenceUpdates = const {},
    Map<int, ReviewedRecordUpdate> recordUpdates = const {},
    bool Function()? isCurrent,
  }) async {
    entries = List.unmodifiable(entries.map((entry) => IndexedChatbotAction(
        rawActionIndex: entry.rawActionIndex,
        action: ChatbotAction.fromJson(
            jsonDecode(jsonEncode(entry.action.toJson()))
                as Map<String, dynamic>))));
    if (entries.isEmpty ||
        entries.any((entry) => entry.rawActionIndex < 0) ||
        entries.map((entry) => entry.rawActionIndex).toSet().length !=
            entries.length) {
      return ChatbotActionExecutionResult.failure(
          'The reviewed action list is invalid.');
    }
    // Validate identities within the batch before preparing receipts or writing
    // anything. Existing-record validation alone discovers the second duplicate
    // only after the first create has committed.
    final createdNames = <String>{};
    for (final entry in entries) {
      final action = entry.action;
      final field = switch (action.type) {
        ChatbotActionType.createGoal => 'title',
        ChatbotActionType.createAccount => 'name',
        _ => null,
      };
      if (field == null) continue;
      final name =
          (action.payload[field] ?? '').toString().trim().toLowerCase();
      if (name.isEmpty) continue; // Existing validation supplies this error.
      if (!createdNames.add('${action.typeName}:$name')) {
        return ChatbotActionExecutionResult.failure(
            'This proposal repeats the same goal or account. No further changes were applied. Request a corrected proposal.');
      }
    }
    final store =
        receiptStore ?? await ReviewedActionReceiptStore.forActiveSession();
    if (entries.any((entry) => isReviewedRecordAction(entry.action))) {
      if (entries.length != 1)
        return ChatbotActionExecutionResult.failure(
            'Review one record change at a time.');
      return store.runFinancialExclusive(
          origin,
          () => _executeRecord(
              entries.single,
              origin,
              store,
              recordUpdates[entries.single.rawActionIndex],
              isCurrent ?? () => true));
    }
    if (entries.any(
        (entry) => entry.action.type == ChatbotActionType.updatePreferences)) {
      if (entries.length != 1) {
        return ChatbotActionExecutionResult.failure(
            'Review one settings change at a time.');
      }
      return store.runFinancialExclusive(
          origin,
          () => _executePreferences(
              entries.single,
              origin,
              store,
              preferenceUpdates[entries.single.rawActionIndex],
              isCurrent ?? () => true));
    }
    return store.runFinancialExclusive(origin, () async {
      if (isCurrent != null && !isCurrent()) {
        return ChatbotActionExecutionResult.failure(
            'This goal review is no longer current.');
      }
      await LedgerService.to.recoverPendingMutations();
      // Bind every payload before any new mutation, so a changed later proposal
      // cannot leave an earlier proposal applied under a different review.
      final goalTargets = <String>{};
      for (final entry in entries) {
        if (entry.action.type == ChatbotActionType.updateGoal) {
          final update = goalUpdates[entry.rawActionIndex];
          final existing = await store.read(origin, entry.rawActionIndex);
          final target = update?.targetUuid ?? existing?.targetUuid;
          if (target == null ||
              !goalTargets.add(target) ||
              update != null &&
                  update.actionHash !=
                      ReviewedActionReceiptStore.hashAction(entry.action)) {
            return ChatbotActionExecutionResult.failure(
                'Review each existing goal once using its current records.');
          }
        }
        if (isCurrent != null && !isCurrent()) {
          return ChatbotActionExecutionResult.failure(
              'This goal review is no longer current.');
        }
        await store.prepare(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            action: entry.action,
            goalUpdate: goalUpdates[entry.rawActionIndex]);
      }
      final outcomes = <Map<String, dynamic>>[];
      Future<ChatbotActionExecutionResult> finish(String? error) async {
        for (final entry in entries.skip(outcomes.length)) {
          final receipt = (await store.read(origin, entry.rawActionIndex))!;
          outcomes.add({
            'rawActionIndex': entry.rawActionIndex,
            'state': receipt.state.name,
            'attemptStarted': receipt.attemptStarted,
            'message': 'Not applied in this attempt.'
          });
        }
        final applied =
            outcomes.where((item) => item['state'] == 'committed').length;
        return ChatbotActionExecutionResult(
            success: error == null,
            message: error ?? 'Successfully applied $applied change(s)',
            details: {
              'outcomes': outcomes,
              'applied': applied,
              'total': entries.length
            });
      }

      // Preserve all-before-any validation for uncommitted proposals. Already
      // committed creates intentionally bypass duplicate-name validation.
      for (final entry in entries) {
        var receipt = (await store.read(origin, entry.rawActionIndex))!;
        if (receipt.state == ReviewedActionState.committed) continue;
        if (receipt.state == ReviewedActionState.invalidated) {
          return finish(
              'This proposal belongs to a replaced dataset. Review a new proposal.');
        }
        if (receipt.state == ReviewedActionState.uncertain ||
            (receipt.state == ReviewedActionState.prepared &&
                receipt.attemptStarted)) {
          if (!await _reconcileCreatedEntity(entry, receipt, origin, store)) {
            return finish(
                'A previous save needs recovery before this batch can continue.');
          }
          receipt = (await store.read(origin, entry.rawActionIndex))!;
          if (receipt.state == ReviewedActionState.committed) continue;
        }
        final plan = receipt.mutationPlan;
        final action = plan == null
            ? entry.action
            : ChatbotAction.fromJson(
                Map<String, dynamic>.from(plan['action'] as Map));
        if (action.type == ChatbotActionType.createAccount) {
          await AccountController.to.fetchAccounts();
        }
        final validation = await _validateAction(action);
        if (!validation.success) return finish(validation.message);
      }
      for (final entry in entries) {
        var receipt = (await store.read(origin, entry.rawActionIndex))!;
        if (receipt.state == ReviewedActionState.committed) {
          outcomes.add({
            'rawActionIndex': entry.rawActionIndex,
            'state': 'committed',
            'attemptStarted': receipt.attemptStarted,
            'message': 'Already applied.'
          });
          continue;
        }
        try {
          if (isCurrent != null && !isCurrent())
            return await finish('This goal review is no longer current.');
          final plan = receipt.mutationPlan ??
              (entry.action.type == ChatbotActionType.updateGoal
                  ? goalUpdates[entry.rawActionIndex]!
                      .freezeForOperation(receipt.operationId)
                  : await _reviewedPlan(entry.action, receipt.targetUuid));
          final action = ChatbotAction.fromJson(
              Map<String, dynamic>.from(plan['action'] as Map));
          if (action.type == ChatbotActionType.createAccount) {
            await AccountController.to.fetchAccounts();
          }
          final validation = await _validateAction(action);
          if (!validation.success) return await finish(validation.message);
          receipt = await store.savePlan(
              origin: origin,
              rawActionIndex: entry.rawActionIndex,
              payloadHash: receipt.payloadHash,
              mutationPlan: plan);
          await store.beginAttempt(
              origin: origin,
              rawActionIndex: entry.rawActionIndex,
              payloadHash: receipt.payloadHash);
          final result = await execute(action,
              reviewedAction: store.commitFor(
                  origin: origin,
                  rawActionIndex: entry.rawActionIndex,
                  receipt: receipt));
          receipt = (await store.read(origin, entry.rawActionIndex))!;
          if (receipt.state == ReviewedActionState.prepared &&
              receipt.attemptStarted) {
            await store.recordOutcome(
                origin: origin,
                rawActionIndex: entry.rawActionIndex,
                payloadHash: receipt.payloadHash,
                state: ReviewedActionState.uncertain);
            receipt = (await store.read(origin, entry.rawActionIndex))!;
          }
          outcomes.add({
            'rawActionIndex': entry.rawActionIndex,
            'state': receipt.state.name,
            'attemptStarted': receipt.attemptStarted,
            'message': result.message
          });
          if (receipt.state != ReviewedActionState.committed) {
            return await finish(result.message);
          }
        } catch (_) {
          receipt = (await store.read(origin, entry.rawActionIndex))!;
          if (receipt.state == ReviewedActionState.prepared &&
              receipt.attemptStarted) {
            await store.recordOutcome(
                origin: origin,
                rawActionIndex: entry.rawActionIndex,
                payloadHash: receipt.payloadHash,
                state: ReviewedActionState.uncertain);
            receipt = (await store.read(origin, entry.rawActionIndex))!;
          }
          outcomes.add({
            'rawActionIndex': entry.rawActionIndex,
            'state': receipt.state.name,
            'attemptStarted': receipt.attemptStarted,
            'message': 'The saved outcome needs recovery.'
          });
          if (receipt.state != ReviewedActionState.committed) {
            return finish('The saved outcome needs recovery.');
          }
        }
      }
      return finish(null);
    });
  }

  Future<ChatbotActionExecutionResult> _executeRecord(
      IndexedChatbotAction entry,
      ReviewedActionOrigin origin,
      ReviewedActionReceiptStore store,
      ReviewedRecordUpdate? update,
      bool Function() isCurrent) async {
    if (!isCurrent())
      return ChatbotActionExecutionResult.failure('This review changed.');
    await LedgerService.to.recoverPendingMutations();
    var receipt = await store.read(origin, entry.rawActionIndex);
    if (receipt == null ||
        receipt.payloadHash !=
            ReviewedActionReceiptStore.hashAction(entry.action) ||
        receipt.state == ReviewedActionState.invalidated ||
        receipt.mutationPlan == null) {
      return ChatbotActionExecutionResult.failure(
          'Reopen the original record proposal.');
    }
    String message = 'Reviewed change saved.';
    if (receipt.state != ReviewedActionState.committed) {
      final frozen = ReviewedRecordUpdate.restore(
          plan: receipt.mutationPlan!, origin: origin, action: entry.action);
      if (update == null ||
          !ReviewedActionReceiptStore.sameEntity(update.plan, frozen.plan)) {
        return ChatbotActionExecutionResult.failure(
            'Review the original record change.');
      }
      final accountAction =
          entry.action.type == ChatbotActionType.updateAccount;
      final account = await DBHelper.mInstance.getAccountByUuid(
          (frozen.plan['accountBefore'] as Map)['uuid'] as String);
      final transaction = accountAction
          ? null
          : await DBHelper.mInstance.getTransactionByUuid(frozen.targetUuid);
      if (!isCurrent() ||
          account == null ||
          !ReviewedActionReceiptStore.sameEntity(
              account.toJson(), frozen.plan['accountBefore'] as Map) ||
          !accountAction &&
              (transaction == null ||
                  !ReviewedActionReceiptStore.sameEntity(transaction.toJson(),
                      frozen.plan['transactionBefore'] as Map))) {
        return ChatbotActionExecutionResult.failure(
            'Your records changed. Request a new review.');
      }
      if (receipt.attemptStarted) {
        await store.recordOutcome(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash,
            state: ReviewedActionState.notApplied);
      }
      receipt = await store.beginAttempt(
          origin: origin,
          rawActionIndex: entry.rawActionIndex,
          payloadHash: receipt.payloadHash);
      final commit = store.commitFor(
          origin: origin,
          rawActionIndex: entry.rawActionIndex,
          receipt: receipt);
      try {
        if (accountAction) {
          final after = Account.fromJson(
              Map<String, dynamic>.from(frozen.plan['accountAfter'] as Map))
            ..id = account.id;
          final others = await DBHelper.mInstance.getAllAccountsForSync();
          if (others.any((row) =>
              row.uuid != after.uuid &&
              row.deletedAt == null &&
              row.name.trim().toLowerCase() == after.name.toLowerCase() &&
              row.accountType == after.accountType)) {
            throw StateError(
                'An account with that name and type already exists.');
          }
          await LedgerService.to
              .replaceAccount(after, expected: account, reviewedAction: commit);
        } else {
          final payload = frozen.plan['resolvedPayload'] as Map?;
          final result =
              entry.action.type == ChatbotActionType.updateTransaction
                  ? await LedgerService.to.update(
                      oldTransaction: transaction!,
                      newAmount: (payload!['amount'] as num).toDouble(),
                      newType: payload['type'] as String,
                      newDate: DateTime.parse(payload['date'] as String),
                      newNote: payload['note'] as String?,
                      reviewedAction: commit)
                  : await LedgerService.to
                      .delete(transaction!, reviewedAction: commit);
          if (!result.isSuccess)
            throw StateError(result.error ?? 'Activity could not be removed.');
        }
      } catch (error) {
        message = error is StateError
            ? error.message.toString()
            : 'The saved outcome needs recovery.';
        final current = (await store.read(origin, entry.rawActionIndex))!;
        if (current.state == ReviewedActionState.prepared) {
          await store.recordOutcome(
              origin: origin,
              rawActionIndex: entry.rawActionIndex,
              payloadHash: receipt.payloadHash,
              state: ReviewedActionState.uncertain);
        }
      }
      receipt = (await store.read(origin, entry.rawActionIndex))!;
    }
    if (receipt.state == ReviewedActionState.committed) {
      message = 'Reviewed change saved.';
      try {
        if (Get.isRegistered<AccountController>())
          await AccountController.to.fetchAccounts();
        if (Get.isRegistered<GoalController>())
          await GoalController.to.fetchGoals();
        if (Get.isRegistered<TransactionController>())
          await TransactionController.to.fetchTransactions();
      } catch (_) {}
    }
    return ChatbotActionExecutionResult(
        success: receipt.state == ReviewedActionState.committed,
        message: message,
        details: {
          'applied': receipt.state == ReviewedActionState.committed ? 1 : 0,
          'total': 1,
          'outcomes': [
            {
              'rawActionIndex': entry.rawActionIndex,
              'state': receipt.state.name,
              'attemptStarted': receipt.attemptStarted,
              'message': message
            }
          ]
        });
  }

  Future<ChatbotActionExecutionResult> _executePreferences(
      IndexedChatbotAction entry,
      ReviewedActionOrigin origin,
      ReviewedActionReceiptStore store,
      ReviewedPreferenceUpdate? update,
      bool Function() isCurrent) async {
    if (!isCurrent())
      return ChatbotActionExecutionResult.failure('This review changed.');
    var receipt = await store.read(origin, entry.rawActionIndex);
    if (receipt == null ||
        receipt.payloadHash !=
            ReviewedActionReceiptStore.hashAction(entry.action) ||
        receipt.state == ReviewedActionState.invalidated ||
        receipt.mutationPlan == null) {
      return ChatbotActionExecutionResult.failure(
          'Reopen the original settings proposal.');
    }
    String message = 'Settings saved.';
    if (receipt.state != ReviewedActionState.committed) {
      final frozen = ReviewedPreferenceUpdate.restore(
          plan: receipt.mutationPlan!,
          action: entry.action,
          origin: origin,
          rawActionIndex: entry.rawActionIndex);
      if (update == null ||
          update.actionHash != frozen.actionHash ||
          !ReviewedActionReceiptStore.sameEntity(update.plan, frozen.plan)) {
        return ChatbotActionExecutionResult.failure(
            'Review the original saved settings change.');
      }
      final recovery = receipt.attemptStarted;
      if (receipt.attemptStarted) {
        if (!frozen.matches(frozen.before) && !frozen.matches(frozen.after)) {
          return ChatbotActionExecutionResult.failure(
              'Your settings changed. Request a new review.');
        }
        await store.recordOutcome(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash,
            state: ReviewedActionState.notApplied);
      }
      await store.beginAttempt(
          origin: origin,
          rawActionIndex: entry.rawActionIndex,
          payloadHash: receipt.payloadHash);
      try {
        await frozen.apply(isCurrent: isCurrent, recover: recovery);
        await store.recordOutcome(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash,
            state: ReviewedActionState.committed);
      } catch (error) {
        await store.recordOutcome(
            origin: origin,
            rawActionIndex: entry.rawActionIndex,
            payloadHash: receipt.payloadHash,
            state: frozen.matches(frozen.before)
                ? ReviewedActionState.notApplied
                : ReviewedActionState.uncertain);
        message = error is StateError
            ? error.message.toString()
            : 'The settings change could not be confirmed. Reopen this review to recover.';
      }
      receipt = (await store.read(origin, entry.rawActionIndex))!;
    }
    return ChatbotActionExecutionResult(
        success: receipt.state == ReviewedActionState.committed,
        message: message,
        details: {
          'applied': receipt.state == ReviewedActionState.committed ? 1 : 0,
          'total': 1,
          'outcomes': [
            {
              'rawActionIndex': entry.rawActionIndex,
              'state': receipt.state.name,
              'attemptStarted': receipt.attemptStarted,
              'message': message
            }
          ]
        });
  }

  Future<bool> _reconcileCreatedEntity(
      IndexedChatbotAction entry,
      ReviewedActionReceipt receipt,
      ReviewedActionOrigin origin,
      ReviewedActionReceiptStore store) async {
    if (entry.action.type == ChatbotActionType.updateGoal) {
      await ReviewedGoalUpdateJournal.recoverActive();
      final current = await store.read(origin, entry.rawActionIndex);
      return current?.state == ReviewedActionState.committed ||
          current?.state == ReviewedActionState.notApplied;
    }
    final expected = receipt.mutationPlan?['createdEntity'];
    if (expected is! Map) return false;
    final Map<String, dynamic>? actual;
    final String entity;
    switch (entry.action.type) {
      case ChatbotActionType.createAccount:
        actual = (await DBHelper.mInstance.getAccountByUuid(receipt.targetUuid))
            ?.toJson();
        entity = 'account';
      case ChatbotActionType.createGoal:
        actual = (await DBHelper.mInstance.getGoalByUuid(receipt.targetUuid))
            ?.toJson();
        entity = 'goal';
      default:
        return false;
    }
    if (actual == null ||
        !ReviewedActionReceiptStore.sameEntity(actual, expected)) {
      return false;
    }
    if (!Get.isRegistered<SyncOutboxService>()) return false;
    await SyncOutboxService.to.ensureOperationDirty(entity, receipt.targetUuid,
        operationId: receipt.operationId);
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: entry.rawActionIndex,
        payloadHash: receipt.payloadHash,
        state: ReviewedActionState.committed);
    unawaited(SyncOutboxService.to.drainAfterCurrent());
    return true;
  }

  Future<Map<String, dynamic>> _reviewedPlan(
      ChatbotAction action, String target) async {
    final payload =
        jsonDecode(jsonEncode(action.payload)) as Map<String, dynamic>;
    final plan = <String, dynamic>{'version': 1};
    if (action.type == ChatbotActionType.createAccount) {
      final type = (payload['type'] ?? '').toString().trim();
      plan['createdEntity'] = Account(
        uuid: target,
        name: (payload['name'] ?? '').toString().trim(),
        accountType: AccountType.values.any((item) => item.name == type)
            ? type
            : AccountType.bankSavings.name,
        currentBalance:
            ((payload['balance'] ?? payload['initialBalance']) as num?)
                    ?.toDouble() ??
                0,
      ).toJson();
    } else if (action.type == ChatbotActionType.createGoal) {
      final mode = _goalMode(payload['goalMode']) ?? GoalMode.oneTime;
      final title = (payload['title'] ?? '').toString().trim();
      final goal = mode == GoalMode.oneTime
          ? SavingsGoal(
              uuid: target,
              title: title,
              targetAmount: (payload['targetAmount'] as num).toDouble(),
              targetDate: DateTime.parse(payload['targetDate'].toString()),
              type: (payload['type'] ?? GoalType.custom.name)
                      .toString()
                      .trim()
                      .isEmpty
                  ? GoalType.custom.name
                  : payload['type']?.toString() ?? GoalType.custom.name,
              priority: (payload['priority'] ?? '').toString().trim().isEmpty
                  ? Priority.medium.name
                  : payload['priority'].toString(),
            )
          : _recurringGoalFromPayload(payload,
              title: title, goalMode: mode, uuid: target)!;
      plan['createdEntity'] = goal.toJson();
    } else {
      await AccountController.to.fetchAccounts();
      await GoalController.to.fetchGoals();
      AccountTransaction? before;
      if (action.type == ChatbotActionType.updateTransaction) {
        before = await DBHelper.mInstance.getTransactionByUuid(target);
        if (before == null) throw StateError('Transaction no longer exists.');
        payload['amount'] ??= before.amount;
        payload['type'] ??= before.type;
        if (!payload.containsKey('note')) payload['note'] = before.note;
        if ((payload['date'] ?? '').toString().trim().isEmpty) {
          payload['date'] = before.date.toIso8601String();
        }
        payload['accountUuid'] = before.accountUuid;
        payload['goalUuid'] = before.goalUuid;
        plan['transactionBefore'] = before.toJson();
      } else {
        final account = await _resolveAccount(payload);
        final goal = await _resolveGoal(payload);
        if (!account.isResolved || !goal.isResolved) {
          throw StateError('The action target changed.');
        }
        payload['accountUuid'] = account.value!.uuid;
        payload['goalUuid'] = goal.value!.uuid;
        final note = (payload['note'] ?? '').toString().trim();
        payload['note'] = note.isEmpty ? null : note;
        if ((payload['date'] ?? '').toString().trim().isEmpty) {
          payload['date'] = DateTime.now().toIso8601String();
        }
        if ((payload['type'] ?? '').toString().trim().isEmpty) {
          payload['type'] = 'credit';
        }
      }
      final account = await DBHelper.mInstance
          .getAccountByUuid(payload['accountUuid'] as String);
      final goal =
          await DBHelper.mInstance.getGoalByUuid(payload['goalUuid'] as String);
      if (account == null || goal == null) {
        throw StateError('The action target changed.');
      }
      plan['accountBefore'] = account.toJson();
      plan['goalBefore'] = goal.toJson();
    }
    plan['action'] =
        ChatbotAction(type: action.type, payload: payload, title: action.title)
            .toJson();
    return plan;
  }

  /// Execute a single action.
  Future<ChatbotActionExecutionResult> execute(ChatbotAction action,
      {ReviewedActionCommit? reviewedAction}) async {
    late final ChatbotActionExecutionResult validation;
    try {
      validation = await _validateAction(action);
    } catch (e, stack) {
      CommonUtils.printLog('Chatbot action validation failed: $e\n$stack');
      return ChatbotActionExecutionResult.failure(
        'Could not apply that action: ${e.toString()}',
        details: {'error': e.toString()},
      );
    }

    if (!validation.success) {
      return validation;
    }

    // Preserve the existing action-future error path through executeAll.
    switch (action.type) {
      case ChatbotActionType.updatePreferences:
      case ChatbotActionType.updateAccount:
      case ChatbotActionType.deleteTransaction:
        return ChatbotActionExecutionResult.failure(
            'Apply this change through its original reviewed operation.');
      case ChatbotActionType.updateGoal:
        if (reviewedAction == null)
          return ChatbotActionExecutionResult.failure(
              'Review the existing goal before applying this change.');
        final saved =
            await GoalController.to.updateReviewedGoal(reviewedAction);
        return ChatbotActionExecutionResult.success(
            saved == GoalUpdateResult.refreshed
                ? 'Goal updated.'
                : 'Goal updated. Its overview will refresh when available.');
      case ChatbotActionType.createGoal:
        return _createGoal(action.payload, reviewedAction: reviewedAction);
      case ChatbotActionType.addTransaction:
        return _addTransaction(action.payload, reviewedAction: reviewedAction);
      case ChatbotActionType.updateTransaction:
        return _updateTransaction(action.payload,
            reviewedAction: reviewedAction);
      case ChatbotActionType.createAccount:
        return _createAccount(action.payload, reviewedAction: reviewedAction);
    }
  }

  /// Execute multiple actions as a batch with validation.
  ///
  /// Returns a result with details about which actions succeeded/failed.
  Future<ChatbotActionExecutionResult> executeAll(
      List<ChatbotAction> actions) async {
    if (actions.isEmpty) {
      return ChatbotActionExecutionResult.failure('No actions to execute');
    }

    // Step 1: Validate ALL actions first
    final validationErrors = <String>[];
    for (var i = 0; i < actions.length; i++) {
      final validation = await _validateAction(actions[i]);
      if (!validation.success) {
        validationErrors.add(
            'Action ${i + 1} (${actions[i].type.name}): ${validation.message}');
      }
    }

    if (validationErrors.isNotEmpty) {
      return ChatbotActionExecutionResult.failure(
        'Cannot apply actions due to validation errors',
        details: {'errors': validationErrors},
      );
    }

    // Step 2: Execute actions sequentially
    final results = <String>[];
    final errors = <String>[];

    for (var i = 0; i < actions.length; i++) {
      try {
        final result = await execute(actions[i]);
        if (result.success) {
          results.add(
              '✓ ${actions[i].title ?? actions[i].type.name}: ${result.message}');
        } else {
          errors.add(
              '✗ ${actions[i].title ?? actions[i].type.name}: ${result.message}');
          // Stop on first failure to maintain consistency
          break;
        }
      } catch (e) {
        errors.add(
            '✗ ${actions[i].title ?? actions[i].type.name}: ${e.toString()}');
        break;
      }
    }

    if (errors.isNotEmpty) {
      return ChatbotActionExecutionResult.failure(
        'Applied ${results.length} of ${actions.length} actions before encountering an error',
        details: {
          'succeeded': results,
          'failed': errors,
        },
      );
    }

    return ChatbotActionExecutionResult.success(
      'Successfully applied ${actions.length} change(s)',
      details: {'results': results},
    );
  }

  /// Validate an action without executing it.
  ///
  /// This allows us to catch errors early before modifying any data.
  Future<ChatbotActionExecutionResult> _validateAction(
      ChatbotAction action) async {
    if (isReviewedRecordAction(action)) {
      try {
        validateReviewedRecordAction(action);
        return ChatbotActionExecutionResult.success('Record change is valid.');
      } on FormatException catch (error) {
        return ChatbotActionExecutionResult.failure(error.message);
      }
    }
    switch (action.type) {
      case ChatbotActionType.updateAccount:
      case ChatbotActionType.deleteTransaction:
        try {
          validateReviewedRecordAction(action);
          return ChatbotActionExecutionResult.success(
              'Record change is valid.');
        } on FormatException catch (error) {
          return ChatbotActionExecutionResult.failure(error.message);
        }
      case ChatbotActionType.updatePreferences:
        try {
          ReviewedPreferencePatch(action.payload);
          return ChatbotActionExecutionResult.success(
              'Settings change is valid.');
        } on FormatException catch (error) {
          return ChatbotActionExecutionResult.failure(error.message);
        }
      case ChatbotActionType.updateGoal:
        try {
          ReviewedGoalPatch(action.payload);
          return ChatbotActionExecutionResult.success('Goal change is valid.');
        } on FormatException catch (error) {
          return ChatbotActionExecutionResult.failure(error.message);
        }
      case ChatbotActionType.createAccount:
        return _validateCreateAccount(action.payload);
      case ChatbotActionType.createGoal:
        return _validateCreateGoal(action.payload);
      case ChatbotActionType.addTransaction:
        return _validateAddTransaction(action.payload);
      case ChatbotActionType.updateTransaction:
        return _validateUpdateTransaction(action.payload);
    }
  }

  Future<ChatbotActionExecutionResult> _validateCreateAccount(
      Map<String, dynamic> payload) async {
    const allowed = {'name', 'type', 'balance', 'initialBalance'};
    final balances = ['balance', 'initialBalance']
        .where(payload.containsKey)
        .toList();
    if (payload.keys.any((key) => !allowed.contains(key)) ||
        balances.any((key) => payload[key] is! num ||
            !(payload[key] as num).isFinite) ||
        (balances.length == 2 &&
            payload['balance'] != payload['initialBalance'])) {
      return ChatbotActionExecutionResult.failure(
          'The account proposal contains unsupported or conflicting balance fields. Ask Sara for a corrected proposal.');
    }
    final name = (payload['name'] ?? '').toString().trim();
    if (name.isEmpty) {
      return ChatbotActionExecutionResult.failure('Account name is required');
    }

    // Check for duplicate account names
    final existing = AccountController.to.accounts
        .where((a) => a.name.trim().toLowerCase() == name.toLowerCase());
    if (existing.isNotEmpty) {
      return ChatbotActionExecutionResult.failure(
          'Account "$name" already exists');
    }

    final type = (payload['type'] ?? '').toString().trim();
    final validTypes = AccountType.values.map((t) => t.name).toSet();
    if (type.isNotEmpty && !validTypes.contains(type)) {
      return ChatbotActionExecutionResult.failure(
          'Invalid account type: $type');
    }

    return ChatbotActionExecutionResult.success('Validation passed');
  }

  Future<ChatbotActionExecutionResult> _validateCreateGoal(
      Map<String, dynamic> payload) async {
    final title = (payload['title'] ?? '').toString().trim();
    if (title.isEmpty) {
      return ChatbotActionExecutionResult.failure('Goal title is required');
    }

    await GoalController.to.fetchGoals();
    final duplicate = GoalController.to.goals.any(
      (goal) => goal.title?.trim().toLowerCase() == title.toLowerCase(),
    );
    if (duplicate) {
      return ChatbotActionExecutionResult.failure(
        'Goal "$title" already exists',
      );
    }

    final goalMode = _goalMode(payload['goalMode']);
    if (goalMode == null) {
      return ChatbotActionExecutionResult.failure('Unsupported goal mode');
    }
    if ((payload['stepUpPercent'] != null ||
            payload['stepUpIntervalMonths'] != null) &&
        (goalMode != GoalMode.recurringContribution ||
            payload['stepUpPercent'] is! num ||
            (payload['stepUpIntervalMonths'] != 1 &&
                payload['stepUpIntervalMonths'] != 12))) {
      return ChatbotActionExecutionResult.failure(
          'Step-up requires a recurring saving goal, percentage, and monthly or yearly interval.');
    }
    final cycleTargetAmount =
        (payload['cycleTargetAmount'] as num?)?.toDouble();
    final overallTargetAmount =
        (payload['overallTargetAmount'] as num?)?.toDouble();
    final targetAmount = goalMode == GoalMode.oneTime
        ? (payload['targetAmount'] as num?)?.toDouble() ?? 0.0
        : overallTargetAmount ?? cycleTargetAmount ?? 0.0;
    if (targetAmount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Goal amount must be greater than 0');
    }

    // Warn if amount seems unrealistic (>100 crore)
    if (targetAmount > 1000000000) {
      return ChatbotActionExecutionResult.failure(
          'Goal amount seems unrealistically high: ₹${targetAmount.toStringAsFixed(0)}');
    }

    final targetDateRaw = (payload['targetDate'] ?? '').toString().trim();
    if (goalMode == GoalMode.oneTime && targetDateRaw.isEmpty) {
      return ChatbotActionExecutionResult.failure(
          'Goal target date is required');
    }
    if (targetDateRaw.isNotEmpty) {
      try {
        final date = DateTime.parse(targetDateRaw);
        if (date.isBefore(DateTime.now().subtract(const Duration(days: 1)))) {
          return ChatbotActionExecutionResult.failure(
              'Goal target date cannot be in the past');
        }
      } catch (_) {
        return ChatbotActionExecutionResult.failure(
            'Invalid date format for targetDate');
      }
    }

    if (goalMode != GoalMode.oneTime) {
      final recurrenceGoal = _recurringGoalFromPayload(
        payload,
        title: title,
        goalMode: goalMode,
      );
      if (recurrenceGoal == null) {
        return ChatbotActionExecutionResult.failure(
            'Recurring goals need a valid cycle amount, frequency, first date, and end policy.');
      }
      final scheduleError = GoalScheduleService.validate(recurrenceGoal);
      if (scheduleError != null) {
        return ChatbotActionExecutionResult.failure(scheduleError);
      }
      final firstDate = recurrenceGoal.recurrenceAnchorDate!;
      final today = DateTime.now();
      if (DateTime(firstDate.year, firstDate.month, firstDate.day)
          .isBefore(DateTime(today.year, today.month, today.day))) {
        return ChatbotActionExecutionResult.failure(
            'First recurring date cannot be in the past');
      }
    }

    return ChatbotActionExecutionResult.success('Validation passed');
  }

  Future<ChatbotActionExecutionResult> _validateAddTransaction(
      Map<String, dynamic> payload) async {
    final amount = (payload['amount'] as num?)?.toDouble() ?? 0.0;
    if (amount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Transaction amount must be greater than 0');
    }

    final dateRaw = (payload['date'] ?? '').toString().trim();
    if (dateRaw.isNotEmpty) {
      try {
        DateTime.parse(dateRaw);
      } catch (_) {
        return ChatbotActionExecutionResult.failure('Invalid date format');
      }
    }

    final type = (payload['type'] ?? '').toString().trim();
    if (type.isNotEmpty && type != 'credit' && type != 'debit') {
      return ChatbotActionExecutionResult.failure(
          'Transaction type must be "credit" or "debit"');
    }

    final goalResolution = await _resolveGoal(payload);
    if (!goalResolution.isResolved) {
      return ChatbotActionExecutionResult.failure(goalResolution.error!);
    }

    final accountResolution = await _resolveAccount(payload);
    if (!accountResolution.isResolved) {
      return ChatbotActionExecutionResult.failure(accountResolution.error!);
    }

    final transactionType = type == TransactionType.debit.name
        ? TransactionType.debit
        : TransactionType.credit;
    final validation = await LedgerService.to.validateRecord(
      account: accountResolution.value!,
      goalUuid: goalResolution.value!.uuid,
      amount: amount,
      type: transactionType,
    );
    if (!validation.isValid) {
      return ChatbotActionExecutionResult.failure(
          validation.error ?? 'Transaction validation failed.');
    }

    return ChatbotActionExecutionResult.success('Validation passed');
  }

  Future<ChatbotActionExecutionResult> _validateUpdateTransaction(
      Map<String, dynamic> payload) async {
    const editable = {'amount', 'date', 'type', 'note'};
    final amount = payload['amount'];
    // Durable reviewed plans also bind the existing account/goal UUIDs and
    // materialize the original date/note. Preserve those internal fields.
    const identities = {'transactionUuid', 'accountUuid', 'goalUuid'};
    if (!editable.any(payload.containsKey) ||
        payload.keys.any(
            (key) => !identities.contains(key) && !editable.contains(key)) ||
        (payload.containsKey('amount') &&
            (amount is! num || !amount.isFinite || amount <= 0)) ||
        (payload['note'] != null && payload['note'] is! String) ||
        (payload.containsKey('type') &&
            payload['type'] != 'credit' &&
            payload['type'] != 'debit')) {
      return ChatbotActionExecutionResult.failure(
          'This transaction update is incomplete or invalid. Request a corrected proposal.');
    }
    final uuid = (payload['transactionUuid'] ?? '').toString().trim();
    if (uuid.isEmpty) {
      return ChatbotActionExecutionResult.failure(
          'Transaction UUID is required');
    }

    await TransactionController.to.fetchTransactions();
    final existing =
        TransactionController.to.transactions.where((t) => t.uuid == uuid);
    if (existing.isEmpty) {
      return ChatbotActionExecutionResult.failure(
          'Transaction not found: $uuid');
    }

    final transaction = existing.first;
    final newAmount =
        (payload['amount'] as num?)?.toDouble() ?? transaction.amount;
    if (newAmount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Transaction amount must be greater than 0');
    }

    // Validate date format if provided
    if (payload.containsKey('date')) {
      final dateRaw = (payload['date'] ?? '').toString().trim();
      if (dateRaw.isNotEmpty) {
        try {
          DateTime.parse(dateRaw);
        } catch (_) {
          return ChatbotActionExecutionResult.failure('Invalid date format');
        }
      }
    }

    // Validate type if provided
    final newType = payload['type']?.toString().trim();
    if (newType != null &&
        newType.isNotEmpty &&
        newType != 'credit' &&
        newType != 'debit') {
      return ChatbotActionExecutionResult.failure(
          'Transaction type must be "credit" or "debit"');
    }

    final nextType = newType ?? transaction.type;
    final validation = await LedgerService.to.validateUpdate(
      oldTransaction: transaction,
      newAmount: newAmount,
      newType: nextType,
      newDate: payload.containsKey('date') &&
              (payload['date'] ?? '').toString().trim().isNotEmpty
          ? DateTime.parse((payload['date'] ?? '').toString().trim())
          : transaction.date,
      newNote: payload.containsKey('note')
          ? (payload['note'] ?? '').toString()
          : transaction.note,
    );
    if (!validation.isValid) {
      return ChatbotActionExecutionResult.failure(
          validation.error ?? 'Transaction validation failed.');
    }

    return ChatbotActionExecutionResult.success('Validation passed');
  }

  Future<ChatbotActionExecutionResult> _createAccount(
      Map<String, dynamic> payload,
      {ReviewedActionCommit? reviewedAction}) async {
    final name = (payload['name'] ?? '').toString().trim();
    final type = (payload['type'] ?? 'bankSavings').toString().trim();
    final balanceRaw = payload['balance'] ?? payload['initialBalance'];
    final balance = (balanceRaw is num) ? balanceRaw.toDouble() : 0.0;

    if (name.isEmpty) {
      return ChatbotActionExecutionResult.failure('Missing account name.');
    }

    // Validate account type.
    final validTypes = AccountType.values.map((t) => t.name).toSet();
    final resolvedType =
        validTypes.contains(type) ? type : AccountType.bankSavings.name;

    final account = reviewedAction?.mutationPlan?['createdEntity'] is Map
        ? Account.fromJson(Map<String, dynamic>.from(
            reviewedAction!.mutationPlan!['createdEntity'] as Map))
        : Account(
            uuid: reviewedAction?.targetUuid,
            name: name,
            accountType: resolvedType,
            currentBalance: balance,
          );

    if (reviewedAction == null) {
      await AccountController.to.addAccount(account);
    } else {
      await AccountController.to.addReviewedAccount(account, reviewedAction);
    }
    return ChatbotActionExecutionResult.success('Created account "$name".');
  }

  Future<ChatbotActionExecutionResult> _createGoal(Map<String, dynamic> payload,
      {ReviewedActionCommit? reviewedAction}) async {
    final capturedEntity = reviewedAction?.mutationPlan?['createdEntity'];
    if (capturedEntity is Map) {
      final goal =
          SavingsGoal.fromJson(Map<String, dynamic>.from(capturedEntity));
      await GoalController.to.addReviewedGoal(goal, reviewedAction!);
      return ChatbotActionExecutionResult.success(
          'Created goal "${goal.title}".');
    }
    final title = (payload['title'] ?? '').toString().trim();
    final targetAmount = (payload['targetAmount'] as num?)?.toDouble() ?? 0.0;
    final targetDateRaw = (payload['targetDate'] ?? '').toString().trim();
    final priority = (payload['priority'] ?? '').toString().trim();
    final type = (payload['type'] ?? '').toString().trim();

    if (title.isEmpty) {
      return ChatbotActionExecutionResult.failure('Missing goal title.');
    }
    final goalMode = _goalMode(payload['goalMode']) ?? GoalMode.oneTime;
    final cycleTargetAmount =
        (payload['cycleTargetAmount'] as num?)?.toDouble();
    final overallTargetAmount =
        (payload['overallTargetAmount'] as num?)?.toDouble();
    final resolvedTargetAmount = goalMode == GoalMode.oneTime
        ? targetAmount
        : overallTargetAmount ?? cycleTargetAmount ?? 0;
    if (resolvedTargetAmount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Goal target amount must be greater than 0.');
    }

    DateTime? targetDate;
    if (targetDateRaw.isNotEmpty) {
      try {
        targetDate = DateTime.parse(targetDateRaw);
      } catch (_) {
        targetDate = null;
      }
    }

    if (goalMode != GoalMode.oneTime) {
      final goal = _recurringGoalFromPayload(
        payload,
        title: title,
        goalMode: goalMode,
        uuid: reviewedAction?.targetUuid,
      );
      if (goal == null) {
        return ChatbotActionExecutionResult.failure(
            'Recurring goal details are incomplete.');
      }
      if (reviewedAction == null) {
        await GoalController.to.addGoal(goal);
      } else {
        await GoalController.to.addReviewedGoal(goal, reviewedAction);
      }
      return ChatbotActionExecutionResult.success('Created goal "$title".');
    }

    if (targetDate == null) {
      return ChatbotActionExecutionResult.failure('Missing goal target date.');
    }

    final goal = SavingsGoal(
      uuid: reviewedAction?.targetUuid,
      title: title,
      type: type.isEmpty ? GoalType.custom.name : type,
      targetAmount: resolvedTargetAmount,
      targetDate: targetDate,
      priority: priority.isEmpty ? Priority.medium.name : priority,
    );

    if (reviewedAction == null) {
      await GoalController.to.addGoal(goal);
    } else {
      await GoalController.to.addReviewedGoal(goal, reviewedAction);
    }
    return ChatbotActionExecutionResult.success('Created goal "$title".');
  }

  GoalMode? _goalMode(Object? raw) {
    final value = raw?.toString().trim();
    if (value == null || value.isEmpty) return GoalMode.oneTime;
    for (final mode in GoalMode.values) {
      if (mode.name == value) return mode;
    }
    return null;
  }

  SavingsGoal? _recurringGoalFromPayload(
    Map<String, dynamic> payload, {
    required String title,
    required GoalMode goalMode,
    String? uuid,
  }) {
    final cycleTargetAmount =
        (payload['cycleTargetAmount'] as num?)?.toDouble();
    final overallTargetAmount =
        (payload['overallTargetAmount'] as num?)?.toDouble();
    final anchor =
        DateTime.tryParse((payload['recurrenceAnchorDate'] ?? '').toString());
    final frequency = (payload['recurrenceFrequency'] ?? '').toString();
    final endType = (payload['recurrenceEndType'] ?? '').toString();
    if (cycleTargetAmount == null ||
        !cycleTargetAmount.isFinite ||
        cycleTargetAmount <= 0 ||
        anchor == null ||
        !RecurrenceFrequency.values.any((item) => item.name == frequency) ||
        !RecurrenceEndType.values.any((item) => item.name == endType)) {
      return null;
    }
    if (overallTargetAmount != null &&
        (!overallTargetAmount.isFinite || overallTargetAmount <= 0)) {
      return null;
    }
    final priority = (payload['priority'] ?? Priority.medium.name).toString();
    final type = (payload['type'] ?? GoalType.custom.name).toString();
    final funding =
        (payload['fundingFrequency'] ?? FundingFrequency.manual.name)
            .toString();
    return SavingsGoal(
      uuid: uuid,
      title: title,
      type: GoalType.values.any((item) => item.name == type)
          ? type
          : GoalType.custom.name,
      targetAmount: overallTargetAmount ?? cycleTargetAmount,
      targetDate: null,
      priority: Priority.values.any((item) => item.name == priority)
          ? priority
          : Priority.medium.name,
      goalMode: goalMode.name,
      cycleTargetAmount: cycleTargetAmount,
      stepUpPercent: (payload['stepUpPercent'] as num?)?.toDouble(),
      stepUpIntervalMonths:
          (payload['stepUpIntervalMonths'] as num?)?.toInt() ?? 12,
      stepUpAnchorDate: payload['stepUpPercent'] == null ? null : anchor,
      overallTargetAmount: goalMode == GoalMode.recurringContribution
          ? overallTargetAmount
          : null,
      recurrenceFrequency: frequency,
      recurrenceInterval: (payload['recurrenceInterval'] as num?)?.toInt() ?? 1,
      recurrenceAnchorDate: anchor,
      recurrenceEndType: endType,
      recurrenceEndDate:
          DateTime.tryParse((payload['recurrenceEndDate'] ?? '').toString()),
      recurrenceCount: (payload['recurrenceCount'] as num?)?.toInt(),
      fundingFrequency:
          FundingFrequency.values.any((item) => item.name == funding)
              ? funding
              : FundingFrequency.manual.name,
      carryForward: goalMode == GoalMode.recurringObligation
          ? true
          : payload['carryForward'] is bool
              ? payload['carryForward'] as bool
              : true,
      // AI proposals are untrusted input. Legacy/malformed proposals that do
      // not carry an explicit reminder choice must fail safe: no notification
      // is scheduled unless the user reviewed an explicit `true` value.
      remindersMuted: payload['remindersEnabled'] != true,
      schemaVersion: 4,
    );
  }

  Future<ChatbotActionExecutionResult> _addTransaction(
      Map<String, dynamic> payload,
      {ReviewedActionCommit? reviewedAction}) async {
    final amount = (payload['amount'] as num?)?.toDouble() ?? 0.0;
    final dateRaw = (payload['date'] ?? '').toString().trim();
    final type = (payload['type'] ?? '').toString().trim();
    final note = (payload['note'] ?? '').toString();

    if (amount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Transaction amount must be greater than 0.');
    }

    DateTime date;
    try {
      date = dateRaw.isNotEmpty ? DateTime.parse(dateRaw) : DateTime.now();
    } catch (_) {
      date = DateTime.now();
    }

    final txType =
        type == 'debit' ? TransactionType.debit : TransactionType.credit;

    final goalResolution = await _resolveGoal(payload);
    if (!goalResolution.isResolved) {
      return ChatbotActionExecutionResult.failure(goalResolution.error!);
    }

    final accountResolution = await _resolveAccount(payload);
    if (!accountResolution.isResolved) {
      return ChatbotActionExecutionResult.failure(accountResolution.error!);
    }

    final ok = reviewedAction == null
        ? await GoalController.to.recordTransaction(
            accountResolution.value!,
            amount,
            date,
            txType,
            goalUuid: goalResolution.value!.uuid,
            note: note.isNotEmpty ? note : null,
          )
        : await GoalController.to.recordReviewedTransaction(
            accountResolution.value!,
            amount,
            date,
            txType,
            goalUuid: goalResolution.value!.uuid,
            note: note.isNotEmpty ? note : null,
            reviewedAction: reviewedAction,
          );

    if (!ok) {
      return ChatbotActionExecutionResult.failure(
          'Transaction could not be recorded.');
    }

    return ChatbotActionExecutionResult.success(
        'Recorded ${txType.name} of ₹${amount.toStringAsFixed(0)}.');
  }

  Future<ChatbotActionExecutionResult> _updateTransaction(
      Map<String, dynamic> payload,
      {ReviewedActionCommit? reviewedAction}) async {
    final uuid = (payload['transactionUuid'] ?? '').toString().trim();
    if (uuid.isEmpty) {
      return ChatbotActionExecutionResult.failure('Missing transaction id.');
    }

    // Ensure we have latest transactions loaded.
    await TransactionController.to.fetchTransactions();

    final index =
        TransactionController.to.transactions.indexWhere((t) => t.uuid == uuid);
    if (index == -1) {
      return ChatbotActionExecutionResult.failure('Transaction not found.');
    }

    final existing = TransactionController.to.transactions[index];

    final newAmount =
        (payload['amount'] as num?)?.toDouble() ?? existing.amount;
    final newType = (payload['type'] ?? existing.type).toString().trim();
    final newNote = payload.containsKey('note')
        ? (payload['note'] ?? '').toString()
        : existing.note;

    DateTime newDate = existing.date;
    if (payload.containsKey('date')) {
      final rawDate = (payload['date'] ?? '').toString().trim();
      if (rawDate.isNotEmpty) {
        try {
          newDate = DateTime.parse(rawDate);
        } catch (_) {
          newDate = existing.date;
        }
      }
    }

    if (newAmount <= 0) {
      return ChatbotActionExecutionResult.failure(
          'Transaction amount must be greater than 0.');
    }

    final updated = reviewedAction == null
        ? await TransactionController.to.updateTransaction(
            oldTransaction: existing,
            newAmount: newAmount,
            newType: newType,
            newDate: newDate,
            newNote: newNote,
          )
        : await TransactionController.to.updateReviewedTransaction(
            oldTransaction: existing,
            newAmount: newAmount,
            newType: newType,
            newDate: newDate,
            newNote: newNote,
            reviewedAction: reviewedAction,
          );
    if (!updated) {
      return ChatbotActionExecutionResult.failure(
          'Transaction could not be updated.');
    }

    return ChatbotActionExecutionResult.success('Updated transaction.');
  }

  Future<ActionEntityResolution<SavingsGoal>> _resolveGoal(
      Map<String, dynamic> payload) async {
    if (GoalController.to.goals.isEmpty) {
      await GoalController.to.fetchGoals();
    }
    return ChatbotActionEntityResolver.resolve<SavingsGoal>(
      candidates: GoalController.to.goals,
      uuidOf: (goal) => goal.uuid,
      labelOf: (goal) => goal.title ?? '',
      requestedUuid: (payload['goalUuid'] ?? '').toString(),
      requestedLabel: (payload['goalTitle'] ?? '').toString(),
      entityName: 'goal',
      uuidField: 'goalUuid',
      labelField: 'goalTitle',
    );
  }

  Future<ActionEntityResolution<Account>> _resolveAccount(
      Map<String, dynamic> payload) async {
    if (AccountController.to.accounts.isEmpty) {
      await AccountController.to.fetchAccounts();
    }
    return ChatbotActionEntityResolver.resolve<Account>(
      candidates: AccountController.to.accounts,
      uuidOf: (account) => account.uuid,
      labelOf: (account) => account.name,
      requestedUuid: (payload['accountUuid'] ?? '').toString(),
      requestedLabel: (payload['accountName'] ?? '').toString(),
      entityName: 'account',
      uuidField: 'accountUuid',
      labelField: 'accountName',
    );
  }
}
