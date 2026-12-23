import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/goal_creation_prefill.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/payday_split_screen.dart';
import 'package:goal_x/services/bills_radar_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/theme/app_icons.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

/// Full-screen 12-Month Bills & Obligations Radar ("Same bill. Different reaction.")
class BillsRadarScreen extends StatefulWidget {
  const BillsRadarScreen({super.key, this.initialMonthIndex});

  final int? initialMonthIndex;

  @override
  State<BillsRadarScreen> createState() => _BillsRadarScreenState();
}

class _BillsRadarScreenState extends State<BillsRadarScreen> {
  int? _selectedMonthIndex;
  bool _includeMaturities = true;
  bool _includeRecurringHabits = false;

  @override
  void initState() {
    super.initState();
    _selectedMonthIndex = widget.initialMonthIndex;
    FunnelTelemetryService.instance.track(
      FunnelEvent.billsRadarOpened,
      properties: {'source': 'bills_radar_screen'},
    );
  }

  Future<void> _openAddBill() async {
    await Get.to(
      () => GoalCreationScreen(
        key: UniqueKey(),
        prefill: GoalCreationPrefill(
          goalType: GoalType.insurance,
          goalMode: GoalMode.recurringObligation,
          recurrenceFrequency: RecurrenceFrequency.yearly,
          targetDate: DateTime.now().add(const Duration(days: 180)),
          priority: Priority.high,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final infoColors = InteractionStateColors.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('12-Month Bills Radar'),
        actions: [
          TextButton.icon(
            key: const ValueKey('bills-radar-add-bill'),
            onPressed: _openAddBill,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add bill'),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ResponsiveUtils.maxReadableContentWidth,
            ),
            child: Obx(() {
              final symbol =
                  HomeController.to.selectedCurrency.value?.symbol ?? '₹';
              final goals = GoalController.to.goals.toList(growable: false);
              final accounts = Get.isRegistered<AccountController>()
                  ? AccountController.to.accounts.toList(growable: false)
                  : const <Account>[];
              final transactions =
                  TransactionController.to.transactions.toList(growable: false);
              final summary = BillsRadarService.build12MonthRadar(
                goals: goals,
                accounts: accounts,
                transactions: transactions,
                occurrences: const <GoalOccurrence>[],
                now: DateTime.now(),
                includeObligations: true,
                includeMaturities: _includeMaturities,
                includeRecurringHabits: _includeRecurringHabits,
              );

              final visibleMonths = _selectedMonthIndex != null &&
                      _selectedMonthIndex! >= 0 &&
                      _selectedMonthIndex! < summary.months.length
                  ? [summary.months[_selectedMonthIndex!]]
                  : summary.months.where((m) => !m.isEmpty).toList();

              return ListView(
                padding: ResponsiveUtils.getResponsivePadding(context),
                children: [
                  PremiumCard(
                    key: const ValueKey('bills-radar-summary-card'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Next 12 months',
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                            if (summary.overdueOrGapCount > 0)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: infoColors.warningBackground,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: infoColors.warningForeground
                                        .withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Text(
                                  '${summary.overdueOrGapCount} need funding',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: infoColors.warningForeground,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: DesignTokens.spacingM),
                        Row(
                          children: [
                            Expanded(
                              child: _SummaryMetric(
                                label: 'Bills due',
                                value:
                                    '$symbol${CompactAmountParser.format(summary.totalAnnualBills)}',
                              ),
                            ),
                            Expanded(
                              child: _SummaryMetric(
                                label: 'Funded',
                                value:
                                    '$symbol${CompactAmountParser.format(summary.totalFunded)}',
                                valueColor: infoColors.successForeground,
                              ),
                            ),
                            Expanded(
                              child: _SummaryMetric(
                                label: 'Remaining gap',
                                value:
                                    '$symbol${CompactAmountParser.format(summary.totalGap)}',
                                valueColor: summary.totalGap > 0
                                    ? infoColors.warningForeground
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: DesignTokens.spacingM),
                  Wrap(
                    spacing: DesignTokens.spacingS,
                    runSpacing: DesignTokens.spacingS,
                    children: [
                      FilterChip(
                        key: const ValueKey('bills-radar-filter-maturities'),
                        label: const Text('FD Maturities'),
                        selected: _includeMaturities,
                        onSelected: (v) =>
                            setState(() => _includeMaturities = v),
                      ),
                      FilterChip(
                        key: const ValueKey('bills-radar-filter-habits'),
                        label: const Text('Recurring Habits'),
                        selected: _includeRecurringHabits,
                        onSelected: (v) =>
                            setState(() => _includeRecurringHabits = v),
                      ),
                      if (_selectedMonthIndex != null)
                        ActionChip(
                          key: const ValueKey('bills-radar-clear-month'),
                          avatar: const Icon(Icons.clear_rounded, size: 16),
                          label: const Text('All 12 months'),
                          onPressed: () =>
                              setState(() => _selectedMonthIndex = null),
                        ),
                    ],
                  ),
                  const SizedBox(height: DesignTokens.spacingM),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var index = 0; index < summary.months.length; index++)
                          Builder(
                            builder: (context) {
                              final month = summary.months[index];
                              final selected = _selectedMonthIndex == index;
                              final dotColor = switch (month.worstStatus) {
                                BillFundingStatus.gap =>
                                  infoColors.warningForeground,
                                BillFundingStatus.onTrack =>
                                  infoColors.informationForeground,
                                BillFundingStatus.ready =>
                                  infoColors.successForeground,
                                BillFundingStatus.maturityInflow =>
                                  colorScheme.tertiary,
                                null => colorScheme.outline,
                              };
                              return Padding(
                                padding: EdgeInsets.only(
                                  right: index + 1 < summary.months.length
                                      ? DesignTokens.spacingS
                                      : 0,
                                ),
                                child: InkWell(
                                  key: ValueKey('bills-radar-month-$index'),
                                  borderRadius:
                                      BorderRadius.circular(DesignTokens.radius),
                                  onTap: () => setState(() {
                                    _selectedMonthIndex =
                                        _selectedMonthIndex == index
                                            ? null
                                            : index;
                                  }),
                                  child: Container(
                                    constraints: const BoxConstraints(
                                      minWidth: 84,
                                      minHeight: 74,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? colorScheme.primaryContainer
                                          : colorScheme.surface,
                                      borderRadius: BorderRadius.circular(
                                          DesignTokens.radius),
                                      border: Border.all(
                                        color: selected
                                            ? colorScheme.primary
                                            : colorScheme.outlineVariant,
                                        width: selected ? 1.5 : 1,
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Container(
                                              width: 7,
                                              height: 7,
                                              decoration: BoxDecoration(
                                                color: dotColor,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Text(
                                              month.label.split(' ').first,
                                              style: theme
                                                  .textTheme.labelMedium
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          month.totalBillsDue > 0
                                              ? '$symbol${CompactAmountParser.format(month.totalBillsDue)}'
                                              : (month.totalMaturityInflow > 0
                                                  ? '+$symbol${CompactAmountParser.format(month.totalMaturityInflow)}'
                                                  : '—'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            color: month.isEmpty
                                                ? colorScheme.onSurfaceVariant
                                                : colorScheme.onSurface,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: DesignTokens.spacingL),
                  if (visibleMonths.isEmpty)
                    PremiumCard(
                      key: const ValueKey('bills-radar-empty'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _selectedMonthIndex == null
                                ? 'No recurring bills scheduled in the next 12 months'
                                : 'Nothing due in ${summary.months[_selectedMonthIndex!].label}',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: DesignTokens.spacingS),
                          Text(
                            'Add recurring bills like annual insurance, school fees, property tax, or vacations to stay funded months ahead.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: DesignTokens.spacingM),
                          PremiumButton.primary(
                            label: 'Add recurring bill',
                            icon: Icons.event_repeat_rounded,
                            onPressed: _openAddBill,
                          ),
                        ],
                      ),
                    )
                  else
                    for (final month in visibleMonths) ...[
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: DesignTokens.spacingS,
                          top: DesignTokens.spacingS,
                        ),
                        child: Text(
                          month.label,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      for (final entry in month.entries) ...[
                        _RadarEntryCard(entry: entry, symbol: symbol),
                        const SizedBox(height: DesignTokens.spacingM),
                      ],
                    ],
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _SummaryMetric extends StatelessWidget {
  const _SummaryMetric({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: valueColor,
          ),
        ),
      ],
    );
  }
}

class _RadarEntryCard extends StatelessWidget {
  const _RadarEntryCard({
    required this.entry,
    required this.symbol,
  });

  final BillsRadarEntry entry;
  final String symbol;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final infoColors = InteractionStateColors.of(context);

    final (badgeText, badgeBg, badgeFg) = switch (entry.status) {
      BillFundingStatus.ready => (
          'Ready',
          infoColors.successBackground,
          infoColors.successForeground,
        ),
      BillFundingStatus.onTrack => (
          'On Track',
          infoColors.informationBackground,
          infoColors.informationForeground,
        ),
      BillFundingStatus.gap => (
          entry.isOverdue ? 'Overdue' : 'Gap',
          infoColors.warningBackground,
          infoColors.warningForeground,
        ),
      BillFundingStatus.maturityInflow => (
          'Maturity',
          colorScheme.tertiaryContainer,
          colorScheme.onTertiaryContainer,
        ),
    };

    final daysText = entry.daysUntilDue < 0
        ? '${entry.daysUntilDue.abs()}d overdue'
        : entry.daysUntilDue == 0
            ? 'Due today'
            : 'In ${entry.daysUntilDue}d';

    final progress = entry.expectedAmount > 0
        ? (entry.fundedAmount / entry.expectedAmount).clamp(0.0, 1.0)
        : 0.0;

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${DateTimeUtils.formatTargetDate(entry.dueDate)} · $daysText',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  badgeText,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: badgeFg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: DesignTokens.spacingM),
          if (entry.kind == RadarEntryKind.accountMaturity) ...[
            Text(
              'Maturing balance: $symbol${CompactAmountParser.format(entry.expectedAmount)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: DesignTokens.spacingS),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: entry.account == null
                    ? null
                    : () => Get.to(
                        () => AccountDetailsScreen(account: entry.account!)),
                child: const Text('View account'),
              ),
            ),
          ] else ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '$symbol${CompactAmountParser.format(entry.fundedAmount)} ready of $symbol${CompactAmountParser.format(entry.expectedAmount)}',
                  style: theme.textTheme.bodySmall,
                ),
                if (entry.gapAmount > 0)
                  Text(
                    'Gap: $symbol${CompactAmountParser.format(entry.gapAmount)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: badgeFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: progress,
              backgroundColor: colorScheme.outlineVariant.withValues(alpha: 0.4),
              valueColor: AlwaysStoppedAnimation<Color>(badgeFg),
            ),
            const SizedBox(height: DesignTokens.spacingS),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (entry.gapAmount > 0)
                  TextButton.icon(
                    onPressed: () => Get.to(() => const PaydaySplitScreen()),
                    icon: const Icon(GoalXIcons.payday, size: 16),
                    label: const Text('Payday Split'),
                  ),
                if (entry.goal != null)
                  FilledButton.tonal(
                    onPressed: () => Get.to(
                      () => GoalDetailsScreen(
                        goal: entry.goal!,
                        startRecordSavingOnOpen: true,
                      ),
                    ),
                    child: const Text('Fund cycle'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
