import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/theme/text_style_manager.dart';
import 'package:goal_x/utils/common_utils.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

class _StarterGoalTemplate {
  const _StarterGoalTemplate({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.type,
    required this.goalMode,
    required this.defaultTarget,
    required this.icon,
    this.isEmergency = false,
  });

  final String id;
  final String title;
  final String subtitle;
  final GoalType type;
  final GoalMode goalMode;
  final double defaultTarget;
  final IconData icon;
  final bool isEmergency;
}

/// Skippable 60-second guided setup to seed currency, payday rhythm,
/// starter goals, and optional first account without bank logins.
class GuidedSetupScreen extends StatefulWidget {
  const GuidedSetupScreen({super.key});

  @override
  State<GuidedSetupScreen> createState() => _GuidedSetupScreenState();
}

class _GuidedSetupScreenState extends State<GuidedSetupScreen> {
  final PageController _pageController = PageController();
  final StorageManager _storage = StorageManager();
  final TextEditingController _incomeController = TextEditingController();
  final TextEditingController _expensesController = TextEditingController();
  final TextEditingController _accountNameController =
      TextEditingController(text: 'Primary Bank Savings');
  final TextEditingController _accountBalanceController = TextEditingController();

  late Currency _selectedCurrency;
  int _paydayDay = 1;
  int _stepIndex = 0;
  bool _saving = false;
  final Set<String> _selectedGoalIds = {'emergency', 'annual_bills'};

  static const List<_StarterGoalTemplate> _templates = [
    _StarterGoalTemplate(
      id: 'emergency',
      title: 'Emergency Fund',
      subtitle: '6 months of core expenses for real peace of mind',
      type: GoalType.emergency,
      goalMode: GoalMode.oneTime,
      defaultTarget: 150000,
      icon: Icons.health_and_safety_outlined,
      isEmergency: true,
    ),
    _StarterGoalTemplate(
      id: 'annual_bills',
      title: 'Annual Bills & Insurance',
      subtitle: 'Recurring sinking fund so big bills never surprise you',
      type: GoalType.insurance,
      goalMode: GoalMode.recurringObligation,
      defaultTarget: 24000,
      icon: Icons.event_repeat_outlined,
    ),
    _StarterGoalTemplate(
      id: 'wealth_sip',
      title: 'Wealth & SIP Habit',
      subtitle: 'Monthly recurring wealth contribution',
      type: GoalType.investment,
      goalMode: GoalMode.recurringContribution,
      defaultTarget: 10000,
      icon: Icons.trending_up_outlined,
    ),
    _StarterGoalTemplate(
      id: 'dream_purchase',
      title: 'Planned Purchase',
      subtitle: 'Save guilt-free before buying',
      type: GoalType.purchase,
      goalMode: GoalMode.oneTime,
      defaultTarget: 60000,
      icon: Icons.shopping_bag_outlined,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _selectedCurrency = _storage.getCurrency();
    _paydayDay = _storage.getPaydayDayOfMonth();
    final existingIncome = _storage.getMonthlyBaselineIncome();
    final existingExpenses = _storage.getMonthlyBaselineExpenses();
    if (existingIncome != null && existingIncome > 0) {
      _incomeController.text = existingIncome.round().toString();
    }
    if (existingExpenses != null && existingExpenses > 0) {
      _expensesController.text = existingExpenses.round().toString();
    }
    FunnelTelemetryService.instance.track(FunnelEvent.onboardingStarted);
  }

  @override
  void dispose() {
    _pageController.dispose();
    _incomeController.dispose();
    _expensesController.dispose();
    _accountNameController.dispose();
    _accountBalanceController.dispose();
    super.dispose();
  }

  Future<void> _skip() async {
    await _storage.setOnboardingCompleted(true);
    FunnelTelemetryService.instance.track(
      FunnelEvent.onboardingSkipped,
      properties: {'step': _stepIndex + 1},
    );
    if (mounted) Get.back(result: false);
  }

  Future<void> _nextOrFinish() async {
    if (_stepIndex < 3) {
      FocusScope.of(context).unfocus();
      setState(() => _stepIndex++);
      await _pageController.animateToPage(
        _stepIndex,
        duration: DesignTokens.durationMedium,
        curve: DesignTokens.curveStandard,
      );
      return;
    }
    await _finishSetup();
  }

  Future<void> _previous() async {
    if (_stepIndex == 0) return;
    FocusScope.of(context).unfocus();
    setState(() => _stepIndex--);
    await _pageController.animateToPage(
      _stepIndex,
      duration: DesignTokens.durationMedium,
      curve: DesignTokens.curveStandard,
    );
  }

  Future<void> _finishSetup() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _storage.persistGoalPreferences(currency: _selectedCurrency);
      if (Get.isRegistered<HomeController>()) {
        HomeController.to.selectedCurrency.value = _selectedCurrency;
      }
      await _storage.setPaydayDayOfMonth(_paydayDay);

      final parsedIncome = CompactAmountParser.parse(_incomeController.text);
      final parsedExpenses = CompactAmountParser.parse(_expensesController.text);
      await _storage.setMonthlyBaselineIncome(
        parsedIncome != null && parsedIncome > 0 ? parsedIncome : null,
      );
      await _storage.setMonthlyBaselineExpenses(
        parsedExpenses != null && parsedExpenses > 0 ? parsedExpenses : null,
      );

      var createdGoals = 0;
      if (Get.isRegistered<GoalController>()) {
        final existingTitles = GoalController.to.goals
            .map((g) => (g.title ?? '').trim().toLowerCase())
            .toSet();
        final now = DateTime.now();

        for (final tpl in _templates) {
          if (!_selectedGoalIds.contains(tpl.id)) continue;
          if (existingTitles.contains(tpl.title.toLowerCase())) continue;

          final target = (tpl.isEmergency &&
                  parsedExpenses != null &&
                  parsedExpenses > 0)
              ? parsedExpenses * 6
              : tpl.defaultTarget;

          final isRecurring = tpl.goalMode != GoalMode.oneTime;
          final recurringAnchor = tpl.goalMode == GoalMode.recurringObligation
              ? DateTime(now.year, now.month + 6, _paydayDay)
              : (_paydayDay >= now.day
                  ? DateTime(now.year, now.month, _paydayDay)
                  : DateTime(now.year, now.month + 1, _paydayDay));
          final goal = SavingsGoal(
            title: tpl.title,
            type: tpl.type.name,
            targetAmount: target,
            targetDate: isRecurring
                ? null
                : DateTime(now.year + 1, now.month, now.day),
            priority: tpl.isEmergency ? Priority.high.name : Priority.medium.name,
            goalMode: tpl.goalMode.name,
            cycleTargetAmount: isRecurring ? target : null,
            recurrenceFrequency: tpl.goalMode == GoalMode.recurringObligation
                ? RecurrenceFrequency.yearly.name
                : tpl.goalMode == GoalMode.recurringContribution
                    ? RecurrenceFrequency.monthly.name
                    : null,
            recurrenceAnchorDate: isRecurring ? recurringAnchor : null,
            recurrenceEndType:
                isRecurring ? RecurrenceEndType.ongoing.name : null,
            monthlyCommitment: (tpl.goalMode == GoalMode.oneTime &&
                    parsedIncome != null &&
                    parsedExpenses != null &&
                    parsedIncome > parsedExpenses)
                ? ((parsedIncome - parsedExpenses) * 0.4).roundToDouble()
                : null,
          );
          await GoalController.to.addGoal(goal);
          createdGoals++;
        }
      }

      var createdAccounts = 0;
      final balance =
          CompactAmountParser.parse(_accountBalanceController.text);
      final acctName = _accountNameController.text.trim();
      if (Get.isRegistered<AccountController>() &&
          acctName.isNotEmpty &&
          balance != null &&
          balance >= 0) {
        await AccountController.to.addAccount(Account(
          name: acctName,
          accountType: AccountType.bankSavings.name,
          currentBalance: balance,
        ));
        createdAccounts++;
      }

      await _storage.setOnboardingCompleted(true);
      FunnelTelemetryService.instance.track(
        FunnelEvent.onboardingCompleted,
        properties: {
          'goal_count': createdGoals,
          'account_count': createdAccounts,
        },
      );
      if (mounted) {
        CommonUtils.showCommonToast(
          'Setup complete',
          'Your goals and monthly rhythm are ready.',
        );
        Get.back(result: true);
      }
    } catch (error) {
      CommonUtils.showCommonToast(
        'Could not save setup',
        'Please check your inputs and try again.',
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final progress = (_stepIndex + 1) / 4.0;

    return Scaffold(
      appBar: AppBar(
        leading: _stepIndex > 0
            ? IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: _saving ? null : _previous,
                tooltip: 'Back',
              )
            : null,
        automaticallyImplyLeading: false,
        title: Text(
          'Quick Setup (${_stepIndex + 1}/4)',
          style: TextStyleManager.headerStyle(context),
        ),
        actions: [
          TextButton(
            key: const ValueKey('guided-setup-skip'),
            onPressed: _saving ? null : _skip,
            child: const Text('Skip'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ResponsiveUtils.maxReadableContentWidth,
            ),
            child: Column(
              children: [
                LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                ),
                Expanded(
                  child: PageView(
                    controller: _pageController,
                    physics: const NeverScrollableScrollPhysics(),
                    children: [
                      _buildStepCurrencyPayday(context),
                      _buildStepMonthlyRhythm(context),
                      _buildStepStarterGoals(context),
                      _buildStepFirstAccount(context),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(DesignTokens.spacingL),
                  child: PremiumButton.primary(
                    key: const ValueKey('guided-setup-next'),
                    label: _stepIndex == 3 ? 'Finish Setup' : 'Continue',
                    icon: _stepIndex == 3
                        ? Icons.check_rounded
                        : Icons.arrow_forward_rounded,
                    isLoading: _saving,
                    fullWidth: true,
                    onPressed: _nextOrFinish,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStepCurrencyPayday(BuildContext context) {
    final topCurrencies = StorageManager.supportedCurrencies.where((c) =>
        const {'INR', 'USD', 'EUR', 'GBP', 'SGD', 'AUD'}.contains(c.name));
    return SingleChildScrollView(
      padding: const EdgeInsets.all(DesignTokens.spacingL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Make GoalX feel yours',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Text(
            'Pick your display currency and usual salary/payday date. Zero bank logins required.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: DesignTokens.spacingXl),
          Text('Display Currency', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: DesignTokens.spacingS),
          Wrap(
            spacing: DesignTokens.spacingS,
            runSpacing: DesignTokens.spacingS,
            children: topCurrencies.map((currency) {
              final selected = currency.name == _selectedCurrency.name;
              return ChoiceChip(
                label: Text('${currency.symbol} ${currency.name}'),
                selected: selected,
                onSelected: (_) => setState(() => _selectedCurrency = currency),
              );
            }).toList(),
          ),
          const SizedBox(height: DesignTokens.spacingXl),
          Text(
            'Usual Payday (Day $_paydayDay of month)',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Wrap(
            spacing: DesignTokens.spacingS,
            runSpacing: DesignTokens.spacingS,
            children: const [1, 5, 7, 10, 15, 25, 28].map((day) {
              return day;
            }).map((day) {
              return ChoiceChip(
                label: Text('Day $day'),
                selected: _paydayDay == day,
                onSelected: (_) => setState(() => _paydayDay = day),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildStepMonthlyRhythm(BuildContext context) {
    final income = CompactAmountParser.parse(_incomeController.text);
    final expenses = CompactAmountParser.parse(_expensesController.text);
    final surplus =
        (income != null && expenses != null) ? income - expenses : null;
    final infoColors = InteractionStateColors.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(DesignTokens.spacingL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Your monthly rhythm',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Text(
            'Optional baselines stay private on your device and power Payday Split, Emergency Runway, and Sara.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: DesignTokens.spacingXl),
          TextField(
            controller: _incomeController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Monthly take-home income (optional)',
              hintText: 'e.g. 1.2 L or 85k',
              prefixText: '${_selectedCurrency.symbol} ',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
          ),
          const SizedBox(height: DesignTokens.spacingL),
          TextField(
            controller: _expensesController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Monthly core expenses (optional)',
              hintText: 'e.g. 55k',
              prefixText: '${_selectedCurrency.symbol} ',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
          ),
          if (surplus != null) ...[
            const SizedBox(height: DesignTokens.spacingL),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(DesignTokens.spacingM),
              decoration: BoxDecoration(
                color: infoColors.informationBackground,
                borderRadius: BorderRadius.circular(DesignTokens.radius),
                border: Border.all(color: infoColors.informationBorder),
              ),
              child: Text(
                surplus > 0
                    ? 'Estimated monthly surplus: ${_selectedCurrency.symbol}${surplus.round()}'
                    : 'Expenses match or exceed income — focus on buffer & visibility first.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: infoColors.informationForeground,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStepStarterGoals(BuildContext context) {
    final expenses = CompactAmountParser.parse(_expensesController.text);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(DesignTokens.spacingL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Pick starter goals',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Text(
            'Start with what matters most. You can edit or add more anytime.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: DesignTokens.spacingL),
          ..._templates.map((tpl) {
            final selected = _selectedGoalIds.contains(tpl.id);
            final target = (tpl.isEmergency &&
                    expenses != null &&
                    expenses > 0)
                ? expenses * 6
                : tpl.defaultTarget;
            return Padding(
              padding: const EdgeInsets.only(bottom: DesignTokens.spacingM),
              child: CheckboxListTile(
                value: selected,
                onChanged: (val) {
                  setState(() {
                    if (val == true) {
                      _selectedGoalIds.add(tpl.id);
                    } else {
                      _selectedGoalIds.remove(tpl.id);
                    }
                  });
                },
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(DesignTokens.cardRadius),
                  side: BorderSide(
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                secondary: Icon(tpl.icon),
                title: Text(
                  tpl.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                subtitle: Text(
                  '${tpl.subtitle}\nTarget: ${_selectedCurrency.symbol}${target.round()}',
                ),
                isThreeLine: true,
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildStepFirstAccount(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(DesignTokens.spacingL),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Add your first account',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: DesignTokens.spacingS),
          Text(
            'Enter an approximate balance you track manually. Leave balance blank to add accounts later.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: DesignTokens.spacingXl),
          TextField(
            controller: _accountNameController,
            decoration: InputDecoration(
              labelText: 'Account name',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
          ),
          const SizedBox(height: DesignTokens.spacingL),
          TextField(
            controller: _accountBalanceController,
            decoration: InputDecoration(
              labelText: 'Current balance (optional)',
              hintText: 'e.g. 50k',
              prefixText: '${_selectedCurrency.symbol} ',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(DesignTokens.radius),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
