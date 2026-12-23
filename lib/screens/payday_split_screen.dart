import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/screens/account_creation_screen.dart';
import 'package:goal_x/services/account_allocation_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/payday_split_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/common_title_bar.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

/// Monthly Payday Split ritual: enter monthly surplus once, review smart
/// priority allocations across active goals, and commit atomically in 1 tap.
class PaydaySplitScreen extends StatefulWidget {
  const PaydaySplitScreen({super.key});

  @override
  State<PaydaySplitScreen> createState() => _PaydaySplitScreenState();
}

class _PaydaySplitScreenState extends State<PaydaySplitScreen> {
  final StorageManager _storage = StorageManager();
  final TextEditingController _surplusController = TextEditingController();
  final Map<String, TextEditingController> _bucketControllers = {};

  Account? _selectedAccount;
  List<GoalOccurrence> _occurrences = const [];
  List<PaydaySplitBucket> _buckets = const [];
  double _surplus = 0.0;
  bool _loading = true;
  bool _committing = false;

  @override
  void initState() {
    super.initState();
    FunnelTelemetryService.instance.track(FunnelEvent.paydaySplitOpened);
    _initialize();
  }

  @override
  void dispose() {
    _surplusController.dispose();
    for (final ctrl in _bucketControllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _initialize() async {
    final goals = GoalController.to.goals;
    final accounts = AccountController.to.accounts
        .where((a) => a.deletedAt == null && !a.archived)
        .toList(growable: false);
    final tx = TransactionController.to.transactions;
    final occ = <GoalOccurrence>[];
    for (final g in goals.where((g) => g.isRecurring && g.deletedAt == null)) {
      occ.addAll(await DBHelper.mInstance.getGoalOccurrences(g.uuid));
    }

    final suggested = PaydaySplitService.estimateSuggestedSurplus(
      goals: goals,
      transactions: tx,
      occurrences: occ,
      now: DateTime.now(),
      lastSplitAmount: _storage.getDefaultPaydayAmount(),
      baselineIncome: _storage.getMonthlyBaselineIncome(),
      baselineExpenses: _storage.getMonthlyBaselineExpenses(),
    );

    if (!mounted) return;
    setState(() {
      _occurrences = occ;
      _selectedAccount = accounts.isNotEmpty ? accounts.first : null;
      _surplus = suggested > 0 ? suggested : 0.0;
      if (_surplus > 0) {
        _surplusController.text = _formatInput(_surplus);
      }
      _rebuildBuckets(resetToSuggested: true);
      _loading = false;
    });
  }

  void _rebuildBuckets({required bool resetToSuggested}) {
    final goals = GoalController.to.goals;
    final tx = TransactionController.to.transactions;
    final plan = resetToSuggested
        ? PaydaySplitService.buildPlan(
            totalSurplus: _surplus,
            goals: goals,
            transactions: tx,
            occurrences: _occurrences,
            now: DateTime.now(),
            defaultAccountUuid: _selectedAccount?.uuid,
          )
        : PaydaySplitService.rebalance(
            totalSurplus: _surplus,
            currentBuckets: _buckets,
          );
    _buckets = plan.buckets;
    for (final bucket in _buckets) {
      final ctrl = _bucketControllers.putIfAbsent(
        bucket.goal.uuid,
        () => TextEditingController(),
      );
      final text = bucket.amount > 0 ? _formatInput(bucket.amount) : '';
      if (ctrl.text != text) {
        ctrl.text = text;
      }
    }
  }

  String _formatInput(double value) => value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(2);

  void _onSurplusChanged(String raw) {
    final parsed = CompactAmountParser.parse(raw);
    setState(() {
      _surplus = (parsed != null && parsed >= 0) ? parsed : 0.0;
      _rebuildBuckets(resetToSuggested: true);
    });
  }

  void _toggleBucket(int index, bool selected) {
    final updated = List<PaydaySplitBucket>.from(_buckets);
    updated[index] = updated[index].copyWith(
      selected: selected,
      locked: selected ? updated[index].locked : false,
    );
    setState(() {
      _buckets = updated;
      _rebuildBuckets(resetToSuggested: false);
    });
  }

  void _toggleLock(int index) {
    final updated = List<PaydaySplitBucket>.from(_buckets);
    final current = updated[index];
    updated[index] = current.copyWith(locked: !current.locked);
    setState(() => _buckets = updated);
  }

  void _onBucketAmountChanged(int index, String raw) {
    final parsed = CompactAmountParser.parse(raw);
    final amount = (parsed != null && parsed >= 0) ? parsed : 0.0;
    final updated = List<PaydaySplitBucket>.from(_buckets);
    updated[index] = updated[index].copyWith(
      amount: amount,
      selected: amount > 0,
      locked: true,
    );
    setState(() => _buckets = updated);
  }

  double get _allocatedTotal => _buckets
      .where((b) => b.selected && b.amount > 0)
      .fold<double>(0.0, (sum, b) => LedgerMath.addAmounts(sum, b.amount));

  int get _activeCount =>
      _buckets.where((b) => b.selected && b.amount > 0).length;

  Future<void> _commitSplit() async {
    if (_committing || _selectedAccount == null || _activeCount == 0) return;
    setState(() => _committing = true);
    try {
      final now = DateTime.now();
      final items = _buckets
          .where((b) => b.selected && b.amount > 0)
          .map((b) => LedgerBatchItem(
                account: _selectedAccount!,
                goalUuid: b.goal.uuid,
                amount: b.amount,
                type: TransactionType.credit,
                note: 'Payday Split',
                goalOccurrenceKey: b.occurrenceKey,
              ))
          .toList(growable: false);

      final result = await LedgerService.to.recordBatch(
        items: items,
        date: now,
      );
      if (!result.isSuccess) {
        CommonUtils.showCommonToast(
          'Split not saved',
          result.error ?? 'Please check your account and goals.',
        );
        return;
      }

      final monthKey =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
      await _storage.setLastPaydaySplitMonth(monthKey);
      if (_allocatedTotal > 0) {
        await _storage.setDefaultPaydayAmount(_allocatedTotal);
      }
      FunnelTelemetryService.instance.track(
        FunnelEvent.paydaySplitCommitted,
        properties: {'bucket_count': items.length},
      );
      if (mounted) {
        CommonUtils.showCommonToast(
          'Payday split saved',
          'Recorded ${items.length} savings ${items.length == 1 ? 'entry' : 'entries'}.',
        );
        Get.back(result: true);
      }
    } finally {
      if (mounted) setState(() => _committing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final currencySymbol =
        HomeController.to.selectedCurrency.value?.symbol ?? '₹';
    final accounts = AccountController.to.accounts
        .where((a) => a.deletedAt == null && !a.archived)
        .toList(growable: false);
    final portfolio = AccountAllocationService.summarize(
      accounts: accounts,
      goals: GoalController.to.goals,
      transactions: TransactionController.to.transactions,
    );
    final infoColors = InteractionStateColors.of(context);

    return Scaffold(
      appBar: const CommonTitleBar(
        title: 'Payday Split',
        showProfileAction: false,
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: ResponsiveUtils.maxReadableContentWidth,
                  ),
                  child: Column(
                    children: [
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.all(DesignTokens.spacingL),
                          children: [
                            PremiumCard(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Monthly surplus to allocate',
                                    style:
                                        Theme.of(context).textTheme.titleMedium,
                                  ),
                                  const SizedBox(height: DesignTokens.spacingS),
                                  TextField(
                                    key: const ValueKey(
                                        'payday-surplus-input'),
                                    controller: _surplusController,
                                    onChanged: _onSurplusChanged,
                                    decoration: InputDecoration(
                                      hintText: 'e.g. 25k or 25000',
                                      prefixText: '$currencySymbol ',
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(
                                            DesignTokens.radius),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: DesignTokens.spacingM),
                                  if (accounts.isEmpty)
                                    OutlinedButton.icon(
                                      onPressed: () async {
                                        await Get.to(
                                            () => const AccountCreationScreen());
                                        await _initialize();
                                      },
                                      icon: const Icon(Icons.add_rounded),
                                      label: const Text(
                                          'Create destination account first'),
                                    )
                                  else
                                    DropdownButtonFormField<String>(
                                      initialValue: _selectedAccount?.uuid,
                                      decoration: InputDecoration(
                                        labelText: 'Destination account',
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                              DesignTokens.radius),
                                        ),
                                      ),
                                      items: accounts.map((acct) {
                                        final summary =
                                            portfolio.byAccountUuid[acct.uuid];
                                        final free =
                                            summary?.unallocatedFreeCash ??
                                                acct.currentBalance;
                                        return DropdownMenuItem<String>(
                                          value: acct.uuid,
                                          child: Text(
                                            '${acct.name} (Free: $currencySymbol${_formatInput(free)})',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        );
                                      }).toList(),
                                      onChanged: (uuid) {
                                        setState(() {
                                          _selectedAccount = accounts
                                              .firstWhereOrNull(
                                                  (a) => a.uuid == uuid);
                                        });
                                      },
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: DesignTokens.spacingL),
                            if (_buckets.isEmpty)
                              PremiumCard(
                                child: Text(
                                  'Create an active goal first to allocate your monthly payday surplus.',
                                  style: Theme.of(context).textTheme.bodyMedium,
                                ),
                              )
                            else ...[
                              Text(
                                'Suggested allocation (${_buckets.length} active)',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: DesignTokens.spacingS),
                              ...List.generate(_buckets.length, (index) {
                                final bucket = _buckets[index];
                                final ctrl =
                                    _bucketControllers[bucket.goal.uuid]!;
                                return Padding(
                                  padding: const EdgeInsets.only(
                                      bottom: DesignTokens.spacingM),
                                  child: PremiumCard(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Checkbox(
                                          value: bucket.selected,
                                          onChanged: (val) => _toggleBucket(
                                              index, val ?? false),
                                        ),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                bucket.goal.title ?? 'Goal',
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleSmall,
                                              ),
                                              const SizedBox(height: 2),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: infoColors
                                                      .informationBackground,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          DesignTokens
                                                              .chipRadius),
                                                ),
                                                child: Text(
                                                  bucket.reasonLabel,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .labelSmall
                                                      ?.copyWith(
                                                        color: infoColors
                                                            .informationForeground,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(
                                            width: DesignTokens.spacingS),
                                        SizedBox(
                                          width: 128,
                                          child: TextField(
                                            controller: ctrl,
                                            onChanged: (val) =>
                                                _onBucketAmountChanged(
                                                    index, val),
                                            decoration: InputDecoration(
                                              isDense: true,
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 10,
                                              ),
                                              prefixText: '$currencySymbol ',
                                              border: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                        DesignTokens.radius),
                                              ),
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          icon: Icon(
                                            bucket.locked
                                                ? Icons.lock_rounded
                                                : Icons.lock_open_rounded,
                                            size: 18,
                                          ),
                                          tooltip: bucket.locked
                                              ? 'Unlock amount'
                                              : 'Lock amount',
                                          onPressed: () => _toggleLock(index),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }),
                            ],
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(DesignTokens.spacingL),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          border: Border(
                            top: BorderSide(
                              color: Theme.of(context).dividerColor,
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Allocating $currencySymbol${_formatInput(_allocatedTotal)} across $_activeCount',
                                  style:
                                      Theme.of(context).textTheme.titleSmall,
                                ),
                                if (_surplus > _allocatedTotal)
                                  Text(
                                    'Unassigned: $currencySymbol${_formatInput(LedgerMath.subtractAmounts(_surplus, _allocatedTotal))}',
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                              ],
                            ),
                            const SizedBox(height: DesignTokens.spacingM),
                            PremiumButton.primary(
                              key: const ValueKey('payday-commit-button'),
                              label: _activeCount > 0
                                  ? 'Record $_activeCount ${_activeCount == 1 ? 'Saving' : 'Savings'}'
                                  : 'Enter allocation amounts',
                              icon: Icons.check_circle_outline_rounded,
                              isLoading: _committing,
                              fullWidth: true,
                              onPressed: (_selectedAccount != null &&
                                      _activeCount > 0)
                                  ? _commitSplit
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
