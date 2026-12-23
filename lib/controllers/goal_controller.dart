import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:goal_x/services/flow_diagnostics.dart';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import '../models/savings_goal.dart';
import '../database/DBHelper.dart';
import 'package:goal_x/utils/common_utils.dart';

// New imports:
import '../models/account.dart';
import '../models/account_transaction.dart';
import 'transaction_controller.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import '../firebase/firebase_controller.dart';

enum GoalUpdateResult { refreshed, refreshPending }

class GoalController extends GetxController with AppRefreshMixin {
  static GoalController get to => Get.find();
  final goals = <SavingsGoal>[].obs;
  // New list for dashboard goals (non-completed)
  final dashboardGoals = <SavingsGoal>[].obs;

  // Increments each time a goal is successfully added — listeners can react to this
  final goalAddedCount = 0.obs;

  bool _notificationSyncDone = false;
  var selectedType = Rxn<GoalType>();
  var selectedPriority = Rxn<Priority>();
  var date = ''.obs;
  // New observable for amount in words
  var amountInWords = "".obs;

  // Dynamic dismiss actions
  final Map<DismissDirection, Map<String, dynamic>> dismissActions = {
    DismissDirection.startToEnd: {
      'label': 'Archived',
      'color': Colors.blue,
      'icon': Icons.archive_rounded,
    },
    DismissDirection.endToStart: {
      'label': 'Deleted',
      'color': Colors.red,
      'icon': Icons.delete_rounded,
    },
  };

  void setDate(String dateStr) {
    date.value = dateStr;
  }

  void setSelectedType(GoalType type) {
    selectedType.value = type;
  }

  void setSelectedPriority(Priority priority) {
    selectedPriority.value = priority;
  }

  /// Resets all form state for fresh goal creation
  void resetFormState() {
    selectedType.value = null;
    selectedPriority.value = null;
    date.value = '';
    amountInWords.value = "";
  }

  @override
  void onInit() {
    super.onInit();
    fetchGoals();
    fetchDashboardGoals(); // Add this to fetch dashboard goals initially
  }

  // Calculate current amount for a goal based on associated transactions
  double calculateGoalCurrentAmount(int id, String uuid) {
    // Get all transactions for this goal by UUID
    final transactions =
        TransactionController.to.getTransactionsForGoalUuid(uuid);

    return LedgerMath.goalProgress(transactions
        .where((tx) => tx.type == 'credit' || tx.type == 'debit')
        .map((tx) => (type: tx.type, amount: tx.amount)));
  }

  // Update current amounts for all goals
  void updateGoalsCurrentAmounts() {
    for (var goal in goals) {
      goal.currentAmount = calculateGoalCurrentAmount(goal.id, goal.uuid);
    }
    // Trigger UI update
    goals.refresh();
  }

  // New method to fetch active non-completed goals for dashboard
  Future<List<SavingsGoal>> fetchDashboardGoals() async {
    final timing = kIsWeb ? FlowDiagnostics('goals.dashboard_load') : null;
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final storedGoals = await DBHelper.mInstance.getActiveNonCompletedGoals();
    timing?.event('records_read');
    if (FinanceOwnerGuard.instance.isTransitioning ||
        FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
      return const [];
    }
    FinanceOwnerGuard.instance.assertActive(readOnly: true);

    // Update each goal's current amount before assigning to observable list
    for (var goal in storedGoals) {
      goal.currentAmount = calculateGoalCurrentAmount(goal.id, goal.uuid);
    }

    dashboardGoals.assignAll(storedGoals);
    timing?.event('published');
    return storedGoals;
  }

  // Modified to return a Future and update current amounts
  Future<List<SavingsGoal>> fetchGoals() async {
    final timing = kIsWeb ? FlowDiagnostics('goals.list_load') : null;
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final storedGoals = await DBHelper.mInstance.getAllGoals();
    timing?.event('records_read');
    if (FinanceOwnerGuard.instance.isTransitioning ||
        FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
      return const [];
    }
    FinanceOwnerGuard.instance.assertActive(readOnly: true);

    // Update each goal's current amount before assigning to observable list
    for (var goal in storedGoals) {
      goal.currentAmount = calculateGoalCurrentAmount(goal.id, goal.uuid);
    }

    goals.assignAll(storedGoals);

    if (!_notificationSyncDone) {
      _notificationSyncDone = true;
      Future.microtask(() async {
        try {
          await NotificationService.to.rescheduleAllGoalReminders();
        } catch (_) {
          // No-op: notifications are best-effort.
        }
      });
    }

    // Also update dashboard goals whenever regular goals are fetched
    await fetchDashboardGoals();
    timing?.event('published');

    return storedGoals;
  }

  Future<void> addGoal(SavingsGoal goal) => _addGoal(goal);

  Future<void> addReviewedGoal(
          SavingsGoal goal, ReviewedActionCommit reviewedAction) =>
      _addGoal(goal, reviewedAction: reviewedAction);

  Future<void> _addGoal(SavingsGoal goal,
      {ReviewedActionCommit? reviewedAction}) async {
    final scheduleError = GoalScheduleService.validate(goal);
    if (scheduleError != null) throw ArgumentError(scheduleError);
    // Finish the local commit and presentation before its detached sync can
    // acquire financial admission and wait for the network.
    await FinanceOwnerGuard.instance.runFinancial(() async {
      try {
        CommonUtils.printLog('GoalController: Adding goal: ${goal.title}');
        final previous = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
        if (reviewedAction != null) {
          await reviewedAction
              .verifyBeforeMutation(ChatbotActionType.createGoal);
          if (goal.uuid != reviewedAction.targetUuid || previous != null) {
            throw StateError('Reconcile the reviewed goal before retrying.');
          }
        }
        await DBHelper.mInstance.putGoal(goal);
        try {
          if (Get.isRegistered<SyncOutboxService>()) {
            await SyncOutboxService.to.markDirty('goal', goal.uuid);
          }
        } catch (_) {
          if (previous == null) {
            await DBHelper.mInstance.deleteGoalPermanentlyByUuid(goal.uuid);
          } else {
            await DBHelper.mInstance.putGoal(previous, bumpTimestamp: false);
          }
          await reviewedAction?.settle(ReviewedActionState.notApplied);
          rethrow;
        }
        await reviewedAction?.settle(ReviewedActionState.committed);
        CommonUtils.printLog(
            'GoalController: Goal added to database successfully');

        try {
          await NotificationService.to.scheduleGoalReminder(goal);
          CommonUtils.printLog('GoalController: Goal reminder scheduled');
        } catch (e) {
          CommonUtils.printLog(
              'GoalController: Failed to schedule notification (best-effort): $e');
          // Best-effort - don't fail the entire operation if notifications fail
        }

        try {
          await fetchGoals();
        } catch (_) {
          CommonUtils.printLog('Goal saved; presentation refresh deferred.');
        }
        goalAddedCount
            .value++; // Signal listeners (e.g. DashboardScreen scroll)
        CommonUtils.printLog('GoalController: Goal added successfully');
      } catch (e, stackTrace) {
        CommonUtils.printLog('GoalController: Error adding goal: $e');
        CommonUtils.printLog('StackTrace: $stackTrace');
        rethrow; // Re-throw so calling code can handle it
      }
    });
  }

  /// Removes an unlinked goal, or archives it when ledger history exists.
  /// Returns true when the requested removal was converted to an archive.
  Future<bool> removeGoal(SavingsGoal goal) async {
    final linked =
        await DBHelper.mInstance.getAllTransactionsForGoalUuid(goal.uuid);
    final shouldArchive = linked.isNotEmpty;
    final original = _copyGoal(
      goal,
      archived: goal.archived,
      deletedAt: goal.deletedAt,
    );
    final replacement = _copyGoal(
      goal,
      archived: shouldArchive,
      deletedAt: shouldArchive ? null : DateTime.now(),
    );
    await _persistGoalReplacement(
      replacement,
      previous: original,
    );
    if (!shouldArchive && goal.isRecurring) {
      try {
        await RecurringGoalService.to.setOccurrencesDeleted(
          goal.uuid,
          replacement.deletedAt,
        );
      } catch (_) {
        await _persistGoalReplacement(original, previous: replacement);
        rethrow;
      }
    }
    await _cancelGoalNotifications(replacement);
    await _refreshGoalLists();
    return shouldArchive;
  }

  Future<void> dismissGoal(
      int index, DismissDirection direction, BuildContext context) async {
    if (index < 0 || index >= goals.length) return;
    final removedGoal = goals[index];
    final undoOwner = FirebaseController.to.firebaseUser.value?.uid;
    final undoEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final original = _copyGoal(
      removedGoal,
      archived: removedGoal.archived,
      deletedAt: removedGoal.deletedAt,
    );
    late SavingsGoal removedState;
    late bool archived;

    try {
      if (direction == DismissDirection.startToEnd) {
        archived = true;
        removedState = _copyGoal(
          removedGoal,
          archived: true,
          deletedAt: null,
        );
        await _persistGoalReplacement(
          removedState,
          previous: original,
        );
        await _cancelGoalNotifications(removedState);
        await _refreshGoalLists();
      } else {
        archived = await removeGoal(removedGoal);
        removedState =
            (await DBHelper.mInstance.getGoalByUuid(removedGoal.uuid))!;
      }
    } catch (error) {
      try {
        await _refreshGoalLists();
      } catch (_) {
        // Keep the current cache if reloading also fails.
      }
      CommonUtils.showCommonToast(
        'Goal not changed',
        'Please try again.',
      );
      return;
    }

    final action = archived ? 'Archived' : 'Deleted';
    CommonUtils.showCommonToast(
      action,
      '"${removedGoal.title}"',
      actionLabel: 'Undo',
      onAction: () async {
        try {
          if (undoOwner == null ||
              FinanceOwnerGuard.instance.sessionEpoch != undoEpoch) {
            throw StateError('Goal Undo belongs to an earlier session.');
          }
          FinanceOwnerGuard.instance.assertOwner(undoOwner);
          final restored = _copyGoal(
            original,
            archived: false,
            deletedAt: null,
          );
          if (removedState.deletedAt != null) {
            await SyncOutboxService.to.restoreDeletedGoal(
                deleted: removedState,
                restored: restored,
                ownerUid: undoOwner,
                ownerEpoch: undoEpoch);
          } else {
            await _persistGoalReplacement(
              restored,
              previous: removedState,
            );
          }
          await _refreshGoalLists();
          try {
            await NotificationService.to.scheduleGoalReminder(restored);
          } catch (_) {
            // Best-effort.
          }
        } catch (_) {
          CommonUtils.showCommonToast(
            'Undo failed',
            'The goal was not restored.',
          );
        }
      },
    );
  }

  Future<void> _persistGoalReplacement(
    SavingsGoal replacement, {
    required SavingsGoal previous,
  }) async {
    await DBHelper.mInstance.putGoal(replacement);
    try {
      if (Get.isRegistered<SyncOutboxService>()) {
        await SyncOutboxService.to.markDirty('goal', replacement.uuid);
      }
    } catch (_) {
      await DBHelper.mInstance.putGoal(previous, bumpTimestamp: false);
      rethrow;
    }
  }

  Future<void> _refreshGoalLists() async {
    await fetchGoals();
    if (Get.isRegistered<ArchivedController>()) {
      await ArchivedController.to.fetchArchivedGoals();
    }
  }

  Future<void> _cancelGoalNotifications(SavingsGoal goal) async {
    try {
      await NotificationService.to.cancelGoalNotifications(goal);
    } catch (_) {
      // Notifications are best-effort; persistence remains authoritative.
    }
  }

  SavingsGoal _copyGoal(
    SavingsGoal source, {
    required bool archived,
    required DateTime? deletedAt,
  }) {
    final copy = SavingsGoal(
      uuid: source.uuid,
      title: source.title,
      type: source.type,
      targetAmount: source.targetAmount,
      targetDate: source.targetDate,
      priority: source.priority,
      archived: archived,
      completed: source.completed,
      deletedAt: deletedAt,
      schemaVersion: source.schemaVersion,
      monthlyCommitment: source.monthlyCommitment,
      checkInDay: source.checkInDay,
      pulseStartedAt: source.pulseStartedAt,
      pulsePaused: source.pulsePaused,
      goalMode: source.goalMode,
      cycleTargetAmount: source.cycleTargetAmount,
      overallTargetAmount: source.overallTargetAmount,
      recurrenceFrequency: source.recurrenceFrequency,
      recurrenceInterval: source.recurrenceInterval,
      recurrenceAnchorDate: source.recurrenceAnchorDate,
      recurrenceEndType: source.recurrenceEndType,
      recurrenceEndDate: source.recurrenceEndDate,
      recurrenceCount: source.recurrenceCount,
      fundingFrequency: source.fundingFrequency,
      carryForward: source.carryForward,
      remindersMuted: source.remindersMuted,
      scheduleVersion: source.scheduleVersion,
      stepUpPercent: source.stepUpPercent,
      stepUpIntervalMonths: source.stepUpIntervalMonths,
      stepUpAnchorDate: source.stepUpAnchorDate,
      created_at: source.created_at,
      updated_at: source.updated_at,
    );
    copy.id = source.id;
    copy.currentAmount = source.currentAmount;
    return copy;
  }

  // Enhanced transaction recording with UUID-based relationships
  Future<bool> recordTransaction(
          Account account, double amount, DateTime date, TransactionType txType,
          {required String goalUuid,
          String? note,
          String? goalOccurrenceKey}) =>
      _recordTransaction(account, amount, date, txType,
          goalUuid: goalUuid, note: note, goalOccurrenceKey: goalOccurrenceKey);

  Future<bool> recordReviewedTransaction(
          Account account, double amount, DateTime date, TransactionType txType,
          {required String goalUuid,
          required ReviewedActionCommit reviewedAction,
          String? note,
          String? goalOccurrenceKey}) =>
      _recordTransaction(account, amount, date, txType,
          goalUuid: goalUuid,
          note: note,
          goalOccurrenceKey: goalOccurrenceKey,
          reviewedAction: reviewedAction);

  Future<bool> _recordTransaction(
      Account account, double amount, DateTime date, TransactionType txType,
      {required String goalUuid,
      String? note,
      String? goalOccurrenceKey,
      ReviewedActionCommit? reviewedAction}) async {
    final ownerGuard = FinanceOwnerGuard.instance;
    final ownerUid = ownerGuard.activeOwnerUid;
    final ownerEpoch = ownerGuard.sessionEpoch;
    final SavingsGoal? goalBefore = _findGoalByUuid(goalUuid);
    final double previousAmount = goalBefore?.currentAmount ?? 0.0;
    final result = await LedgerService.to.record(
      account: account,
      goalUuid: goalUuid,
      amount: amount,
      date: date,
      type: txType,
      note: note,
      goalOccurrenceKey: goalOccurrenceKey,
      reviewedAction: reviewedAction,
    );
    if (!result.isSuccess) {
      CommonUtils.showCommonToast('Transaction not saved',
          result.error ?? 'Please review the amount and try again.');
      return false;
    }

    if (ownerUid != null &&
        ownerGuard.isActiveFor(ownerUid) &&
        ownerGuard.sessionEpoch == ownerEpoch) {
      final SavingsGoal? goalAfter = _findGoalByUuid(goalUuid);
      if (goalAfter != null) {
        _checkAndNotifyMilestones(
          goalAfter,
          previousAmount,
          goalAfter.currentAmount,
          ownerUid: ownerUid,
          ownerEpoch: ownerEpoch,
        );
      }
    }

    // Provide success feedback
    CommonUtils.showCommonToast(
      'Success',
      result.warning ??
          '${txType == TransactionType.credit ? 'Saved' : 'Withdrew'} ${HomeController.to.selectedCurrency.value?.symbol}${amount.toStringAsFixed(2)}',
      duration: const Duration(seconds: 2),
    );

    return true;
  }

  SavingsGoal? _findGoalByUuid(String uuid) {
    try {
      return goals.firstWhere((g) => g.uuid == uuid);
    } catch (_) {
      try {
        return dashboardGoals.firstWhere((g) => g.uuid == uuid);
      } catch (_) {
        return null;
      }
    }
  }

  void _checkAndNotifyMilestones(
    SavingsGoal goal,
    double previousAmount,
    double newAmount, {
    required String ownerUid,
    required int ownerEpoch,
  }) {
    // Recurring plans are measured cycle-by-cycle. Lifetime 25/50/75/100%
    // milestones would be misleading (and can repeat after an obligation is
    // fulfilled), so their feedback is owned by the recurring-cycle flow.
    if (goal.isRecurring) return;
    if (goal.targetAmount <= 0) return;
    if (goal.archived || goal.completed) return;

    final prevPct = ((previousAmount / goal.targetAmount) * 100).floor();
    final nextPct = ((newAmount / goal.targetAmount) * 100).floor();

    const milestones = <int>[25, 50, 75, 100];
    for (final m in milestones) {
      if (prevPct < m && nextPct >= m) {
        Future.microtask(() async {
          try {
            await NotificationService.to.showMilestoneAlert(
              goal,
              m,
              ownerUid: ownerUid,
              ownerEpoch: ownerEpoch,
            );
          } catch (_) {
            // Best-effort.
          }
        });
      }
    }
  }

  // Add a method to update an existing goal
  Future<GoalUpdateResult> updateReviewedGoal(
      ReviewedActionCommit reviewed) async {
    await ReviewedGoalUpdateJournal.applyActive(reviewed);
    try {
      final goal = await DBHelper.mInstance.getGoalByUuid(reviewed.targetUuid);
      if (goal != null) {
        try {
          if (goal.archived || goal.deletedAt != null) {
            await NotificationService.to.cancelGoalNotifications(goal);
          } else {
            await NotificationService.to.scheduleGoalReminder(goal);
          }
        } catch (_) {}
      }
      await fetchGoals();
      if (Get.isRegistered<ArchivedController>()) {
        await ArchivedController.to.fetchArchivedGoals();
      }
      await fetchDashboardGoals();
      if (Get.isRegistered<SyncOutboxService>()) {
        unawaited(SyncOutboxService.to.drainAfterCurrent());
      }
      return GoalUpdateResult.refreshed;
    } catch (_) {
      // The receipt and upload intents are already durable; never repeat an
      // applied edit merely because a projection could not refresh.
      return GoalUpdateResult.refreshPending;
    }
  }

  Future<GoalUpdateResult> updateGoal(SavingsGoal goal) =>
      FinanceOwnerGuard.instance.runFinancial(() => _updateGoal(goal));

  Future<GoalUpdateResult> _updateGoal(SavingsGoal goal) async {
    final scheduleError = GoalScheduleService.validate(goal);
    if (scheduleError != null) throw ArgumentError(scheduleError);
    try {
      CommonUtils.printLog(
          'GoalController: Updating goal: ${goal.title} (UUID: ${goal.uuid})');
      final stored = await DBHelper.mInstance.getGoalByUuid(goal.uuid);
      final previous = stored == null
          ? null
          : (SavingsGoal.fromJson(stored.toJson())
            ..id = stored.id
            ..currentAmount = stored.currentAmount);
      RecurringGoalService? recurringService;
      var scheduleChanged = false;
      if (stored != null && stored.isRecurring) {
        recurringService = Get.isRegistered<RecurringGoalService>()
            ? RecurringGoalService.to
            : RecurringGoalService();
        scheduleChanged = _recurringScheduleChanged(stored, goal);
        await _validateRecurringUpdate(
          stored,
          goal,
          service: recurringService,
        );
      }
      await DBHelper.mInstance.putGoal(goal);
      RecurringScheduleRevisionCleanup? revisionCleanup;
      try {
        if (scheduleChanged) {
          revisionCleanup =
              await recurringService!.retireSupersededFuturePlaceholders(
            previousGoal: stored!,
            revisedGoal: goal,
          );
        }
        if (Get.isRegistered<SyncOutboxService>()) {
          await SyncOutboxService.to.markDirty('goal', goal.uuid);
        }
      } catch (_) {
        if (revisionCleanup != null) {
          await recurringService!.rollbackScheduleRevisionCleanup(
            revisionCleanup,
          );
        }
        if (previous != null) {
          await DBHelper.mInstance.putGoal(
            previous,
            bumpTimestamp: scheduleChanged,
          );
          if (scheduleChanged && Get.isRegistered<SyncOutboxService>()) {
            try {
              await SyncOutboxService.to.markDirty('goal', previous.uuid);
            } catch (_) {
              // Keep the original error. The newer local rollback remains the
              // source for a later full sync when the outbox recovers.
            }
          }
        }
        rethrow;
      }
      try {
        await NotificationService.to.scheduleGoalReminder(goal);
      } catch (_) {
        // Reminders are best-effort; persistence remains the source of truth.
      }
      CommonUtils.printLog('GoalController: Goal updated in database');
      try {
        await fetchGoals();
        CommonUtils.printLog('GoalController: Goal list refreshed');
        return GoalUpdateResult.refreshed;
      } catch (error, stackTrace) {
        // The goal and outbox are already durable. A read failure must not
        // invite another write of the same edit.
        CommonUtils.printLog(
          'GoalController: Goal saved, but list refresh failed: $error',
        );
        CommonUtils.printLog('StackTrace: $stackTrace');
        return GoalUpdateResult.refreshPending;
      }
    } catch (e, stackTrace) {
      CommonUtils.printLog('GoalController: Error updating goal: $e');
      CommonUtils.printLog('StackTrace: $stackTrace');
      rethrow; // Re-throw so calling code can handle it
    }
  }

  Future<void> _validateRecurringUpdate(
      SavingsGoal stored, SavingsGoal candidate,
      {RecurringGoalService? service}) async {
    if (!candidate.isRecurring || candidate.goalMode != stored.goalMode) {
      throw StateError(
        'A recurring goal cannot be converted to a different mode after creation.',
      );
    }

    final scheduleChanged = _recurringScheduleChanged(stored, candidate);
    final protectedPlanChanged =
        _completedRecurringPlanChanged(stored, candidate);
    if (stored.completed && protectedPlanChanged) {
      throw StateError(
        'Reopen this finished plan before changing its schedule, corpus, or funding rules.',
      );
    }

    final recurringService = service ??
        (Get.isRegistered<RecurringGoalService>()
            ? RecurringGoalService.to
            : RecurringGoalService());
    if (scheduleChanged) {
      if (candidate.scheduleVersion != stored.scheduleVersion + 1) {
        throw StateError(
          'A recurring schedule change must create exactly one new revision.',
        );
      }
      final revision = await recurringService.inspectScheduleRevision(stored);
      if (!revision.canRevise || revision.nextAnchor == null) {
        throw StateError(revision.message);
      }
      final candidateAnchor = candidate.recurrenceAnchorDate;
      if (candidateAnchor == null ||
          _dateOnly(candidateAnchor)
              .isBefore(_dateOnly(revision.nextAnchor!))) {
        throw StateError(
          'The revised schedule must start on or after ${_shortDate(revision.nextAnchor!)}.',
        );
      }
    } else if (candidate.scheduleVersion != stored.scheduleVersion) {
      throw StateError(
        'The schedule revision cannot change when the schedule is unchanged.',
      );
    }

    if (!stored.completed && candidate.completed) {
      if (protectedPlanChanged) {
        throw StateError(
          'Save plan changes before finishing this recurring goal.',
        );
      }
      final revision = await recurringService.inspectScheduleRevision(stored);
      if (revision.unresolvedOccurrences.isNotEmpty) {
        throw StateError(revision.message);
      }
      final snapshot = await recurringService.snapshot(stored);
      final completion = snapshot == null
          ? null
          : GoalScheduleService.completionState(
              goal: stored,
              snapshot: snapshot,
              now: DateTime.now(),
            );
      if (completion?.canFinish != true) {
        throw StateError(
          completion?.hasCorpusTarget == true &&
                  completion?.corpusReached != true
              ? 'Reach the overall corpus before finishing this goal.'
              : 'Close the current cycle before finishing this recurring plan.',
        );
      }
    }
  }

  bool _recurringScheduleChanged(SavingsGoal left, SavingsGoal right) =>
      left.stepUpPercent != right.stepUpPercent ||
      left.stepUpIntervalMonths != right.stepUpIntervalMonths ||
      !_sameDate(left.stepUpAnchorDate, right.stepUpAnchorDate) ||
      !_sameAmount(left.effectiveCycleTarget, right.effectiveCycleTarget) ||
      left.recurrenceFrequency != right.recurrenceFrequency ||
      left.recurrenceInterval != right.recurrenceInterval ||
      !_sameDate(left.recurrenceAnchorDate, right.recurrenceAnchorDate) ||
      left.recurrenceEndType != right.recurrenceEndType ||
      !_sameDate(left.recurrenceEndDate, right.recurrenceEndDate) ||
      left.recurrenceCount != right.recurrenceCount;

  bool _completedRecurringPlanChanged(
    SavingsGoal left,
    SavingsGoal right,
  ) =>
      _recurringScheduleChanged(left, right) ||
      !_sameAmount(left.targetAmount, right.targetAmount) ||
      !_sameAmount(left.overallTargetAmount, right.overallTargetAmount) ||
      left.fundingFrequency != right.fundingFrequency ||
      left.carryForward != right.carryForward;

  bool _sameAmount(double? left, double? right) {
    if (left == null || right == null) return left == right;
    return (left - right).abs() < 0.005;
  }

  bool _sameDate(DateTime? left, DateTime? right) {
    if (left == null || right == null) return left == right;
    return _dateOnly(left) == _dateOnly(right);
  }

  DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  String _shortDate(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-${value.year}';

  @override
  void onAppRefresh() {
    super.onAppRefresh();
    // Refresh all goals data after backup restoration
    fetchGoals();
    fetchDashboardGoals();
    updateGoalsCurrentAmounts();
    update(); // Notify all listeners
  }
}
