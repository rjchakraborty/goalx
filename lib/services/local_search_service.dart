import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/search_result.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/theme/app_icons.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/services/ledger_math.dart';

/// Defines which data sources to include in search results.
enum SearchScope { all, goalsOnly, accountsOnly, transactionsOnly }

/// Centralized local search service.
///
/// Searches goals (by name), transactions (by notes, account name, amount,
/// related goal name), and accounts (by name). Supports additional date-range
/// and type filtering via [FilterConfig].
class LocalSearchService {
  LocalSearchService._();

  /// Newest activity first, with a deterministic order for identical dates.
  static int compareTransactions(AccountTransaction a, AccountTransaction b) {
    final dateOrder = b.date.compareTo(a.date);
    return dateOrder == 0 ? a.uuid.compareTo(b.uuid) : dateOrder;
  }

  /// Perform a search across the requested [scope].
  ///
  /// Returns a list of [SearchResult] objects ordered by type
  /// (goals → accounts → transactions).
  /// Empty-query browsing is opt-in. [goalUuid] limits transaction rows only;
  /// [scope] continues to decide which entity types are included.
  static List<SearchResult> search(
    String query,
    SearchScope scope, {
    bool allowEmptyQuery = false,
    String? goalUuid,
  }) {
    if (query.trim().isEmpty && !allowEmptyQuery) return [];

    final q = query.trim().toLowerCase();
    final results = <SearchResult>[];

    if (scope == SearchScope.all || scope == SearchScope.goalsOnly) {
      results.addAll(_searchGoals(q));
    }

    if (scope == SearchScope.all || scope == SearchScope.accountsOnly) {
      results.addAll(_searchAccounts(q));
    }

    if (scope == SearchScope.all || scope == SearchScope.transactionsOnly) {
      results.addAll(_searchTransactions(q,
          goalUuid: goalUuid,
          preciseAmounts: allowEmptyQuery || goalUuid != null));
    }

    return results;
  }

  /// Apply [FilterConfig] on top of search results.
  static List<SearchResult> applyFilters(
      List<SearchResult> results, FilterConfig config) {
    return config.apply(results);
  }

  // ─── Private helpers ─────────────────────────────────────────────

  static List<SearchResult> _searchGoals(String q) {
    final results = <SearchResult>[];
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '₹';

    // Active goals
    for (final goal in GoalController.to.goals) {
      if (goal.deletedAt != null) continue;
      if (goal.title?.toLowerCase().contains(q) == true) {
        final saved = _goalSavedAmount(goal.uuid);
        results.add(SearchResult(
          type: SearchResultType.goal,
          title: goal.title ?? 'Unnamed Goal',
          subtitle: _goalSubtitle(goal, saved, currencySymbol),
          icon: goal.completed
              ? Icons.check_circle_rounded
              : (goal.archived
                  ? Icons.archive_rounded
                  : Icons.track_changes_rounded),
          data: goal,
        ));
      }
    }

    // Archived goals (may not be in GoalController.to.goals)
    for (final goal in ArchivedController.to.archivedGoals) {
      if (goal.deletedAt != null) continue;
      // Avoid duplicates — archived goals already in the active list are skipped
      final alreadyAdded = results.any((r) =>
          r.type == SearchResultType.goal &&
          (r.data as SavingsGoal).uuid == goal.uuid);
      if (!alreadyAdded && goal.title?.toLowerCase().contains(q) == true) {
        final saved = _goalSavedAmount(goal.uuid);
        results.add(SearchResult(
          type: SearchResultType.goal,
          title: goal.title ?? 'Unnamed Goal',
          subtitle: _goalSubtitle(goal, saved, currencySymbol),
          icon: Icons.archive_rounded,
          data: goal,
        ));
      }
    }

    return results;
  }

  static List<SearchResult> _searchAccounts(String q) {
    final results = <SearchResult>[];
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '₹';

    for (final account in AccountController.to.accounts) {
      if (account.deletedAt != null) continue;
      if (account.name.toLowerCase().contains(q)) {
        results.add(SearchResult(
          type: SearchResultType.account,
          title: account.name,
          subtitle:
              '${AccountController.to.getNameFromType(account.accountType)} · $currencySymbol${account.currentBalance.toStringAsFixed(2)}',
          icon: GoalXIcons.accountType(account.accountType),
          data: account,
        ));
      }
    }

    return results;
  }

  static List<SearchResult> _searchTransactions(String q,
      {String? goalUuid, bool preciseAmounts = false}) {
    final results = <SearchResult>[];
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '₹';

    final accountNames = <String, String>{
      for (final account in AccountController.to.archivedAccounts)
        if (account.deletedAt == null) account.uuid: account.name,
      for (final account in AccountController.to.accounts)
        if (account.deletedAt == null) account.uuid: account.name,
    };
    final goals = <String, SavingsGoal>{
      if (Get.isRegistered<ArchivedController>())
        for (final goal in ArchivedController.to.archivedGoals)
          if (goal.deletedAt == null) goal.uuid: goal,
      for (final goal in GoalController.to.goals)
        if (goal.deletedAt == null) goal.uuid: goal,
    };
    final transactions = TransactionController.to.transactions
        .where((tx) =>
            tx.deletedAt == null &&
            (goalUuid == null || tx.goalUuid == goalUuid))
        .toList()
      ..sort(compareTransactions);

    for (final tx in transactions) {
      final accountName = accountNames[tx.accountUuid] ?? tx.accountName;
      final relatedGoal = goals[tx.goalUuid];
      final formattedAmount = CompactAmountParser.format(tx.amount);
      bool matched = q.isEmpty;

      // Search by notes
      if (tx.note?.toLowerCase().contains(q) == true) matched = true;

      // Search by account name
      if (!matched &&
          (accountName?.toLowerCase().contains(q) == true ||
              tx.accountName?.toLowerCase().contains(q) == true)) {
        matched = true;
      }

      // Search by amount
      if (!matched &&
          (tx.amount.toString().toLowerCase().contains(q) ||
              formattedAmount.contains(q) ||
              formattedAmount.replaceAll(',', '').contains(q) ||
              tx.amount.toStringAsFixed(2).contains(q))) {
        matched = true;
      }

      // Search by related goal name
      if (!matched) {
        if (relatedGoal?.title?.toLowerCase().contains(q) == true) {
          matched = true;
        }
      }

      if (matched) {
        final isCredit = tx.type == 'credit';
        final displayAmount =
            preciseAmounts ? formattedAmount : tx.amount.toStringAsFixed(2);
        results.add(SearchResult(
          type: SearchResultType.transaction,
          title:
              '${isCredit ? '+' : '-'}$currencySymbol$displayAmount${tx.note != null && tx.note!.isNotEmpty ? ' · ${tx.note}' : ''}',
          subtitle:
              '${accountName ?? 'Unknown account'} · ${relatedGoal?.title ?? 'Unknown goal'} · ${DateTimeUtils.formatTransactionDate(tx.date.toLocal())}',
          icon: isCredit
              ? Icons.arrow_upward_rounded
              : Icons.arrow_downward_rounded,
          data: tx,
        ));
      }
    }

    return results;
  }

  // ─── Utility helpers ─────────────────────────────────────────────

  static double _goalSavedAmount(String uuid) {
    return TransactionController.to.transactions
        .where((tx) => tx.goalUuid == uuid && tx.deletedAt == null)
        .fold(
            0.0,
            (prev, tx) => LedgerMath.addAmounts(
                prev, tx.type == 'credit' ? tx.amount : -tx.amount));
  }

  static String _goalSubtitle(SavingsGoal goal, double saved, String symbol) {
    if (goal.isRecurring) {
      final target = goal.effectiveCycleTarget;
      final mode =
          goal.isRecurringObligation ? 'Recurring bill' : 'Recurring saving';
      final statusPart = goal.archived ? ' · Archived' : '';
      return '$mode · $symbol${target.toStringAsFixed(2)} per cycle · '
          '${GoalScheduleService.frequencyLabel(goal.resolvedRecurrenceFrequency, interval: goal.recurrenceInterval)}$statusPart';
    }
    final target = goal.targetAmount;
    final pct = target > 0
        ? ((saved / target) * 100).clamp(0, 100).toStringAsFixed(0)
        : '0';
    final duePart = goal.targetDate != null
        ? ' · ${DateTimeUtils.getRemainingDaysMessage(goal.targetDate!)}'
        : '';
    final statusPart =
        goal.completed ? ' · Completed' : (goal.archived ? ' · Archived' : '');
    return '$symbol${saved.toStringAsFixed(2)} / $symbol${target.toStringAsFixed(2)} ($pct%)$duePart$statusPart';
  }
}
