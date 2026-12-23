import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_creation_prefill.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/screens/bills_radar_screen.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/guided_setup_screen.dart';
import 'package:goal_x/screens/payday_split_screen.dart';
import 'package:goal_x/screens/simulate_lab_screen.dart';
import 'package:goal_x/services/bills_radar_service.dart';
import 'package:goal_x/services/feature_flags_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/theme/app_icons.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

/// Calm execution & planning hub (Tab 2): hosts the Payday Split ritual,
/// 12-Month Bills & Obligations Radar, Plan & Simulate Lab, monthly surplus
/// rhythm, and 1-tap Sara advisor quick prompts.
class PlanScreen extends StatefulWidget {
  const PlanScreen({
    super.key,
    required this.onOpenSara,
  });

  final void Function({String? initialPrompt}) onOpenSara;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  final StorageManager _storage = StorageManager();

  Future<void> _editRhythmDialog() async {
    final incomeCtrl = TextEditingController(
      text: _storage.getMonthlyBaselineIncome()?.round().toString() ?? '',
    );
    final expenseCtrl = TextEditingController(
      text: _storage.getMonthlyBaselineExpenses()?.round().toString() ?? '',
    );
    var paydayDay = _storage.getPaydayDayOfMonth();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Monthly Rhythm'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: incomeCtrl,
                decoration: const InputDecoration(
                  labelText: 'Monthly take-home income',
                  hintText: 'e.g. 1.2 L',
                ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              TextField(
                controller: expenseCtrl,
                decoration: const InputDecoration(
                  labelText: 'Monthly core expenses',
                  hintText: 'e.g. 55k',
                ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Payday date'),
                  DropdownButton<int>(
                    value: paydayDay,
                    items: List.generate(28, (i) => i + 1)
                        .map((d) => DropdownMenuItem(
                              value: d,
                              child: Text('Day $d'),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => paydayDay = v);
                    },
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      final income = CompactAmountParser.parse(incomeCtrl.text);
      final expense = CompactAmountParser.parse(expenseCtrl.text);
      await _storage.setMonthlyBaselineIncome(
        income != null && income > 0 ? income : null,
      );
      await _storage.setMonthlyBaselineExpenses(
        expense != null && expense > 0 ? expense : null,
      );
      await _storage.setPaydayDayOfMonth(paydayDay);
      if (mounted) setState(() {});
    }
    incomeCtrl.dispose();
    expenseCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final infoColors = InteractionStateColors.of(context);
    final now = DateTime.now();
    final monthKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';

    return ListView(
      padding: ResponsiveUtils.getResponsivePadding(context),
      children: [
        // 1. Payday Split Hero Card
        Obx(() {
          StorageManager.rhythmRevision.value;
          final splitDoneThisMonth =
              _storage.getLastPaydaySplitMonth() == monthKey;
          return PremiumCard(
            key: const ValueKey('plan-payday-split-card'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: infoColors.informationBackground,
                      foregroundColor: infoColors.informationForeground,
                      child: const Icon(GoalXIcons.payday),
                    ),
                    const SizedBox(width: DesignTokens.spacingM),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Payday Split Ritual',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            splitDoneThisMonth
                                ? 'Completed for this month — tap anytime to split extra savings.'
                                : 'Allocate your monthly surplus across active goals in one tap.',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: DesignTokens.spacingL),
                PremiumButton.primary(
                  key: const ValueKey('plan-start-payday-split'),
                  label: splitDoneThisMonth ? 'Split Again' : 'Payday Split',
                  icon: GoalXIcons.payday,
                  fullWidth: true,
                  onPressed: () async {
                    await Get.to(() => const PaydaySplitScreen());
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
          );
        }),
        const SizedBox(height: DesignTokens.spacingL),

        // 2. 12-Month Bills & Obligations Radar Card
        if (GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.billsRadar)) ...[
          _buildBillsRadarCard(context, infoColors, now),
          const SizedBox(height: DesignTokens.spacingL),
        ],

        // 3. Interactive Plan & Simulate Lab Grid
        if (GoalXFeatureFlags.isEnabled(GoalXFeatureFlag.simulateLab)) ...[
          _buildSimulateLabCard(context, infoColors),
          const SizedBox(height: DesignTokens.spacingL),
        ],

        // 4. Monthly Rhythm Card
        Obx(() {
          StorageManager.rhythmRevision.value;
          final income = _storage.getMonthlyBaselineIncome();
          final expenses = _storage.getMonthlyBaselineExpenses();
          final surplus = (income != null && expenses != null)
              ? LedgerMath.subtractAmounts(income, expenses)
              : null;
          final symbol = Get.isRegistered<HomeController>()
              ? (HomeController.to.selectedCurrency.value?.symbol ?? '₹')
              : '₹';
          return PremiumCard(
            key: const ValueKey('plan-rhythm-card'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Monthly Rhythm',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    TextButton(
                      onPressed: _editRhythmDialog,
                      child: Text(income == null ? 'Set up' : 'Edit'),
                    ),
                  ],
                ),
                const SizedBox(height: DesignTokens.spacingS),
                if (income == null && expenses == null) ...[
                  Text(
                    'Add your monthly income & core expenses once so GoalX can size your emergency runway and payday split.',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: DesignTokens.spacingM),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Get.to(() => const GuidedSetupScreen());
                      if (mounted) setState(() {});
                    },
                    icon: const Icon(Icons.bolt_outlined),
                    label: const Text('Run 60-Second Setup'),
                  ),
                ] else ...[
                  _RhythmRow(
                    label: 'Take-home income',
                    value: income != null ? '$symbol${income.round()}' : 'Not set',
                  ),
                  _RhythmRow(
                    label: 'Core expenses',
                    value: expenses != null
                        ? '$symbol${expenses.round()}'
                        : 'Not set',
                  ),
                  if (surplus != null)
                    _RhythmRow(
                      label: 'Estimated monthly surplus',
                      value: '$symbol${surplus.round()}',
                      highlight: surplus > 0,
                    ),
                  _RhythmRow(
                    label: 'Payday date',
                    value: 'Day ${_storage.getPaydayDayOfMonth()}',
                  ),
                ],
              ],
            ),
          );
        }),
        const SizedBox(height: DesignTokens.spacingL),

        // 3. Upcoming Commitments & Recurring Obligations
        Obx(() {
          final symbol =
              HomeController.to.selectedCurrency.value?.symbol ?? '₹';
          final commitments = GoalController.to.dashboardGoals
              .where((g) =>
                  g.isRecurringObligation ||
                  g.isRecurringContribution ||
                  (g.monthlyCommitment ?? 0) > 0)
              .toList(growable: false);

          return PremiumCard(
            key: const ValueKey('plan-commitments-card'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Commitments & Upcoming Bills',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: DesignTokens.spacingS),
                if (commitments.isEmpty)
                  Text(
                    'No monthly commitments or recurring bills yet. Add a recurring goal to track upcoming obligations.',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                  )
                else
                  ...commitments.take(5).map((goal) {
                    final amount = goal.isRecurring
                        ? (goal.cycleTargetAmount ?? 0)
                        : (goal.monthlyCommitment ?? 0);
                    final kindLabel = goal.isRecurringObligation
                        ? 'Bill / Obligation'
                        : goal.isRecurringContribution
                            ? 'Recurring habit'
                            : 'Monthly rhythm';
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(goal.title ?? 'Goal'),
                      subtitle: Text(
                        '$kindLabel · $symbol${amount.round()}',
                      ),
                      trailing: TextButton(
                        onPressed: () => Get.to(
                          () => GoalDetailsScreen(
                            goal: goal,
                            startRecordSavingOnOpen: true,
                          ),
                        ),
                        child: const Text('Fund'),
                      ),
                    );
                  }),
              ],
            ),
          );
        }),
        const SizedBox(height: DesignTokens.spacingL),

        // 5. Discover Sara's On-Device Advisors
        PremiumCard(
          key: const ValueKey('plan-sara-prompts-card'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Ask Sara (100% On-Device)',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                'Run private, zero-cloud diagnostic checks powered by your local goals and balances.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              Wrap(
                spacing: DesignTokens.spacingS,
                runSpacing: DesignTokens.spacingS,
                children: [
                  'Emergency fund check',
                  'Check my FIRE readiness',
                  'Can I afford a purchase?',
                  'Old vs new tax regime',
                ].map((label) {
                  return ActionChip(
                    label: Text(label),
                    onPressed: () {
                      FunnelTelemetryService.instance.track(
                        FunnelEvent.saraQuickPromptLaunched,
                        properties: {'source': 'plan_tab'},
                      );
                      widget.onOpenSara(initialPrompt: label);
                    },
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBillsRadarCard(
    BuildContext context,
    InteractionStateColors infoColors,
    DateTime now,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Obx(() {
      StorageManager.rhythmRevision.value;
      final symbol = HomeController.to.selectedCurrency.value?.symbol ?? '₹';
      final goals = GoalController.to.goals.toList(growable: false);
      final accounts = Get.isRegistered<AccountController>()
          ? AccountController.to.accounts.toList(growable: false)
          : const <Account>[];
      final transactions = Get.isRegistered<TransactionController>()
          ? TransactionController.to.transactions.toList(growable: false)
          : const <AccountTransaction>[];

      final summary = BillsRadarService.build12MonthRadar(
        goals: goals,
        accounts: accounts,
        transactions: transactions,
        occurrences: const <GoalOccurrence>[],
        now: now,
      );

      final upcomingEntries = summary.months
          .expand((m) => m.entries)
          .take(3)
          .toList(growable: false);

      return PremiumCard(
        key: const ValueKey('plan-bills-radar-card'),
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
                        '12-Month Bills Radar',
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        upcomingEntries.isEmpty
                            ? 'See upcoming annual bills & sinking funds ahead of time.'
                            : '12-mo due: $symbol${CompactAmountParser.format(summary.totalAnnualBills)} · Gap: $symbol${CompactAmountParser.format(summary.totalGap)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: const ValueKey('plan-bills-add-bill'),
                  onPressed: () => Get.to(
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
                  ),
                  child: const Text('Add bill'),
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
                        final dotColor = switch (month.worstStatus) {
                          BillFundingStatus.gap =>
                            infoColors.warningForeground,
                          BillFundingStatus.onTrack =>
                            infoColors.informationForeground,
                          BillFundingStatus.ready =>
                            infoColors.successForeground,
                          BillFundingStatus.maturityInflow =>
                            colorScheme.tertiary,
                          null => colorScheme.outlineVariant,
                        };
                        return Padding(
                          padding: EdgeInsets.only(
                            right: index + 1 < summary.months.length ? 6 : 0,
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => Get.to(
                              () => BillsRadarScreen(
                                initialMonthIndex: index,
                              ),
                            ),
                            child: Container(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: colorScheme.outlineVariant,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    month.label.split(' ').first,
                                    style: theme.textTheme.labelSmall,
                                  ),
                                  const SizedBox(height: 4),
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: dotColor,
                                      shape: BoxShape.circle,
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
            if (upcomingEntries.isNotEmpty) ...[
              const SizedBox(height: DesignTokens.spacingM),
              for (final entry in upcomingEntries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(entry.title),
                  subtitle: Text(
                    '${DateTimeUtils.formatTargetDate(entry.dueDate)} · $symbol${CompactAmountParser.format(entry.fundedAmount)} / $symbol${CompactAmountParser.format(entry.expectedAmount)}',
                  ),
                  trailing: TextButton(
                    onPressed: entry.goal == null
                        ? null
                        : () => Get.to(
                              () => GoalDetailsScreen(
                                goal: entry.goal!,
                                startRecordSavingOnOpen: true,
                              ),
                            ),
                    child: const Text('Fund'),
                  ),
                ),
            ],
            const SizedBox(height: DesignTokens.spacingS),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('plan-open-bills-radar'),
                onPressed: () => Get.to(() => const BillsRadarScreen()),
                icon: const Icon(Icons.calendar_view_month_outlined, size: 18),
                label: const Text('Full 12-month radar'),
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildSimulateLabCard(
    BuildContext context,
    InteractionStateColors infoColors,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Obx(() {
      StorageManager.rhythmRevision.value;
      final expenses = _storage.getMonthlyBaselineExpenses();
      final accounts = Get.isRegistered<AccountController>()
          ? AccountController.to.accounts
              .where((a) =>
                  a.deletedAt == null &&
                  !a.archived &&
                  a.goalAvailability == GoalAvailability.availableNow.name)
              .toList(growable: false)
          : const <Account>[];
      final liquid = accounts.fold<double>(
        0.0,
        (sum, a) => LedgerMath.addAmounts(sum, a.currentBalance),
      );
      String runwayBadge = '6-mo check';
      if (expenses != null && expenses > 0) {
        final ef = SaraFinanceCalculators.calculateEmergencyFund(
          monthlyEssentialExpenses: expenses,
          targetMonths: 6,
          currentLiquidSavings: liquid,
        );
        runwayBadge = '${ef.monthsCovered.toStringAsFixed(1)} mo ready';
      }

      final tools = <({SimulateLabTool tool, String subtitle, String badge})>[
        (
          tool: SimulateLabTool.affordability,
          subtitle: 'Goal delay check',
          badge: 'Cash vs EMI',
        ),
        (
          tool: SimulateLabTool.fire,
          subtitle: 'Coast & corpus path',
          badge: 'FIRE Lab',
        ),
        (
          tool: SimulateLabTool.sipStepUp,
          subtitle: 'Salary step-up math',
          badge: 'Inflation check',
        ),
        (
          tool: SimulateLabTool.emergencyRunway,
          subtitle: 'Safety cushion',
          badge: runwayBadge,
        ),
        (
          tool: SimulateLabTool.emiPrepayment,
          subtitle: 'Interest & months saved',
          badge: 'Debt accelerator',
        ),
        (
          tool: SimulateLabTool.taxRegime,
          subtitle: '80C / 80D / NPS',
          badge: 'India FY26-27',
        ),
      ];

      return PremiumCard(
        key: const ValueKey('plan-simulate-lab-card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Plan & Simulate Lab',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 2),
            Text(
              'Interactive calculators pre-filled from your goals & accounts.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: DesignTokens.spacingM),
            LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth >= 280 ? 2 : 1;
                final tileWidth = columns == 1
                    ? constraints.maxWidth
                    : (constraints.maxWidth - DesignTokens.spacingS) / 2;
                return Wrap(
                  spacing: DesignTokens.spacingS,
                  runSpacing: DesignTokens.spacingS,
                  children: tools.map((item) {
                    return SizedBox(
                      width: tileWidth,
                      child: InkWell(
                        key: ValueKey('plan-simulate-${item.tool.name}'),
                        borderRadius:
                            BorderRadius.circular(DesignTokens.radius),
                        onTap: () => Get.to(
                          () => SimulateLabScreen(
                            initialTool: item.tool,
                            onOpenSara: widget.onOpenSara,
                          ),
                        ),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            borderRadius:
                                BorderRadius.circular(DesignTokens.radius),
                            border: Border.all(
                              color: colorScheme.outlineVariant,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 1),
                                    child: Icon(
                                      item.tool.icon,
                                      size: 18,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      item.tool.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        height: 1.2,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                item.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: infoColors.informationBackground,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  item.badge,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: infoColors.informationForeground,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(growable: false),
                );
              },
            ),
          ],
        ),
      );
    });
  }
}

class _RhythmRow extends StatelessWidget {
  const _RhythmRow({
    required this.label,
    required this.value,
    this.highlight = false,
  });

  final String label;
  final String value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
          ),
          Text(
            value,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: highlight ? colorScheme.primary : colorScheme.onSurface,
                ),
          ),
        ],
      ),
    );
  }
}
