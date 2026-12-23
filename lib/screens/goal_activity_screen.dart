import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../controllers/account_controller.dart';
import '../controllers/home_controller.dart';
import '../controllers/transaction_controller.dart';
import '../models/account_transaction.dart';
import '../models/activity_totals.dart';
import '../models/search_filter.dart';
import '../services/finance_owner_guard.dart';
import '../services/local_search_service.dart';
import '../theme/design_tokens.dart';
import '../utils/datetime_utils.dart';
import '../utils/compact_amount_parser.dart';
import '../widgets/transaction_edit_dialog.dart';
import '../widgets/search_filter_header.dart';
import '../widgets/goalx_avatar_art.dart';

/// A read-only view of one goal's recorded activity. Changes use the existing
/// editor and ledger path; opening this screen never rewrites a transaction.
class GoalActivityScreen extends StatefulWidget {
  const GoalActivityScreen({
    super.key,
    required this.goalUuid,
    required this.goalTitle,
  });

  final String goalUuid;
  final String goalTitle;

  @override
  State<GoalActivityScreen> createState() => _GoalActivityScreenState();
}

class _GoalActivityScreenState extends State<GoalActivityScreen>
    with WidgetsBindingObserver {
  late final int _ownerEpoch;
  String _query = '';
  FilterConfig _filter = FilterConfig.empty;

  @override
  void initState() {
    super.initState();
    _ownerEpoch = FinanceOwnerGuard.instance.sessionEpoch;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(() {});
  }

  bool get _ownerAvailable {
    final guard = FinanceOwnerGuard.instance;
    if (guard.isTransitioning || guard.sessionEpoch != _ownerEpoch) {
      return false;
    }
    try {
      guard.assertActive(readOnly: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _edit(AccountTransaction transaction) async {
    if (!_ownerAvailable) return;
    await Get.bottomSheet<bool>(
      TransactionEditDialog(transaction: transaction),
      isScrollControlled: true,
      ignoreSafeArea: false,
    );
    // LedgerService refreshes the observed collection after a successful edit.
    if (mounted) setState(() {});
  }

  Future<void> _retry() async {
    if (!_ownerAvailable) return;
    try {
      await TransactionController.to.fetchTransactions();
    } catch (_) {
      // The controller retains cached rows and exposes the failed read state.
    }
  }

  Widget _totals(BuildContext context, List<AccountTransaction> transactions,
      String symbol) {
    final theme = Theme.of(context);
    final totals = ActivityTotals.fromTransactions(transactions);
    final range = _filter.dateRange;
    final period = range == null
        ? 'All time'
        : '${DateTimeUtils.formatTargetDate(range.start.toLocal())} – '
            '${DateTimeUtils.formatTargetDate(range.end.toLocal())}';
    return Card(
      margin: const EdgeInsets.only(top: DesignTokens.spacingM),
      child: Padding(
        padding: const EdgeInsets.all(DesignTokens.spacingL),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Period: $period',
                key: const ValueKey('activity-selected-period'),
                style: theme.textTheme.bodyMedium),
            const SizedBox(height: DesignTokens.spacingM),
            for (final entry in [
              ('saved', 'Saved', totals.savedExact),
              ('took-out', 'Took out', totals.tookOutExact),
              ('net', 'Net recorded change', totals.netRecordedChangeExact),
            ]) ...[
              Semantics(
                identifier: 'activity-total-${entry.$1}',
                container: true,
                label: '${entry.$2} ${entry.$3.isNegative ? '-' : ''}$symbol'
                    '${CompactAmountParser.formatDecimal(entry.$3.absoluteDecimal)}',
                child: ExcludeSemantics(
                  child: Wrap(
                    spacing: DesignTokens.spacingS,
                    children: [
                      Text(entry.$2, style: theme.textTheme.bodyMedium),
                      Text(
                          '${entry.$3.isNegative ? '-' : ''}$symbol'
                          '${CompactAmountParser.formatDecimal(entry.$3.absoluteDecimal)}',
                          key: ValueKey('activity-total-value-${entry.$1}'),
                          style: theme.textTheme.titleSmall),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: DesignTokens.spacingS),
            ],
            Text('Totals include all matching records.',
                style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Goal activity')),
      body: SafeArea(
        child: Column(children: [
          SearchFilterHeader(
            searchScope: SearchScope.transactionsOnly,
            searchHint: 'Search activity',
            allowEmptyQuery: true,
            goalUuid: widget.goalUuid,
            showResults: false,
            initiallyShowFilters: true,
            transactionFiltersFirst: true,
            transactionLabels: const {'credit': 'Saved', 'debit': 'Took out'},
            availableFilters: const {
              FilterType.transactionType,
              FilterType.dateRange,
            },
            onQueryChanged: (query) => setState(() => _query = query),
            onFilterChanged: (filter) => setState(() => _filter = filter),
          ),
          Expanded(child: Obx(() {
            final controller = TransactionController.to;
            final allTransactions = controller.transactions
                .where((tx) =>
                    tx.goalUuid == widget.goalUuid && tx.deletedAt == null)
                .toList();
            final loadState = controller.loadState.value;
            // Read the reactive list before the owner check so clearing an old
            // owner's projections also removes an already-open activity view.
            if (!_ownerAvailable) {
              return const Center(child: Text('Activity is unavailable.'));
            }
            if (allTransactions.isEmpty &&
                loadState == TransactionLoadState.loading) {
              return const Center(
                  child: CircularProgressIndicator(
                      semanticsLabel: 'Loading activity'));
            }
            if (allTransactions.isEmpty &&
                loadState == TransactionLoadState.unavailable) {
              return Center(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Activity is unavailable.'),
                  TextButton(onPressed: _retry, child: const Text('Try again')),
                ],
              ));
            }
            final transactions = LocalSearchService.applyFilters(
              LocalSearchService.search(_query, SearchScope.transactionsOnly,
                  allowEmptyQuery: true, goalUuid: widget.goalUuid),
              _filter,
            ).map((result) => result.data as AccountTransaction).toList();
            final accounts = [
              ...AccountController.to.accounts,
              ...AccountController.to.archivedAccounts,
            ];
            final symbol =
                HomeController.to.selectedCurrency.value?.symbol ?? '₹';
            return ListView.builder(
              key: const PageStorageKey('goal-activity-list'),
              padding: const EdgeInsets.all(DesignTokens.spacingL),
              itemCount: transactions.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding:
                        const EdgeInsets.only(bottom: DesignTokens.spacingL),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.goalTitle,
                            style: theme.textTheme.titleMedium),
                        const SizedBox(height: DesignTokens.spacingS),
                        if (transactions.isEmpty &&
                            loadState == TransactionLoadState.ready)
                          Padding(
                            padding: const EdgeInsets.only(bottom: DesignTokens.spacingS),
                            child: GoalXAvatarArt(
                              mood: allTransactions.isEmpty
                                  ? GoalXAvatarMood.attentive
                                  : GoalXAvatarMood.searching,
                              size: const Size(96, 72),
                            ),
                          ),
                        Text(
                          allTransactions.isEmpty
                              ? 'No activity recorded for this goal.'
                              : (transactions.isEmpty
                                  ? 'No activity matches your search or filters.'
                                  : '${transactions.length} ${transactions.length == 1 ? 'record' : 'records'} · Newest first'),
                          style: theme.textTheme.bodyMedium,
                        ),
                        if (loadState == TransactionLoadState.loading)
                          const LinearProgressIndicator(
                              semanticsLabel: 'Updating activity'),
                        if (loadState == TransactionLoadState.unavailable) ...[
                          const Text(
                              'Could not refresh activity. Showing saved records.'),
                          TextButton(
                              onPressed: _retry,
                              child: const Text('Try again')),
                        ],
                        _totals(context, transactions, symbol),
                      ],
                    ),
                  );
                }
                final tx = transactions[index - 1];
                final account = accounts.firstWhereOrNull((account) =>
                    account.uuid == tx.accountUuid &&
                    account.deletedAt == null);
                final accountName =
                    account?.name ?? tx.accountName ?? 'Unknown account';
                final direction = tx.type == 'credit' ? 'Saved' : 'Took out';
                return Card(
                  key: ValueKey('goal-activity-${tx.uuid}'),
                  margin: const EdgeInsets.only(bottom: DesignTokens.spacingS),
                  child: Semantics(
                    identifier: 'goal-activity-${tx.uuid}',
                    button: true,
                    hint: 'Edit this record',
                    child: InkWell(
                      onTap: () => _edit(tx),
                      borderRadius:
                          BorderRadius.circular(DesignTokens.cardRadius),
                      child: Padding(
                        padding: const EdgeInsets.all(DesignTokens.spacingL),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                                '$direction $symbol${CompactAmountParser.format(tx.amount)}',
                                style: theme.textTheme.titleSmall),
                            const SizedBox(height: DesignTokens.spacingXs),
                            Text(accountName,
                                style: theme.textTheme.bodyMedium),
                            Text(DateTimeUtils.formatFriendlyDateTime(tx.date),
                                style: theme.textTheme.bodySmall),
                            if (tx.note?.trim().isNotEmpty == true) ...[
                              const SizedBox(height: DesignTokens.spacingS),
                              Text(tx.note!, style: theme.textTheme.bodyMedium),
                            ],
                            const SizedBox(height: DesignTokens.spacingS),
                            Text('Tap to edit',
                                style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          })),
        ]),
      ),
    );
  }
}
