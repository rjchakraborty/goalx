import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/ledger_math.dart';

typedef _AccountLoader = Future<List<Account>> Function();
typedef _GoalLoader = Future<List<SavingsGoal>> Function();
typedef _TransactionLoader = Future<List<AccountTransaction>> Function();
typedef _OccurrenceLoader = Future<List<GoalOccurrence>> Function();

/// Builds a compact local-finance snapshot shared with Sara.
///
/// This service is read-only. It deliberately excludes notes, UUIDs, Hive IDs,
/// timestamps, and deleted/archived records. Names and goal titles remain
/// because Sara needs the same user-facing labels shown in GoalX.
class GoalXFinancialContextService {
  static const int _maxItemsPerSection = 50;

  GoalXFinancialContextService({
    Future<List<Account>> Function()? loadAccounts,
    Future<List<SavingsGoal>> Function()? loadGoals,
    Future<List<AccountTransaction>> Function()? loadTransactions,
    Future<List<GoalOccurrence>> Function()? loadOccurrences,
    DateTime Function()? clock,
  })  : _loadAccounts = loadAccounts ?? DBHelper.mInstance.getAllAccounts,
        _loadGoals = loadGoals ?? DBHelper.mInstance.getActiveNonCompletedGoals,
        _loadTransactions =
            loadTransactions ?? DBHelper.mInstance.getAllTransactions,
        _loadOccurrences =
            loadOccurrences ?? DBHelper.mInstance.getAllGoalOccurrences,
        _clock = clock ?? DateTime.now;

  final _AccountLoader _loadAccounts;
  final _GoalLoader _loadGoals;
  final _TransactionLoader _loadTransactions;
  final _OccurrenceLoader _loadOccurrences;
  final DateTime Function() _clock;

  /// Only formats a fact produced from a validated current-owner snapshot.
  /// The caller must revalidate that snapshot before displaying the answer.
  static String? localBalanceReply(Map<String, dynamic> context,
      {required Object? currency}) {
    final accounts = context['accounts'];
    final fact = accounts is Map ? accounts['namedBalance'] : null;
    if (fact is! Map || fact['source'] != 'current_full_snapshot' ||
        fact['matchCount'] != 1 || fact['name'] is! String ||
        (fact['name'] as String).trim().isEmpty ||
        fact['recordedBalance'] is! num ||
        !(fact['recordedBalance'] as num).isFinite ||
        currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      return null;
    }
    return '${fact['name']} has a recorded balance of '
        '$currency ${(fact['recordedBalance'] as num).toStringAsFixed(2)}.';
  }

  Future<Map<String, dynamic>> build({String? namedRecordQuery}) async {
    final loaded = await Future.wait<dynamic>([
      _loadAccounts(),
      _loadGoals(),
      _loadTransactions(),
      _loadOccurrences(),
    ]);
    final now = _clock();
    final asOf = _dateOnly(now);
    final namedBalance = namedRecordQuery == null ? null
        : _namedBalance(loaded[0] as List<Account>, namedRecordQuery);
    final accounts = (loaded[0] as List<Account>)
        .where((account) => account.deletedAt == null && !account.archived)
        .toList(growable: false)
      ..sort(_compareAccounts);
    final goals = (loaded[1] as List<SavingsGoal>)
        .where((goal) =>
            goal.deletedAt == null && !goal.archived && !goal.completed)
        .toList(growable: false)
      ..sort(_compareGoals);
    final transactions = (loaded[2] as List<AccountTransaction>)
        .where((transaction) => transaction.deletedAt == null)
        .toList(growable: false);
    final occurrences = (loaded[3] as List<GoalOccurrence>)
        .where((occurrence) => occurrence.deletedAt == null)
        .toList(growable: false);

    final transactionsByGoal = <String, List<AccountTransaction>>{};
    for (final transaction in transactions) {
      transactionsByGoal
          .putIfAbsent(transaction.goalUuid, () => <AccountTransaction>[])
          .add(transaction);
    }
    final occurrencesByGoal = <String, List<GoalOccurrence>>{};
    for (final occurrence in occurrences) {
      occurrencesByGoal
          .putIfAbsent(occurrence.goalUuid, () => <GoalOccurrence>[])
          .add(occurrence);
    }

    final accountItems = accounts
        .take(_maxItemsPerSection)
        .map((account) => _accountContext(account, asOf))
        .toList(growable: false);
    final goalItems = goals
        .take(_maxItemsPerSection)
        .map(
          (goal) => _goalContext(
            goal,
            transactionsByGoal[goal.uuid] ?? const <AccountTransaction>[],
            occurrencesByGoal[goal.uuid] ?? const <GoalOccurrence>[],
            asOf,
            now,
          ),
        )
        .toList(growable: false);

    final totalBalance =
        _sumFinite(accounts.map((item) => item.currentBalance));
    final availableNowBalance = _sumFinite(
      accounts
          .where((account) => _isAvailableForGoals(account, asOf))
          .map((account) => account.currentBalance),
    );
    final trackingOnlyBalance = _sumFinite(
      accounts
          .where((account) =>
              account.goalAvailability == GoalAvailability.trackingOnly.name)
          .map((account) => account.currentBalance),
    );

    return <String, dynamic>{
      'source': 'goalx_local_records',
      'asOfDate': _date(asOf),
      'recordingSemantics': <String, dynamic>{
        'manualRecords': true,
        'bankConnected': false,
        'movesMoney': false,
        'balancesMayDifferFromRealAccounts': true,
        'newSavingsIncreaseAccountBalance': true,
        'goalProgressMayIncludeLegacyAllocations':
            transactions.any((tx) => tx.schemaVersion < 4),
      },
      'accounts': <String, dynamic>{
        if (namedBalance != null) 'namedBalance': namedBalance,
        'activeCount': accounts.length,
        'omittedItemCount':
            (accounts.length - accountItems.length).clamp(0, accounts.length),
        'totalRecordedBalance': _money(totalBalance),
        'availableForGoalsNow': _money(availableNowBalance),
        'trackingOnlyBalance': _money(trackingOnlyBalance),
        'items': accountItems,
      },
      'goals': <String, dynamic>{
        'activeCount': goals.length,
        'omittedItemCount':
            (goals.length - goalItems.length).clamp(0, goals.length),
        'oneTimeCount': goals.where((goal) => !goal.isRecurring).length,
        'recurringContributionCount':
            goals.where((goal) => goal.isRecurringContribution).length,
        'recurringObligationCount':
            goals.where((goal) => goal.isRecurringObligation).length,
        'items': goalItems,
      },
    };
  }

  // Resolve against the full snapshot, before preview limits. Archived matches
  // still make a name ambiguous; deleted records are not current accounts.
  Map<String, dynamic>? _namedBalance(List<Account> all, String query) {
    final matches = all.where((account) {
      final name = account.name.trim();
      return account.deletedAt == null && name.isNotEmpty &&
          RegExp(r'(^|[^\p{L}\p{N}_])' + RegExp.escape(name) +
                  r'($|[^\p{L}\p{N}_])',
              caseSensitive: false, unicode: true).hasMatch(query);
    }).toList(growable: false);
    if (matches.length != 1 || matches.single.archived ||
        !matches.single.currentBalance.isFinite) {
      return null;
    }
    final account = matches.single;
    // Only enrich a complete balance question. Other intents retain the exact
    // existing prompt and tool flow, even when a note contains "balance".
    final balanceQuestion = RegExp(
      r'''^(?:(?:what is|what's|show(?: me)?|tell me) (?:the )?(?:current |recorded )?balance (?:of|for) |balance (?:of|for) )(?:my )?(?:account (?:named )?)?["“]?'''
      + RegExp.escape(account.name.trim()) +
      r'''["”]?[?.!]?(?:\s+do not change any records[.!]?)?$''',
      caseSensitive: false,
    );
    final accountFirstQuestion = RegExp(
      r'''^(?:(?:what is|what's|show(?: me)?|tell me) )?(?:my )?(?:account (?:named )?)?["“]?'''
      + RegExp.escape(account.name.trim()) +
      r'''["”]?(?:['’]s)? (?:current |recorded )?balance[?.!]?(?:\s+do not change any records[.!]?)?$''',
      caseSensitive: false,
    );
    if (!balanceQuestion.hasMatch(query.trim()) &&
        !accountFirstQuestion.hasMatch(query.trim())) {
      return null;
    }
    return {'name': account.name, 'recordedBalance': account.currentBalance,
      'matchCount': 1, 'source': 'current_full_snapshot'};
  }

  static Map<String, dynamic> _accountContext(Account account, DateTime asOf) {
    return <String, dynamic>{
      'name': _safeLabel(account.name),
      'type': account.accountType,
      'recordedBalance': _money(account.currentBalance),
      'goalAvailability': account.goalAvailability,
      'availableForGoalsNow': _isAvailableForGoals(account, asOf),
      if (account.goalAvailability == GoalAvailability.availableFromDate.name &&
          account.availableOn != null)
        'availableOn': _date(account.availableOn!),
    };
  }

  static Map<String, dynamic> _goalContext(
    SavingsGoal goal,
    List<AccountTransaction> transactions,
    List<GoalOccurrence> occurrences,
    DateTime asOf,
    DateTime now,
  ) {
    final common = <String, dynamic>{
      'title': _safeLabel(goal.title ?? 'Untitled goal'),
      'mode': goal.resolvedGoalMode.name,
      'type': goal.type,
      'priority': goal.priority,
    };
    final effectiveTransactions = transactions
        .where((transaction) => !transaction.date.isAfter(now))
        .toList(growable: false);
    final lifetimeNet = _goalNet(effectiveTransactions);
    if (!goal.isRecurring) {
      return <String, dynamic>{
        ...common,
        'savedAmount': _money(lifetimeNet),
        'targetAmount': _money(goal.targetAmount),
        'targetDate': goal.targetDate == null ? null : _date(goal.targetDate!),
        'gap': _money(_nonNegative(goal.targetAmount - lifetimeNet)),
      };
    }

    final validationIssue = GoalScheduleService.validate(goal);
    final window = validationIssue == null
        ? _readOnlyCurrentWindow(goal, occurrences, asOf)
        : null;
    final snapshot = window == null
        ? null
        : GoalScheduleService.calculate(
            goal: goal,
            transactions: effectiveTransactions,
            occurrences: occurrences,
            now: now,
            windowOverride: window,
          );
    final endType = goal.resolvedRecurrenceEndType;

    return <String, dynamic>{
      ...common,
      'cycleAmount': _money(goal.effectiveCycleTarget),
      if (goal.stepUpPercent != null)
        'stepUp': <String, dynamic>{
          'percent': goal.stepUpPercent,
          'intervalMonths': goal.stepUpIntervalMonths,
          'anchorDate':
              _date(goal.stepUpAnchorDate ?? goal.recurrenceAnchorDate!),
          'baseContribution': _money(goal.effectiveCycleTarget),
        },
      'cadence': <String, dynamic>{
        'frequency': goal.resolvedRecurrenceFrequency.name,
        'interval': goal.recurrenceInterval,
        'firstDate': goal.recurrenceAnchorDate == null
            ? null
            : _date(goal.recurrenceAnchorDate!),
        'fundingFrequency': goal.resolvedFundingFrequency.name,
        'carryForward': goal.carryForward,
      },
      'endPolicy': <String, dynamic>{
        'type': endType.name,
        if (endType == RecurrenceEndType.occurrenceCount)
          'occurrenceCount': goal.recurrenceCount,
        if (endType == RecurrenceEndType.endDate)
          'endDate': goal.recurrenceEndDate == null
              ? null
              : _date(goal.recurrenceEndDate!),
      },
      'currentCycle': <String, dynamic>{
        'dueDate': snapshot == null ? null : _date(snapshot.window.dueDate),
        'status': validationIssue == null
            ? (snapshot?.status.name ?? 'notStarted')
            : 'scheduleInvalid',
        'recordedAmount':
            snapshot == null ? null : _money(snapshot.recordedAmount),
        'gap': snapshot == null ? null : _money(snapshot.gap),
        'scheduleEnded': snapshot?.window.scheduleEnded ?? false,
      },
      'overallCorpusTarget': _money(goal.overallTargetAmount),
      'lifetimeNetRecorded': _money(lifetimeNet),
      if (goal.isRecurringObligation && snapshot != null)
        'availableReserve': _money(snapshot.availableReserve),
    };
  }

  /// Reproduces recurring catch-up ordering without materialising cycles.
  static GoalCycleWindow? _readOnlyCurrentWindow(
    SavingsGoal goal,
    List<GoalOccurrence> occurrences,
    DateTime asOf,
  ) {
    final current = GoalScheduleService.currentWindow(goal, asOf);
    if (current == null) return null;

    final occurrenceByUuid = <String, GoalOccurrence>{
      for (final occurrence in occurrences)
        if (occurrence.scheduleVersion == goal.scheduleVersion)
          occurrence.uuid: occurrence,
    };
    for (var index = 0; index <= current.index; index++) {
      final dueDate = GoalScheduleService.dueDateForIndex(goal, index);
      if (!dueDate.isBefore(asOf)) break;
      final candidate = GoalScheduleService.currentWindow(goal, dueDate);
      if (candidate == null) continue;
      final occurrence = occurrenceByUuid[candidate.occurrenceUuid];
      if (occurrence == null || !occurrence.isClosed) return candidate;
    }
    return current;
  }

  static double _goalNet(Iterable<AccountTransaction> transactions) {
    var value = 0.0;
    for (final transaction in transactions) {
      if (!transaction.amount.isFinite) continue;
      value = LedgerMath.addAmounts(
          value,
          transaction.type == TransactionType.credit.name
              ? transaction.amount
              : -transaction.amount);
    }
    return value;
  }

  static bool _isAvailableForGoals(Account account, DateTime asOf) {
    if (account.goalAvailability == GoalAvailability.trackingOnly.name) {
      return false;
    }
    if (account.goalAvailability != GoalAvailability.availableFromDate.name) {
      return true;
    }
    final availableOn = account.availableOn;
    return availableOn != null && !_dateOnly(availableOn).isAfter(asOf);
  }

  static int _compareAccounts(Account left, Account right) {
    final byName = _safeLabel(left.name)
        .toLowerCase()
        .compareTo(_safeLabel(right.name).toLowerCase());
    if (byName != 0) return byName;
    final byType = left.accountType.compareTo(right.accountType);
    return byType != 0 ? byType : left.uuid.compareTo(right.uuid);
  }

  static int _compareGoals(SavingsGoal left, SavingsGoal right) {
    final byTitle = _safeLabel(left.title ?? '')
        .toLowerCase()
        .compareTo(_safeLabel(right.title ?? '').toLowerCase());
    if (byTitle != 0) return byTitle;
    final byMode = left.goalMode.compareTo(right.goalMode);
    return byMode != 0 ? byMode : left.uuid.compareTo(right.uuid);
  }

  static double _sumFinite(Iterable<double> values) => values
      .where((value) => value.isFinite)
      .fold<double>(0, (sum, value) => sum + value);

  static double _nonNegative(double value) => value < 0 ? 0 : value;

  static double? _money(double? value) {
    if (value == null || !value.isFinite) return null;
    return (value * 100).roundToDouble() / 100;
  }

  static String _safeLabel(String value) {
    final normalized = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    return String.fromCharCodes(normalized.runes.take(80));
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static String _date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';
}
