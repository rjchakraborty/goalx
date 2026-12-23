import 'package:flutter/material.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:get/get.dart';
import '../models/savings_goal.dart';
import '../database/DBHelper.dart';
import 'goal_controller.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

enum ArchivedGoalDeleteResult { deleted, keptArchivedForHistory }

class ArchivedController extends GetxController with AppRefreshMixin {
  static ArchivedController get to => Get.find();
  final archivedGoals = <SavingsGoal>[].obs;

  Future<void> undoDeletedGoal(SavingsGoal original, SavingsGoal deleted,
      String ownerUid, int ownerEpoch) async {
    final restored = _copyGoal(original,
        archived: true, deletedAt: null, replaceDeletedAt: true);
    await SyncOutboxService.to.restoreDeletedGoal(
        deleted: deleted,
        restored: restored,
        ownerUid: ownerUid,
        ownerEpoch: ownerEpoch);
    await fetchArchivedGoals();
    await GoalController.to.fetchGoals();
  }

  @override
  void onInit() {
    super.onInit();
    refresh();
  }

  Future<void> addArchivedGoal(SavingsGoal goal) async {
    final archivedGoal = _copyGoal(goal, archived: true);
    final previous = _copyGoal(goal, archived: goal.archived);
    await _persistReplacement(
      archivedGoal,
      previous: previous,
    );
    if (archivedGoal.isRecurring) {
      try {
        await RecurringGoalService.to
            .setOccurrencesDeleted(archivedGoal.uuid, null);
      } catch (_) {
        await _persistReplacement(previous, previous: archivedGoal);
        rethrow;
      }
    }
    try {
      await NotificationService.to.cancelGoalNotifications(archivedGoal);
    } catch (_) {
      // Notifications are best-effort.
    }
    await fetchArchivedGoals();
    await GoalController.to.fetchGoals();
  }

  /// Removes only the cached entry after another operation persisted its state.
  Future<void> removeArchivedGoal(SavingsGoal goal) async {
    archivedGoals.removeWhere((item) => item.uuid == goal.uuid);
  }

  Future<ArchivedGoalDeleteResult> deleteArchivedGoal(SavingsGoal goal) async {
    final linked =
        await DBHelper.mInstance.getAllTransactionsForGoalUuid(goal.uuid);
    if (linked.isNotEmpty) {
      await fetchArchivedGoals();
      return ArchivedGoalDeleteResult.keptArchivedForHistory;
    }

    final deletedGoal = _copyGoal(
      goal,
      archived: true,
      deletedAt: DateTime.now(),
      replaceDeletedAt: true,
    );
    await _persistReplacement(
      deletedGoal,
      previous: _copyGoal(goal, archived: true),
    );
    if (goal.isRecurring) {
      try {
        await RecurringGoalService.to.setOccurrencesDeleted(
          goal.uuid,
          deletedGoal.deletedAt,
        );
      } catch (_) {
        await _persistReplacement(
          _copyGoal(goal, archived: true),
          previous: deletedGoal,
        );
        rethrow;
      }
    }
    await fetchArchivedGoals();
    await GoalController.to.fetchGoals();
    return ArchivedGoalDeleteResult.deleted;
  }

  // New method to unarchive a goal
  Future<void> unarchiveGoal(SavingsGoal goal, BuildContext context) async {
    final activeGoal = _copyGoal(goal, archived: false);
    try {
      await _persistReplacement(
        activeGoal,
        previous: _copyGoal(goal, archived: true),
      );
      await fetchArchivedGoals();
      await GoalController.to.fetchGoals();
    } catch (_) {
      try {
        await fetchArchivedGoals();
      } catch (_) {
        // Keep the current cache if reloading also fails.
      }
      CommonUtils.showCommonToast(
        'Goal not unarchived',
        'Please try again.',
      );
      return;
    }
    try {
      await NotificationService.to.scheduleGoalReminder(activeGoal);
    } catch (_) {
      // Notifications are best-effort.
    }

    // Show confirmation with undo option
    CommonUtils.showCommonToast(
      'Goal unarchived',
      '"${goal.title}" is active again.',
      actionLabel: 'Undo',
      onAction: () async {
        try {
          await addArchivedGoal(activeGoal);
        } catch (_) {
          CommonUtils.showCommonToast(
            'Undo failed',
            'The goal remains active.',
          );
        }
      },
    );
  }

  // Method to refresh the archived list
  @override
  void refresh() {
    fetchArchivedGoals();
  }

  Future<void> fetchArchivedGoals() async {
    final ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    final stored = await DBHelper.mInstance.getAllArchivedGoals();
    if (FinanceOwnerGuard.instance.isTransitioning ||
        FinanceOwnerGuard.instance.sessionEpoch != ownerEpoch) {
      return;
    }
    FinanceOwnerGuard.instance.assertActive(readOnly: true);
    archivedGoals.assignAll(stored);
  }

  Future<void> _persistReplacement(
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

  SavingsGoal _copyGoal(
    SavingsGoal source, {
    required bool archived,
    DateTime? deletedAt,
    bool replaceDeletedAt = false,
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
      deletedAt: replaceDeletedAt ? deletedAt : source.deletedAt,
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

  @override
  void onAppRefresh() {
    super.onAppRefresh();
    // Refresh all archived goals data after backup restoration
    refresh();
    update(); // Notify all listeners
  }
}
