import 'dart:math' as math;

import 'package:get/get.dart';

import '../database/DBHelper.dart';
import '../models/account_transaction.dart';
import '../models/goal_occurrence.dart';
import '../models/savings_goal.dart';
import 'goal_schedule_service.dart';
import 'finance_owner_guard.dart';
import 'ledger_math.dart';
import 'notification_service.dart';
import 'sync_outbox_service.dart';

class RecurringGoalResult {
  const RecurringGoalResult._(this.isSuccess, this.message, this.occurrence);

  final bool isSuccess;
  final String message;
  final GoalOccurrence? occurrence;

  factory RecurringGoalResult.success(
          String message, GoalOccurrence occurrence) =>
      RecurringGoalResult._(true, message, occurrence);
  factory RecurringGoalResult.failure(String message) =>
      RecurringGoalResult._(false, message, null);
}

/// Persisted readiness result for changing a recurring schedule.
///
/// A schedule revision is only safe after every meaningful open cycle at or
/// before the current boundary is resolved. Future placeholder occurrences
/// without funding are ignored because the app may materialize one merely to
/// prepare the Add funds action.
class RecurringScheduleRevisionState {
  const RecurringScheduleRevisionState({
    required this.canRevise,
    required this.message,
    required this.unresolvedOccurrences,
    this.nextAnchor,
    this.preservesFirstCycle = false,
  });

  final bool canRevise;
  final String message;
  final List<GoalOccurrence> unresolvedOccurrences;
  final DateTime? nextAnchor;
  final bool preservesFirstCycle;
}

/// Reversible tombstone set created while applying one schedule revision.
///
/// The snapshots let [GoalController] restore occurrence state if the matching
/// goal write cannot be added to the durable sync outbox.
class RecurringScheduleRevisionCleanup {
  const RecurringScheduleRevisionCleanup._({
    required List<GoalOccurrence> previousOccurrences,
  }) : _previousOccurrences = previousOccurrences;

  final List<GoalOccurrence> _previousOccurrences;

  List<String> get retiredOccurrenceUuids => List.unmodifiable(
        _previousOccurrences.map((occurrence) => occurrence.uuid),
      );

  bool get isEmpty => _previousOccurrences.isEmpty;
}

/// Owns persisted recurring-cycle actions. It never moves money automatically.
class RecurringGoalService extends GetxService {
  static RecurringGoalService get to => Get.find();

  final DBHelper _db = DBHelper.mInstance;
  bool _saving = false;
  Future<void> _occurrenceWriteQueue = Future<void>.value();

  Future<GoalOccurrence?> ensureCurrentOccurrence(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    if (!goal.isRecurring) return null;
    final resolvedNow = now ?? DateTime.now();
    final window = GoalScheduleService.currentWindow(goal, resolvedNow);
    if (window == null) return null;
    await _ensureOccurrencesThrough(goal, window.index);
    return _db.getGoalOccurrenceByUuid(window.occurrenceUuid);
  }

  Future<GoalOccurrence?> ensureNextOpenOccurrence(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    if (!goal.isRecurring) return null;
    final currentWindow = GoalScheduleService.currentWindow(
      goal,
      now ?? DateTime.now(),
    );
    if (currentWindow == null) return null;
    await _ensureOccurrencesThrough(goal, currentWindow.index);

    final existing = (await _db.getGoalOccurrences(goal.uuid))
        .where((occurrence) =>
            occurrence.deletedAt == null &&
            occurrence.scheduleVersion == goal.scheduleVersion &&
            !occurrence.isClosed)
        .toList(growable: false)
      ..sort((left, right) => left.dueDate.compareTo(right.dueDate));
    if (existing.isNotEmpty) return existing.first;

    for (var index = currentWindow.index + 1; index < 10000; index++) {
      final window = GoalScheduleService.windowForIndex(goal, index);
      if (window == null) return null;
      await _ensureOccurrencesThrough(goal, index);
      final occurrence = await _db.getGoalOccurrenceByUuid(
        window.occurrenceUuid,
      );
      if (occurrence != null &&
          occurrence.deletedAt == null &&
          !occurrence.isClosed) {
        return occurrence;
      }
    }
    return null;
  }

  Future<RecurringScheduleRevisionState> inspectScheduleRevision(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    final resolvedNow = now ?? DateTime.now();
    final window = goal.isRecurring && !goal.completed
        ? GoalScheduleService.currentWindow(goal, resolvedNow)
        : null;
    if (window == null) {
      return evaluateScheduleRevision(goal,
          occurrences: const [], transactions: const [], now: resolvedNow);
    }
    await _ensureOccurrencesThrough(goal, window.index);
    final occurrences = await _db.getGoalOccurrences(goal.uuid);
    final transactions = await _db.getAllTransactionsForGoalUuid(goal.uuid);
    return evaluateScheduleRevision(goal,
        occurrences: occurrences, transactions: transactions, now: resolvedNow);
  }

  /// Pure readiness over detached records. Does not construct a service, query
  /// storage, materialize missing cycles or change supplied lists/objects.
  static RecurringScheduleRevisionState evaluateScheduleRevision(
    SavingsGoal goal, {
    required List<GoalOccurrence> occurrences,
    required List<AccountTransaction> transactions,
    required DateTime now,
  }) {
    if (!goal.isRecurring) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message: 'This goal does not have a recurring schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }
    if (goal.completed) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'Reopen this finished plan before changing its schedule, corpus, or funding rules.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }

    final currentWindow = GoalScheduleService.currentWindow(goal, now);
    if (currentWindow == null) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'Current cycle status could not be verified. Retry before changing the schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }

    // Match the existing goal-scoped data-source reads when the caller passes
    // a complete detached finance snapshot rather than prefiltered rows.
    final scopedOccurrences = occurrences.where((occurrence) =>
        occurrence.goalUuid == goal.uuid && occurrence.deletedAt == null);
    final scopedTransactions = transactions.where((transaction) =>
        transaction.goalUuid == goal.uuid && transaction.deletedAt == null)
        .toList(growable: false);

    final boundary = _dateOnly(currentWindow.dueDate);
    final today = _dateOnly(now);
    final first = scopedOccurrences.where(
        (row) => row.uuid == currentWindow.occurrenceUuid).toList();
    // A materialized first cycle is a placeholder until its due day, provided
    // neither it nor any other cycle in this schedule has recorded activity.
    // Closed history from earlier schedule versions remains untouched.
    final unstarted = currentWindow.index == 0 &&
        boundary.isAfter(today) &&
        first.length == 1 &&
        scopedTransactions.every((transaction) => scopedOccurrences.any((row) =>
            row.scheduleVersion < goal.scheduleVersion && row.isClosed &&
            _hasLinkedFunding(row, [transaction]))) &&
        scopedOccurrences
            .where((row) => row.scheduleVersion == goal.scheduleVersion)
            .every((row) => _isDisposableFuturePlaceholder(row,
                boundary: today, transactions: scopedTransactions)) &&
        scopedOccurrences.where((row) => !row.isClosed).every((row) =>
            _isDisposableFuturePlaceholder(row,
                boundary: today, transactions: scopedTransactions));
    if (unstarted) {
      return RecurringScheduleRevisionState(
        canRevise: true,
        message: 'The first contribution and past cycle history will be preserved.',
        unresolvedOccurrences: const [],
        nextAnchor: boundary,
        preservesFirstCycle: true,
      );
    }
    final unresolved = scopedOccurrences
        .where((occurrence) =>
            occurrence.deletedAt == null &&
            !occurrence.isClosed &&
            !_isDisposableFuturePlaceholder(
              occurrence,
              boundary: boundary,
              transactions: scopedTransactions,
            ))
        .toList(growable: false)
      ..sort((left, right) => left.dueDate.compareTo(right.dueDate));
    if (unresolved.isNotEmpty) {
      final firstDue = _readableDate(unresolved.first.dueDate);
      final cycleLabel = unresolved.length == 1
          ? 'the open cycle due $firstDue'
          : '${unresolved.length} open cycles, starting with $firstDue';
      return RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'Resolve $cycleLabel before changing or finishing this plan. Review cycle history to mark it complete or skip it.',
        unresolvedOccurrences: List.unmodifiable(unresolved),
      );
    }

    final current = scopedOccurrences.where(
      (occurrence) => occurrence.uuid == currentWindow.occurrenceUuid,
    );
    if (current.length != 1 || !current.single.isClosed) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'Current cycle status could not be verified. Retry before changing the schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }

    final nextWindow = GoalScheduleService.windowForIndex(
      goal,
      currentWindow.index + 1,
    );
    if (nextWindow == null) {
      return const RecurringScheduleRevisionState(
        canRevise: false,
        message:
            'This plan has no later cycle. Reopen the final cycle before changing its schedule.',
        unresolvedOccurrences: <GoalOccurrence>[],
      );
    }
    return RecurringScheduleRevisionState(
      canRevise: true,
      message: 'Past cycles and their transactions will stay unchanged.',
      unresolvedOccurrences: const <GoalOccurrence>[],
      nextAnchor: _dateOnly(nextWindow.dueDate),
    );
  }

  /// Tombstones stale, unfunded future rows from superseded schedules.
  ///
  /// Goal details may materialize the next open cycle to prepare an Add funds
  /// action. Once the schedule changes, that pristine row must not later age
  /// into an old-plan blocker. Meaningful history is never retired here.
  Future<RecurringScheduleRevisionCleanup> retireSupersededFuturePlaceholders({
    required SavingsGoal previousGoal,
    required SavingsGoal revisedGoal,
    DateTime? now,
  }) async {
    if (previousGoal.uuid != revisedGoal.uuid ||
        !previousGoal.isRecurring ||
        !revisedGoal.isRecurring ||
        revisedGoal.scheduleVersion != previousGoal.scheduleVersion + 1) {
      throw StateError('The recurring schedule revision is invalid.');
    }

    final resolvedNow = now ?? DateTime.now();
    final revision = await inspectScheduleRevision(
      previousGoal,
      now: resolvedNow,
    );
    if (!revision.canRevise || revision.nextAnchor == null) {
      throw StateError(revision.message);
    }

    return _serializeOccurrenceWrite(() => _retireSupersededFuturePlaceholders(
        previousGoal,
        boundary: _dateOnly(
          revision.preservesFirstCycle ? resolvedNow :
              GoalScheduleService.currentWindow(previousGoal, resolvedNow)!.dueDate,
        ),
      ));
  }

  Future<RecurringScheduleRevisionCleanup> _retireSupersededFuturePlaceholders(
    SavingsGoal previousGoal, {
    required DateTime boundary,
  }) async {
    final occurrences = await _db.getGoalOccurrences(previousGoal.uuid);
    final transactions =
        await _db.getAllTransactionsForGoalUuid(previousGoal.uuid);
    final candidates = occurrences
        .where((occurrence) =>
            occurrence.scheduleVersion <= previousGoal.scheduleVersion &&
            _isDisposableFuturePlaceholder(
              occurrence,
              boundary: boundary,
              transactions: transactions,
            ))
        .map(_copyOccurrence)
        .toList(growable: false);
    if (candidates.isEmpty) {
      return const RecurringScheduleRevisionCleanup._(
        previousOccurrences: <GoalOccurrence>[],
      );
    }

    final retiredAt = DateTime.now();
    try {
      // Persist the complete local transition before publishing any outbox
      // key. A sync started by the first key therefore reads a coherent set.
      for (final snapshot in candidates) {
        final occurrence = _copyOccurrence(snapshot)..deletedAt = retiredAt;
        await _db.putGoalOccurrence(occurrence);
      }
      for (final snapshot in candidates) {
        final occurrence = await _db.getGoalOccurrenceByUuid(snapshot.uuid);
        if (occurrence != null) await _markDirty(occurrence);
      }
    } catch (_) {
      await _restoreRevisionCleanup(candidates);
      rethrow;
    }
    return RecurringScheduleRevisionCleanup._(
      previousOccurrences: List.unmodifiable(candidates),
    );
  }

  /// Restores a cleanup if the matching goal revision fails to persist.
  Future<void> rollbackScheduleRevisionCleanup(
    RecurringScheduleRevisionCleanup cleanup,
  ) {
    return _serializeOccurrenceWrite(() =>
        _restoreRevisionCleanup(cleanup._previousOccurrences));
  }

  /// Pure frozen cleanup for a reviewed transition. The caller supplies the
  /// clock once; replay must use these exact records, not evaluate again.
  static List<Map<String, dynamic>> planScheduleRevisionCleanup({
    required SavingsGoal previousGoal,
    required SavingsGoal revisedGoal,
    required List<GoalOccurrence> occurrences,
    required List<AccountTransaction> transactions,
    required DateTime now,
    required DateTime retiredAt,
  }) {
    if (previousGoal.uuid != revisedGoal.uuid ||
        revisedGoal.scheduleVersion != previousGoal.scheduleVersion + 1) {
      throw StateError('The recurring schedule revision is invalid.');
    }
    final readiness = evaluateScheduleRevision(previousGoal,
        occurrences: occurrences, transactions: transactions, now: now);
    if (!readiness.canRevise || readiness.nextAnchor == null) {
      throw StateError(readiness.message);
    }
    final boundary = _dateOnly(
        readiness.preservesFirstCycle ? now :
            GoalScheduleService.currentWindow(previousGoal, now)!.dueDate);
    return occurrences.where((row) => row.goalUuid == previousGoal.uuid &&
        row.scheduleVersion <= previousGoal.scheduleVersion &&
        _isDisposableFuturePlaceholder(row, boundary: boundary,
            transactions: transactions)).map((row) {
      final after = _copyOccurrence(row)
        ..deletedAt = retiredAt
        ..updatedAt = retiredAt;
      return <String, dynamic>{'key': row.id, 'before': row.toJson(), 'after': after.toJson()};
    }).toList(growable: false);
  }

  Future<void> _restoreRevisionCleanup(
    List<GoalOccurrence> previousOccurrences,
  ) async {
    final restored = <GoalOccurrence>[];
    for (final snapshot in previousOccurrences) {
      final occurrence = _copyOccurrence(snapshot);
      await _db.putGoalOccurrence(occurrence);
      restored.add(occurrence);
    }
    // If an earlier outbox key was durable, publish the restored state too.
    // The bumped timestamp ensures that a partially uploaded tombstone cannot
    // win a later last-write-wins merge.
    for (final occurrence in restored) {
      try {
        await _markDirty(occurrence);
      } catch (_) {
        // Preserve the original failure; a later full sync sees this newer
        // local correction even when no new outbox key can be written now.
      }
    }
  }

  Future<RecurringGoalSnapshot?> snapshot(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    if (!goal.isRecurring) return null;
    final resolvedNow = now ?? DateTime.now();
    final currentWindow = GoalScheduleService.currentWindow(goal, resolvedNow);
    if (currentWindow == null) return null;
    await _ensureOccurrencesThrough(goal, currentWindow.index);
    final transactions = await _db.getAllTransactionsForGoalUuid(goal.uuid);
    final occurrences = await _db.getGoalOccurrences(goal.uuid);
    GoalCycleWindow? windowOverride;
    final today =
        DateTime(resolvedNow.year, resolvedNow.month, resolvedNow.day);
    final overdue = occurrences
        .where((occurrence) =>
            occurrence.deletedAt == null &&
            occurrence.scheduleVersion == goal.scheduleVersion &&
            occurrence.resolvedStatus == GoalOccurrenceStatus.open &&
            DateTime(
              occurrence.dueDate.year,
              occurrence.dueDate.month,
              occurrence.dueDate.day,
            ).isBefore(today))
        .toList(growable: false)
      ..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    if (overdue.isNotEmpty) {
      final occurrence = overdue.first;
      windowOverride = GoalCycleWindow(
        index: _indexForOccurrence(goal, occurrence, currentWindow.index),
        start: occurrence.windowStart,
        dueDate: occurrence.dueDate,
        cycleKey: occurrence.cycleKey,
        occurrenceUuid: occurrence.uuid,
      );
    }
    return GoalScheduleService.calculate(
      goal: goal,
      transactions: transactions,
      occurrences: occurrences,
      now: resolvedNow,
      windowOverride: windowOverride,
    );
  }

  Future<List<GoalOccurrence>> history(
    SavingsGoal goal, {
    DateTime? now,
  }) async {
    if (!goal.isRecurring) return const [];
    await ensureCurrentOccurrence(goal, now: now);
    final items = await _db.getGoalOccurrences(goal.uuid);
    final transactions = await _db.getAllTransactionsForGoalUuid(goal.uuid);
    final linkedOccurrenceKeys = transactions
        .where((transaction) =>
            transaction.deletedAt == null &&
            transaction.goalOccurrenceKey != null)
        .map((transaction) => transaction.goalOccurrenceKey!)
        .toSet();
    final today = _dateOnly(now ?? DateTime.now());
    final visible = items
        .where((occurrence) =>
            occurrence.deletedAt == null &&
            (occurrence.scheduleVersion == goal.scheduleVersion ||
                occurrence.isClosed ||
                _hasPersistedCycleState(occurrence) ||
                linkedOccurrenceKeys.contains(occurrence.uuid) ||
                !_dateOnly(occurrence.dueDate).isAfter(today)))
        .toList(growable: false);
    visible.sort((left, right) {
      final leftNeedsResolution =
          !left.isClosed && left.scheduleVersion < goal.scheduleVersion;
      final rightNeedsResolution =
          !right.isClosed && right.scheduleVersion < goal.scheduleVersion;
      if (leftNeedsResolution != rightNeedsResolution) {
        return leftNeedsResolution ? -1 : 1;
      }
      if (leftNeedsResolution) return left.dueDate.compareTo(right.dueDate);
      return right.dueDate.compareTo(left.dueDate);
    });
    return visible;
  }

  Future<void> setOccurrencesDeleted(
    String goalUuid,
    DateTime? deletedAt,
  ) {
    return _serializeOccurrenceWrite(() => _setOccurrencesDeleted(goalUuid, deletedAt));
  }

  Future<void> _setOccurrencesDeleted(
    String goalUuid,
    DateTime? deletedAt,
  ) async {
    final occurrences = (await _db.getAllGoalOccurrences(
      includeDeleted: true,
    ))
        .where((occurrence) =>
            occurrence.goalUuid == goalUuid &&
            (deletedAt == null || occurrence.deletedAt == null))
        .map(_copyOccurrence)
        .toList(growable: false);
    final previous = <String, GoalOccurrence>{
      for (final occurrence in occurrences)
        occurrence.uuid: _copyOccurrence(occurrence),
    };
    try {
      for (final occurrence in occurrences) {
        occurrence.deletedAt = deletedAt;
        await _db.putGoalOccurrence(occurrence);
        await _markDirty(occurrence);
      }
    } catch (_) {
      for (final occurrence in occurrences) {
        final snapshot = previous[occurrence.uuid];
        if (snapshot != null) {
          await _db.putGoalOccurrence(snapshot, bumpTimestamp: false);
        }
      }
      rethrow;
    }
  }

  Future<void> _ensureOccurrencesThrough(SavingsGoal goal, int endIndex) async {
    return _serializeOccurrenceWrite(() => _materializeOccurrencesThrough(goal, endIndex));
  }

  Future<T> _serializeOccurrenceWrite<T>(Future<T> Function() work) =>
      FinanceOwnerGuard.instance.runFinancial(() {
        final operation = _occurrenceWriteQueue.then((_) => work());
        _occurrenceWriteQueue = operation.then<void>((_) {}, onError: (_, __) {});
        return operation;
      });

  Future<void> _materializeOccurrencesThrough(
    SavingsGoal goal,
    int endIndex,
  ) async {
    for (var index = 0; index <= endIndex; index++) {
      final dueDate = GoalScheduleService.dueDateForIndex(goal, index);
      if (goal.resolvedRecurrenceEndType == RecurrenceEndType.endDate &&
          dueDate.isAfter(goal.recurrenceEndDate!)) {
        break;
      }
      final previousDue = index == 0
          ? null
          : GoalScheduleService.dueDateForIndex(goal, index - 1);
      final anchor = goal.recurrenceAnchorDate!;
      final created = DateTime(
        goal.created_at.year,
        goal.created_at.month,
        goal.created_at.day,
      );
      final firstDue = DateTime(anchor.year, anchor.month, anchor.day);
      final start = index == 0
          ? (created.isBefore(firstDue) ? created : firstDue)
          : previousDue!.add(const Duration(days: 1));
      final cycleKey = 'v${goal.scheduleVersion}:'
          '${dueDate.year.toString().padLeft(4, '0')}-'
          '${dueDate.month.toString().padLeft(2, '0')}-'
          '${dueDate.day.toString().padLeft(2, '0')}';
      final uuid = GoalOccurrence.deterministicUuid(
        goalUuid: goal.uuid,
        scheduleVersion: goal.scheduleVersion,
        cycleKey: cycleKey,
      );
      if (await _db.getGoalOccurrenceByUuid(uuid) != null) continue;
      final occurrence = GoalOccurrence(
        uuid: uuid,
        goalUuid: goal.uuid,
        cycleKey: cycleKey,
        windowStart: start,
        dueDate: dueDate,
        targetAmount: GoalScheduleService.contributionTargetOn(goal, dueDate),
        scheduleVersion: goal.scheduleVersion,
      );
      await _db.putGoalOccurrence(occurrence);
      try {
        await _markDirty(occurrence);
      } catch (_) {
        await _db.deleteGoalOccurrenceByUuid(occurrence.uuid);
        rethrow;
      }
    }
  }

  int _indexForOccurrence(
    SavingsGoal goal,
    GoalOccurrence occurrence,
    int currentIndex,
  ) {
    for (var index = 0; index <= currentIndex; index++) {
      if (GoalScheduleService.dueDateForIndex(goal, index) ==
          DateTime(
            occurrence.dueDate.year,
            occurrence.dueDate.month,
            occurrence.dueDate.day,
          )) {
        return index;
      }
    }
    return 0;
  }

  Future<RecurringGoalResult> fulfillCurrent(
    SavingsGoal goal, {
    DateTime? now,
  }) => FinanceOwnerGuard.instance.runFinancial(() => _fulfillCurrent(goal, now: now));

  Future<RecurringGoalResult> _fulfillCurrent(SavingsGoal goal, {DateTime? now}) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    _saving = true;
    try {
      final snapshotValue = await snapshot(goal, now: now);
      if (snapshotValue == null) {
        return RecurringGoalResult.failure('Recurring schedule is invalid.');
      }
      if (snapshotValue.occurrence?.resolvedStatus ==
          GoalOccurrenceStatus.skipped) {
        return RecurringGoalResult.failure(
            'Reopen this skipped cycle before marking it paid.');
      }
      if (snapshotValue.recordedAmount + 0.000001 <
          snapshotValue.targetAmount) {
        return RecurringGoalResult.failure(
          'Add ${snapshotValue.gap.toStringAsFixed(2)} more before marking this cycle paid.',
        );
      }
      final occurrence = _copyOccurrence(snapshotValue.occurrence ??
          GoalScheduleService.occurrenceForWindow(goal, snapshotValue.window));
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = snapshotValue.targetAmount
        ..fulfilledAt = now ?? DateTime.now();
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success(
        goal.isRecurringObligation
            ? 'Cycle marked as paid.'
            : 'Saving cycle marked complete.',
        occurrence,
      );
    } finally {
      _saving = false;
    }
  }

  Future<RecurringGoalResult> skipCurrent(
    SavingsGoal goal, {
    DateTime? now,
    String? note,
  }) => FinanceOwnerGuard.instance.runFinancial(() => _skipCurrent(goal, now: now, note: note));

  Future<RecurringGoalResult> _skipCurrent(SavingsGoal goal, {DateTime? now, String? note}) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    _saving = true;
    try {
      final snapshotValue = await snapshot(goal, now: now);
      if (snapshotValue == null) {
        return RecurringGoalResult.failure('Recurring schedule is invalid.');
      }
      if (snapshotValue.fulfilled) {
        return RecurringGoalResult.failure(
            'Reopen this paid cycle before skipping it.');
      }
      final occurrence = _copyOccurrence(snapshotValue.occurrence ??
          GoalScheduleService.occurrenceForWindow(goal, snapshotValue.window));
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.skipped.name
        ..fulfilledAmount = 0
        ..fulfilledAt = now ?? DateTime.now()
        ..note = note;
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success('Cycle skipped.', occurrence);
    } finally {
      _saving = false;
    }
  }

  Future<RecurringGoalResult> reopenCurrent(
    SavingsGoal goal, {
    DateTime? now,
  }) => FinanceOwnerGuard.instance.runFinancial(() => _reopenCurrent(goal, now: now));

  Future<RecurringGoalResult> _reopenCurrent(SavingsGoal goal, {DateTime? now}) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    _saving = true;
    try {
      final snapshotValue = await snapshot(goal, now: now);
      if (snapshotValue == null) {
        return RecurringGoalResult.failure('Recurring schedule is invalid.');
      }
      final occurrence = snapshotValue.occurrence == null ? null : _copyOccurrence(snapshotValue.occurrence!);
      if (occurrence == null) {
        return RecurringGoalResult.failure('This cycle has no saved status.');
      }
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.open.name
        ..fulfilledAmount = 0
        ..fulfilledAt = null;
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success('Cycle reopened.', occurrence);
    } finally {
      _saving = false;
    }
  }

  Future<RecurringGoalResult> reopenOccurrence(
    SavingsGoal goal,
    String occurrenceUuid,
  ) => FinanceOwnerGuard.instance.runFinancial(() => _reopenOccurrence(goal, occurrenceUuid));

  Future<RecurringGoalResult> _reopenOccurrence(SavingsGoal goal, String occurrenceUuid) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    _saving = true;
    try {
      final stored = await _db.getGoalOccurrenceByUuid(occurrenceUuid);
      final occurrence = stored == null ? null : _copyOccurrence(stored);
      if (occurrence == null ||
          occurrence.deletedAt != null ||
          occurrence.goalUuid != goal.uuid) {
        return RecurringGoalResult.failure('Recurring cycle was not found.');
      }
      if (occurrence.scheduleVersion != goal.scheduleVersion) {
        return RecurringGoalResult.failure(
          'Cycles from a previous schedule cannot be reopened.',
        );
      }
      if (!occurrence.isClosed) {
        return RecurringGoalResult.failure('This cycle is already open.');
      }
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.open.name
        ..fulfilledAmount = 0
        ..fulfilledAt = null;
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success('Cycle reopened.', occurrence);
    } finally {
      _saving = false;
    }
  }

  Future<RecurringGoalResult> fulfillOccurrence(
    SavingsGoal goal,
    String occurrenceUuid, {
    DateTime? now,
  }) => FinanceOwnerGuard.instance.runFinancial(() => _fulfillOccurrence(goal, occurrenceUuid, now: now));

  Future<RecurringGoalResult> _fulfillOccurrence(SavingsGoal goal, String occurrenceUuid, {DateTime? now}) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    if (goal.completed) {
      return RecurringGoalResult.failure(
          'Reopen this recurring plan before resolving a cycle.');
    }
    _saving = true;
    try {
      final occurrence = await _openOccurrence(goal, occurrenceUuid);
      if (occurrence == null) {
        return RecurringGoalResult.failure(
            'This open recurring cycle was not found.');
      }
      final recorded = await _recordedForOccurrence(
        goal,
        occurrence,
        now: now ?? DateTime.now(),
      );
      if (recorded + 0.000001 < occurrence.targetAmount) {
        final gap = occurrence.targetAmount - recorded;
        return RecurringGoalResult.failure(
          'Add ${gap.toStringAsFixed(2)} more to this cycle, or mark it skipped.',
        );
      }
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.fulfilled.name
        ..fulfilledAmount = occurrence.targetAmount
        ..fulfilledAt = now ?? DateTime.now();
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success(
        goal.isRecurringObligation
            ? 'Previous cycle marked as paid.'
            : 'Previous cycle marked complete.',
        occurrence,
      );
    } finally {
      _saving = false;
    }
  }

  Future<RecurringGoalResult> skipOccurrence(
    SavingsGoal goal,
    String occurrenceUuid, {
    DateTime? now,
    String? note,
  }) => FinanceOwnerGuard.instance.runFinancial(() => _skipOccurrence(goal, occurrenceUuid, now: now, note: note));

  Future<RecurringGoalResult> _skipOccurrence(SavingsGoal goal, String occurrenceUuid, {DateTime? now, String? note}) async {
    if (_saving) {
      return RecurringGoalResult.failure(
          'Another cycle update is still being saved.');
    }
    if (goal.completed) {
      return RecurringGoalResult.failure(
          'Reopen this recurring plan before resolving a cycle.');
    }
    _saving = true;
    try {
      final occurrence = await _openOccurrence(goal, occurrenceUuid);
      if (occurrence == null) {
        return RecurringGoalResult.failure(
            'This open recurring cycle was not found.');
      }
      final previous = _copyOccurrence(occurrence);
      occurrence
        ..status = GoalOccurrenceStatus.skipped.name
        ..fulfilledAmount = 0
        ..fulfilledAt = now ?? DateTime.now()
        ..note = note;
      await _persistChange(occurrence, previous);
      await _reconcileReminders(goal);
      return RecurringGoalResult.success(
        'Previous cycle marked as skipped. No funding record changed.',
        occurrence,
      );
    } finally {
      _saving = false;
    }
  }

  Future<GoalOccurrence?> _openOccurrence(
    SavingsGoal goal,
    String occurrenceUuid,
  ) async {
    final occurrence = await _db.getGoalOccurrenceByUuid(occurrenceUuid);
    if (occurrence == null ||
        occurrence.deletedAt != null ||
        occurrence.goalUuid != goal.uuid ||
        occurrence.scheduleVersion > goal.scheduleVersion ||
        occurrence.isClosed) {
      return null;
    }
    return _copyOccurrence(occurrence);
  }

  Future<double> _recordedForOccurrence(
    SavingsGoal goal,
    GoalOccurrence occurrence, {
    required DateTime now,
  }) async {
    final transactions = (await _db.getAllTransactionsForGoalUuid(goal.uuid))
        .where((transaction) =>
            transaction.deletedAt == null && !transaction.date.isAfter(now))
        .toList(growable: false);
    double effect(AccountTransaction transaction) =>
        transaction.type == TransactionType.credit.name
            ? transaction.amount
            : -transaction.amount;
    if (goal.isRecurringObligation) {
      final lifetimeNet = transactions.fold<double>(
          0, (sum, item) => LedgerMath.addAmounts(sum, effect(item)));
      final occurrences = await _db.getGoalOccurrences(goal.uuid);
      final consumed = occurrences
          .where((item) =>
              item.uuid != occurrence.uuid &&
              item.deletedAt == null &&
              item.resolvedStatus == GoalOccurrenceStatus.fulfilled)
          .fold<double>(0,
              (sum, item) => LedgerMath.addAmounts(sum, item.fulfilledAmount));
      return math
          .max(0, LedgerMath.subtractAmounts(lifetimeNet, consumed))
          .toDouble();
    }
    final cycleNet = transactions.where((transaction) {
      if (transaction.goalOccurrenceKey != null) {
        return transaction.goalOccurrenceKey == occurrence.uuid;
      }
      final date = _dateOnly(transaction.date);
      return !date.isBefore(_dateOnly(occurrence.windowStart)) &&
          !date.isAfter(_dateOnly(occurrence.dueDate));
    }).fold<double>(0, (sum, item) => LedgerMath.addAmounts(sum, effect(item)));
    return math.max(0, cycleNet).toDouble();
  }

  Future<void> _markDirty(GoalOccurrence occurrence) async {
    if (Get.isRegistered<SyncOutboxService>()) {
      await SyncOutboxService.to.markDirty('goalOccurrence', occurrence.uuid);
    }
  }

  static GoalOccurrence _copyOccurrence(GoalOccurrence occurrence) =>
      GoalOccurrence.fromJson(occurrence.toJson());

  static bool _isDisposableFuturePlaceholder(
    GoalOccurrence occurrence, {
    required DateTime boundary,
    required List<AccountTransaction> transactions,
  }) {
    if (!_dateOnly(occurrence.dueDate).isAfter(boundary) ||
        _hasPersistedCycleState(occurrence)) {
      return false;
    }
    return !_hasLinkedFunding(occurrence, transactions);
  }

  static bool _hasPersistedCycleState(GoalOccurrence occurrence) =>
      occurrence.resolvedStatus != GoalOccurrenceStatus.open ||
      occurrence.fulfilledAmount.abs() > 0.000001 ||
      occurrence.fulfilledAt != null ||
      (occurrence.note?.trim().isNotEmpty ?? false);

  static bool _hasLinkedFunding(
    GoalOccurrence occurrence,
    List<AccountTransaction> transactions,
  ) =>
      transactions.any(
        (transaction) =>
            transaction.deletedAt == null &&
            (transaction.goalOccurrenceKey == occurrence.uuid ||
                (transaction.goalOccurrenceKey == null &&
                    !_dateOnly(transaction.date)
                        .isBefore(_dateOnly(occurrence.windowStart)) &&
                    !_dateOnly(transaction.date)
                        .isAfter(_dateOnly(occurrence.dueDate)))),
      );

  Future<void> _persistChange(
    GoalOccurrence occurrence,
    GoalOccurrence previous,
  ) async {
    await _db.putGoalOccurrence(occurrence);
    try {
      await _markDirty(occurrence);
    } catch (_) {
      await _db.putGoalOccurrence(previous, bumpTimestamp: false);
      rethrow;
    }
  }

  Future<void> _reconcileReminders(SavingsGoal goal) async {
    if (!Get.isRegistered<NotificationService>()) return;
    await NotificationService.to.scheduleGoalReminder(goal);
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static String _readableDate(DateTime value) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${value.day} ${months[value.month - 1]} ${value.year}';
  }
}
