import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/goal_creation_prefill.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/screens/goal_creation_screen.dart';
import 'package:goal_x/services/affordability_shield_service.dart';
import 'package:goal_x/services/funnel_telemetry_service.dart';
import 'package:goal_x/services/ledger_math.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/theme/design_tokens.dart';
import 'package:goal_x/theme/interaction_state_colors.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';
import 'package:goal_x/utils/datetime_utils.dart';
import 'package:goal_x/utils/responsive_utils.dart';
import 'package:goal_x/widgets/premium/premium_widgets.dart';

enum SimulateLabTool {
  affordability,
  fire,
  sipStepUp,
  emergencyRunway,
  emiPrepayment,
  taxRegime,
}

extension SimulateLabToolMeta on SimulateLabTool {
  String get shortLabel => switch (this) {
        SimulateLabTool.affordability => 'Affordability',
        SimulateLabTool.fire => 'FIRE',
        SimulateLabTool.sipStepUp => 'SIP Step-Up',
        SimulateLabTool.emergencyRunway => 'Runway',
        SimulateLabTool.emiPrepayment => 'EMI Prepay',
        SimulateLabTool.taxRegime => 'Tax Regime',
      };

  String get title => switch (this) {
        SimulateLabTool.affordability => 'Affordability Shield',
        SimulateLabTool.fire => 'FIRE & Coast-FIRE',
        SimulateLabTool.sipStepUp => 'SIP Step-Up & Inflation',
        SimulateLabTool.emergencyRunway => 'Emergency Runway',
        SimulateLabTool.emiPrepayment => 'EMI Prepayment',
        SimulateLabTool.taxRegime => 'Old vs New Tax Regime',
      };

  IconData get icon => switch (this) {
        SimulateLabTool.affordability => Icons.shield_outlined,
        SimulateLabTool.fire => Icons.local_fire_department_outlined,
        SimulateLabTool.sipStepUp => Icons.trending_up_rounded,
        SimulateLabTool.emergencyRunway => Icons.health_and_safety_outlined,
        SimulateLabTool.emiPrepayment => Icons.speed_rounded,
        SimulateLabTool.taxRegime => Icons.balance_rounded,
      };
}

/// Interactive Plan & Simulate Lab wired directly to [SaraFinanceCalculators],
/// [AffordabilityShieldService], live user records, Goal creation, and Sara.
class SimulateLabScreen extends StatefulWidget {
  const SimulateLabScreen({
    super.key,
    this.initialTool = SimulateLabTool.affordability,
    this.onOpenSara,
    this.goalBuilder,
  });

  final SimulateLabTool initialTool;
  final void Function({String? initialPrompt})? onOpenSara;

  /// Test seam for verifying [GoalCreationPrefill] outputs in widget tests.
  final Widget Function(GoalCreationPrefill prefill)? goalBuilder;

  @override
  State<SimulateLabScreen> createState() => _SimulateLabScreenState();
}

class _SimulateLabScreenState extends State<SimulateLabScreen> {
  final StorageManager _storage = StorageManager();
  late SimulateLabTool _activeTool;

  // Affordability state
  final _purchaseCtrl = TextEditingController();
  bool _affordIsEmi = false;
  double _affordEmiRate = 14.0;
  int _affordEmiMonths = 12;
  String? _affordSelectedGoalUuid;

  // FIRE state
  FireMode _fireMode = FireMode.regular;
  final _fireMonthlyExpenseCtrl = TextEditingController();
  final _fireCurrentCorpusCtrl = TextEditingController();
  int _fireYears = 15;
  double _fireReturn = 11.0;
  double _fireInflation = 6.0;

  // SIP Step-Up state
  final _sipMonthlyCtrl = TextEditingController();
  double _sipStepUp = 10.0;
  double _sipReturn = 12.0;
  double _sipInflation = 6.0;
  int _sipYears = 10;

  // Emergency Runway state
  final _efMonthlyExpenseCtrl = TextEditingController();
  final _efLiquidCtrl = TextEditingController();
  int _efTargetMonths = 6;
  double _efMonthlyTopUp = 10000;

  // EMI Prepayment state
  final _emiPrincipalCtrl = TextEditingController();
  double _emiRate = 9.0;
  int _emiTenureMonths = 120;
  double _emiExtraMonthly = 5000;
  final _emiLumpSumCtrl = TextEditingController(text: '0');

  // Tax Regime state
  final _taxGrossCtrl = TextEditingController();
  double _tax80C = 150000;
  double _tax80D = 25000;
  double _taxNps = 50000;
  final _taxOtherCtrl = TextEditingController(text: '0');

  bool _isInr = true;
  String _currencySymbol = '₹';

  double _defaultScale(double inrAmount, double usdAmount) =>
      _isInr ? inrAmount : usdAmount;

  @override
  void initState() {
    super.initState();
    _activeTool = widget.initialTool;
    _seedInitialValues();
    FunnelTelemetryService.instance.track(
      FunnelEvent.simulatorOpened,
      properties: {'simulator': _activeTool.name},
    );
  }

  @override
  void dispose() {
    _purchaseCtrl.dispose();
    _fireMonthlyExpenseCtrl.dispose();
    _fireCurrentCorpusCtrl.dispose();
    _sipMonthlyCtrl.dispose();
    _efMonthlyExpenseCtrl.dispose();
    _efLiquidCtrl.dispose();
    _emiPrincipalCtrl.dispose();
    _emiLumpSumCtrl.dispose();
    _taxGrossCtrl.dispose();
    _taxOtherCtrl.dispose();
    super.dispose();
  }

  void _seedInitialValues() {
    final selectedCurrency = Get.isRegistered<HomeController>()
        ? HomeController.to.selectedCurrency.value
        : null;
    _currencySymbol = selectedCurrency?.symbol ?? '₹';
    _isInr = (selectedCurrency?.name ?? 'INR').toUpperCase() == 'INR';

    final accounts = Get.isRegistered<AccountController>()
        ? AccountController.to.accounts
            .where((a) => a.deletedAt == null && !a.archived)
            .toList(growable: false)
        : const <Account>[];
    final goals = Get.isRegistered<GoalController>()
        ? GoalController.to.dashboardGoals
            .where((g) => g.deletedAt == null && !g.archived && !g.completed)
            .toList(growable: false)
        : const <SavingsGoal>[];

    final liquidSavings = accounts
        .where((a) => a.goalAvailability == GoalAvailability.availableNow.name)
        .fold<double>(
            0.0, (sum, a) => LedgerMath.addAmounts(sum, a.currentBalance));
    final investedCorpus = accounts
        .where((a) => a.accountType != AccountType.piggyBank.name)
        .fold<double>(
            0.0, (sum, a) => LedgerMath.addAmounts(sum, a.currentBalance));

    final income = _storage.getMonthlyBaselineIncome();
    final expenses = _storage.getMonthlyBaselineExpenses();
    final defaultExpenses =
        expenses ?? _defaultScale(45000.0, 2200.0);
    final defaultIncome =
        income ?? math.max(defaultExpenses * 1.5, _defaultScale(100000.0, 4500.0));
    final defaultSurplus = math.max(0.0, defaultIncome - defaultExpenses);

    _purchaseCtrl.text = _defaultScale(60000, 1200).round().toString();
    _affordSelectedGoalUuid = goals.isNotEmpty ? goals.first.uuid : null;

    _fireMonthlyExpenseCtrl.text = defaultExpenses.round().toString();
    _fireCurrentCorpusCtrl.text =
        (investedCorpus > 0 ? investedCorpus : _defaultScale(500000, 15000))
            .round()
            .toString();

    _sipMonthlyCtrl.text =
        math.max(_defaultScale(10000, 300), defaultSurplus * 0.4)
            .round()
            .toString();

    _efMonthlyExpenseCtrl.text = defaultExpenses.round().toString();
    _efLiquidCtrl.text = liquidSavings.round().toString();
    _efMonthlyTopUp =
        math.max(_defaultScale(5000, 150), defaultSurplus * 0.5).roundToDouble();

    final loanGoal = goals.firstWhereOrNull(
        (g) => g.type == GoalType.loanPrepayment.name && g.targetAmount > 0);
    _emiPrincipalCtrl.text =
        (loanGoal?.targetAmount ?? _defaultScale(1500000, 25000))
            .round()
            .toString();
    _emiExtraMonthly = _defaultScale(5000, 150);

    _taxGrossCtrl.text = (defaultIncome * 12).round().toString();
  }

  double get _liquidSavings {
    if (!Get.isRegistered<AccountController>()) return 0.0;
    return AccountController.to.accounts
        .where((a) =>
            a.deletedAt == null &&
            !a.archived &&
            a.goalAvailability == GoalAvailability.availableNow.name)
        .fold<double>(
            0.0, (sum, a) => LedgerMath.addAmounts(sum, a.currentBalance));
  }

  double get _monthlyExpenses =>
      _storage.getMonthlyBaselineExpenses() ?? _defaultScale(45000.0, 2200.0);

  double get _monthlySurplus {
    final income = _storage.getMonthlyBaselineIncome();
    final expenses = _storage.getMonthlyBaselineExpenses();
    if (income != null && expenses != null) {
      return math.max(0.0, income - expenses);
    }
    return _defaultScale(25000.0, 800.0);
  }

  List<SavingsGoal> get _activeGoals {
    if (!Get.isRegistered<GoalController>()) return const [];
    return GoalController.to.dashboardGoals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);
  }

  double _goalRemaining(SavingsGoal goal) {
    if (!Get.isRegistered<TransactionController>()) return goal.targetAmount;
    final saved = LedgerMath.goalProgress(
      TransactionController.to.transactions
          .where((t) => t.deletedAt == null && t.goalUuid == goal.uuid)
          .map((t) => (type: t.type, amount: t.amount)),
    );
    return math.max(0.0, goal.targetAmount - saved);
  }

  double _parsePositive(TextEditingController ctrl, double fallback) {
    final parsed = CompactAmountParser.parse(ctrl.text);
    if (parsed == null || !parsed.isFinite || parsed <= 0) return fallback;
    return parsed;
  }

  double _parseNonNegative(TextEditingController ctrl, double fallback) {
    final parsed = CompactAmountParser.parse(ctrl.text);
    if (parsed == null || !parsed.isFinite || parsed < 0) return fallback;
    return parsed;
  }

  void _handleTurnIntoGoal() {
    final prefill = _buildGoalPrefill();
    FunnelTelemetryService.instance.track(
      FunnelEvent.simulatorConvertedToGoal,
      properties: {'simulator': _activeTool.name},
    );
    if (widget.goalBuilder != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => widget.goalBuilder!(prefill)),
      );
      return;
    }
    Get.to(() => GoalCreationScreen(key: UniqueKey(), prefill: prefill));
  }

  void _handleAskSara() {
    final prompt = _buildSaraPrompt();
    FunnelTelemetryService.instance.track(
      FunnelEvent.simulatorAskedSara,
      properties: {'simulator': _activeTool.name},
    );
    if (widget.onOpenSara != null) {
      Navigator.of(context).pop();
      widget.onOpenSara!(initialPrompt: prompt);
    } else {
      Get.toNamed('/sara', arguments: prompt);
    }
  }

  GoalCreationPrefill _buildGoalPrefill() {
    final now = DateTime.now();
    switch (_activeTool) {
      case SimulateLabTool.affordability:
        final amount = _parsePositive(_purchaseCtrl, _defaultScale(60000, 1200));
        final months = _monthlySurplus > 0
            ? (amount / _monthlySurplus).ceil().clamp(1, 120)
            : 6;
        return GoalCreationPrefill(
          title: 'Planned purchase reserve',
          targetAmount: amount,
          targetDate: DateTime(now.year, now.month + months, now.day),
          goalType: GoalType.purchase,
          priority: Priority.medium,
          goalMode: GoalMode.oneTime,
        );
      case SimulateLabTool.fire:
        final exp =
            _parsePositive(_fireMonthlyExpenseCtrl, _defaultScale(45000, 2200));
        final corpus = _parseNonNegative(_fireCurrentCorpusCtrl, 0.0);
        final res = SaraFinanceCalculators.calculateFireCorpus(
          currentAnnualExpenses: exp * 12,
          currentInvestedCorpus: corpus,
          yearsToRetirement: _fireYears,
          annualInflationPercent: _fireInflation,
          expectedAnnualReturnPercent: _fireReturn,
          mode: _fireMode,
        );
        final monthlySip = math.max(_defaultScale(5000, 150), res.requiredMonthlySip);
        return GoalCreationPrefill(
          title: '${_fireMode.name.toUpperCase()} FIRE Corpus',
          targetAmount: res.targetFireCorpus,
          targetDate: DateTime(now.year + math.max(1, _fireYears), now.month, now.day),
          goalType: GoalType.investment,
          priority: Priority.high,
          goalMode: GoalMode.recurringContribution,
          recurrenceFrequency: RecurrenceFrequency.monthly,
          cycleTargetAmount: monthlySip,
          monthlyCommitment: monthlySip,
        );
      case SimulateLabTool.sipStepUp:
        final monthly = _parsePositive(_sipMonthlyCtrl, _defaultScale(10000, 300));
        final res = SaraFinanceCalculators.calculateSipStepUp(
          monthlySip: monthly,
          annualReturnPercent: _sipReturn,
          years: _sipYears,
          annualStepUpPercent: _sipStepUp,
        );
        return GoalCreationPrefill(
          title: '${_sipYears}Y Step-Up SIP Wealth',
          targetAmount: res.estimatedCorpus,
          targetDate: DateTime(now.year + _sipYears, now.month, now.day),
          goalType: GoalType.investment,
          priority: Priority.high,
          goalMode: GoalMode.recurringContribution,
          recurrenceFrequency: RecurrenceFrequency.monthly,
          cycleTargetAmount: monthly,
          stepUpPercent: _sipStepUp > 0 ? _sipStepUp : null,
        );
      case SimulateLabTool.emergencyRunway:
        final exp =
            _parsePositive(_efMonthlyExpenseCtrl, _defaultScale(45000, 2200));
        final ef = SaraFinanceCalculators.calculateEmergencyFund(
          monthlyEssentialExpenses: exp,
          targetMonths: _efTargetMonths,
          currentLiquidSavings: _parseNonNegative(_efLiquidCtrl, 0.0),
        );
        final months = _efMonthlyTopUp > 0 && ef.gap > 0
            ? (ef.gap / _efMonthlyTopUp).ceil().clamp(1, 60)
            : _efTargetMonths;
        return GoalCreationPrefill(
          title: '$_efTargetMonths-Month Emergency Fund',
          targetAmount: ef.targetCorpus,
          targetDate: DateTime(now.year, now.month + months, now.day),
          goalType: GoalType.emergency,
          priority: Priority.high,
          goalMode: GoalMode.oneTime,
          monthlyCommitment: _efMonthlyTopUp,
        );
      case SimulateLabTool.emiPrepayment:
        final extra = _emiExtraMonthly > 0
            ? _emiExtraMonthly
            : _defaultScale(5000, 150);
        final lump = _parseNonNegative(_emiLumpSumCtrl, 0.0);
        final target = math.max(extra * 12, lump);
        return GoalCreationPrefill(
          title: 'Loan Prepayment Boost',
          targetAmount: target,
          targetDate: DateTime(now.year + 1, now.month, now.day),
          goalType: GoalType.loanPrepayment,
          priority: Priority.high,
          goalMode: GoalMode.recurringContribution,
          recurrenceFrequency: RecurrenceFrequency.monthly,
          cycleTargetAmount: extra,
        );
      case SimulateLabTool.taxRegime:
        final savingsTarget = _tax80C + _tax80D + _taxNps;
        final amount = savingsTarget > 0 ? savingsTarget : _defaultScale(150000, 2000);
        return GoalCreationPrefill(
          title: 'Annual Tax-Saving Reserve',
          targetAmount: amount,
          targetDate: DateTime(now.year + (now.month >= 3 ? 1 : 0), 3, 15),
          goalType: GoalType.investment,
          priority: Priority.medium,
          goalMode: GoalMode.recurringObligation,
          recurrenceFrequency: RecurrenceFrequency.yearly,
        );
    }
  }

  String _buildSaraPrompt() {
    final s = _currencySymbol;
    switch (_activeTool) {
      case SimulateLabTool.affordability:
        final amount = _parsePositive(_purchaseCtrl, _defaultScale(60000, 1200));
        return 'Can I afford a $s${amount.round()} purchase '
            '${_affordIsEmi ? "on $_affordEmiMonths-month EMI at ${_affordEmiRate.toStringAsFixed(1)}%" : "in cash"}?';
      case SimulateLabTool.fire:
        final exp =
            _parsePositive(_fireMonthlyExpenseCtrl, _defaultScale(45000, 2200));
        final corpus = _parseNonNegative(_fireCurrentCorpusCtrl, 0.0);
        return 'Check my ${_fireMode.name} FIRE readiness with $s${exp.round()} monthly expenses, '
            '$s${corpus.round()} invested corpus, $_fireYears years to retirement at ${_fireReturn.toStringAsFixed(1)}% return.';
      case SimulateLabTool.sipStepUp:
        final monthly = _parsePositive(_sipMonthlyCtrl, _defaultScale(10000, 300));
        return 'Calculate SIP growth for $s${monthly.round()}/month with ${_sipStepUp.toStringAsFixed(0)}% annual step-up '
            'over $_sipYears years at ${_sipReturn.toStringAsFixed(1)}% expected return.';
      case SimulateLabTool.emergencyRunway:
        final exp =
            _parsePositive(_efMonthlyExpenseCtrl, _defaultScale(45000, 2200));
        final liquid = _parseNonNegative(_efLiquidCtrl, 0.0);
        return 'Evaluate my $_efTargetMonths-month emergency fund with $s${exp.round()} monthly expenses and $s${liquid.round()} liquid savings.';
      case SimulateLabTool.emiPrepayment:
        final p = _parsePositive(_emiPrincipalCtrl, _defaultScale(1500000, 25000));
        return 'Calculate EMI prepayment savings on $s${p.round()} at ${_emiRate.toStringAsFixed(1)}% over $_emiTenureMonths months '
            'with $s${_emiExtraMonthly.round()} extra per month.';
      case SimulateLabTool.taxRegime:
        final gross = _parsePositive(_taxGrossCtrl, _defaultScale(1500000, 60000));
        return 'Compare old vs new tax regime for $s${gross.round()} gross annual income with '
            '$s${_tax80C.round()} 80C, $s${_tax80D.round()} 80D, and $s${_taxNps.round()} NPS.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Plan & Simulate Lab'),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ResponsiveUtils.maxReadableContentWidth,
            ),
            child: Column(
              children: [
                SizedBox(
                  height: 52,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: DesignTokens.spacingL,
                      vertical: DesignTokens.spacingS,
                    ),
                    itemCount: SimulateLabTool.values.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(width: DesignTokens.spacingS),
                    itemBuilder: (context, index) {
                      final tool = SimulateLabTool.values[index];
                      final selected = _activeTool == tool;
                      return ChoiceChip(
                        key: ValueKey('simulate-lab-chip-${tool.name}'),
                        avatar: Icon(tool.icon, size: 16),
                        label: Text(tool.shortLabel),
                        selected: selected,
                        onSelected: (_) {
                          setState(() => _activeTool = tool);
                          FunnelTelemetryService.instance.track(
                            FunnelEvent.simulatorOpened,
                            properties: {'simulator': tool.name},
                          );
                        },
                      );
                    },
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: ResponsiveUtils.getResponsivePadding(context),
                    children: [
                      _buildActiveSimulator(context),
                      const SizedBox(height: DesignTokens.spacingL),
                      PremiumCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            PremiumButton.primary(
                              key: const ValueKey('simulate-turn-into-goal'),
                              label: 'Turn into Goal',
                              icon: Icons.flag_outlined,
                              fullWidth: true,
                              onPressed: _handleTurnIntoGoal,
                            ),
                            const SizedBox(height: DesignTokens.spacingS),
                            OutlinedButton.icon(
                              key: const ValueKey('simulate-ask-sara'),
                              onPressed: _handleAskSara,
                              icon: const Icon(Icons.auto_awesome_outlined),
                              label: Text(
                                'Ask Sara about this',
                                style: theme.textTheme.labelLarge,
                              ),
                            ),
                          ],
                        ),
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

  Widget _buildActiveSimulator(BuildContext context) => switch (_activeTool) {
        SimulateLabTool.affordability => _buildAffordability(context),
        SimulateLabTool.fire => _buildFire(context),
        SimulateLabTool.sipStepUp => _buildSipStepUp(context),
        SimulateLabTool.emergencyRunway => _buildEmergencyRunway(context),
        SimulateLabTool.emiPrepayment => _buildEmiPrepayment(context),
        SimulateLabTool.taxRegime => _buildTaxRegime(context),
      };

  Widget _buildAffordability(BuildContext context) {
    final theme = Theme.of(context);
    final infoColors = InteractionStateColors.of(context);
    final s = _currencySymbol;
    final purchase = _parseNonNegative(_purchaseCtrl, 0.0);
    final goals = _activeGoals;
    final selectedGoal = goals.firstWhereOrNull(
      (g) => g.uuid == _affordSelectedGoalUuid,
    );

    final result = AffordabilityShieldService.evaluate(
      purchaseAmount: purchase,
      currentLiquidSavings: _liquidSavings,
      monthlyEssentialExpenses: _monthlyExpenses,
      monthlySurplus: _monthlySurplus,
      isEmi: _affordIsEmi,
      emiAnnualRatePercent: _affordEmiRate,
      emiTenureMonths: _affordEmiMonths,
      selectedGoalRemainingAmount:
          selectedGoal == null ? 0.0 : _goalRemaining(selectedGoal),
      selectedGoalMonthlyContribution: selectedGoal?.monthlyCommitment ?? 0.0,
    );

    final (verdictLabel, verdictBg, verdictFg) = switch (result.verdict) {
      AffordabilityVerdict.comfortable => (
          'Comfortable',
          infoColors.successBackground,
          infoColors.successForeground,
        ),
      AffordabilityVerdict.caution => (
          'Caution',
          infoColors.warningBackground,
          infoColors.warningForeground,
        ),
      AffordabilityVerdict.stretch => (
          'Stretch — Wait & Save',
          theme.colorScheme.errorContainer,
          theme.colorScheme.onErrorContainer,
        ),
    };

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-affordability-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Can I afford this?', style: theme.textTheme.titleMedium),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _purchaseCtrl,
                label: 'Purchase price',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Pay Cash')),
                  ButtonSegment(value: true, label: Text('Monthly EMI')),
                ],
                selected: {_affordIsEmi},
                onSelectionChanged: (v) =>
                    setState(() => _affordIsEmi = v.first),
              ),
              if (_affordIsEmi) ...[
                const SizedBox(height: DesignTokens.spacingM),
                _SliderControl(
                  label: 'EMI Tenure: $_affordEmiMonths months',
                  value: _affordEmiMonths.toDouble(),
                  min: 3,
                  max: 36,
                  divisions: 11,
                  onChanged: (v) =>
                      setState(() => _affordEmiMonths = v.round()),
                ),
                _SliderControl(
                  label: 'Interest rate: ${_affordEmiRate.toStringAsFixed(1)}%',
                  value: _affordEmiRate,
                  min: 0,
                  max: 24,
                  divisions: 48,
                  onChanged: (v) => setState(() => _affordEmiRate = v),
                ),
              ],
              if (goals.isNotEmpty) ...[
                const SizedBox(height: DesignTokens.spacingL),
                DropdownButtonFormField<String?>(
                  initialValue: selectedGoal?.uuid,
                  decoration: const InputDecoration(
                    labelText: 'Measure impact on goal',
                  ),
                  items: goals
                      .map((g) => DropdownMenuItem<String?>(
                            value: g.uuid,
                            child: Text(g.title ?? 'Goal'),
                          ))
                      .toList(),
                  onChanged: (v) =>
                      setState(() => _affordSelectedGoalUuid = v),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-affordability-result'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: verdictBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      verdictLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: verdictFg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(result.summaryLine, style: theme.textTheme.bodyMedium),
              const SizedBox(height: DesignTokens.spacingM),
              _MetricGrid(
                items: [
                  _MetricTileData(
                    'Runway impact',
                    '${result.runwayBeforeMonths.toStringAsFixed(1)} -> ${result.runwayAfterMonths.toStringAsFixed(1)} mo',
                  ),
                  if (_affordIsEmi)
                    _MetricTileData(
                      'Monthly EMI',
                      '$s${CompactAmountParser.format(result.monthlyEmi)}',
                    )
                  else
                    _MetricTileData(
                      'Liquid left',
                      '$s${CompactAmountParser.format(math.max(0, _liquidSavings - purchase))}',
                    ),
                  _MetricTileData(
                    'Goal delay',
                    result.goalDelayMonths > 0
                        ? '+${result.goalDelayMonths.toStringAsFixed(1)} mo'
                        : '0 mo',
                  ),
                  _MetricTileData(
                    'Wait & save',
                    result.safePurchaseDate == null
                        ? 'Set monthly income'
                        : '${result.waitAndSaveMonths} mo (${DateTimeUtils.formatTargetDate(result.safePurchaseDate!)})',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFire(BuildContext context) {
    final theme = Theme.of(context);
    final infoColors = InteractionStateColors.of(context);
    final s = _currencySymbol;
    final monthlyExp =
        _parsePositive(_fireMonthlyExpenseCtrl, _defaultScale(45000, 2200));
    final currentCorpus = _parseNonNegative(_fireCurrentCorpusCtrl, 0.0);

    final res = SaraFinanceCalculators.calculateFireCorpus(
      currentAnnualExpenses: monthlyExp * 12,
      currentInvestedCorpus: currentCorpus,
      yearsToRetirement: _fireYears,
      annualInflationPercent: _fireInflation,
      expectedAnnualReturnPercent: _fireReturn,
      mode: _fireMode,
    );

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-fire-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('FIRE & Coast-FIRE Roadmap',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: DesignTokens.spacingS),
              Wrap(
                spacing: DesignTokens.spacingS,
                children: FireMode.values.map((m) {
                  final label = switch (m) {
                    FireMode.lean => 'Lean (4% SWR)',
                    FireMode.regular => 'Regular (3.5%)',
                    FireMode.fat => 'Fat (3%)',
                    FireMode.coast => 'Coast',
                  };
                  return ChoiceChip(
                    label: Text(label),
                    selected: _fireMode == m,
                    onSelected: (_) => setState(() => _fireMode = m),
                  );
                }).toList(),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _fireMonthlyExpenseCtrl,
                label: 'Current monthly expenses',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _fireCurrentCorpusCtrl,
                label: 'Current invested corpus',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderControl(
                label: 'Years to financial independence: $_fireYears yr',
                value: _fireYears.toDouble(),
                min: 1,
                max: 40,
                divisions: 39,
                onChanged: (v) => setState(() => _fireYears = v.round()),
              ),
              _SliderControl(
                label: 'Expected return: ${_fireReturn.toStringAsFixed(1)}%',
                value: _fireReturn,
                min: 4,
                max: 16,
                divisions: 24,
                onChanged: (v) => setState(() => _fireReturn = v),
              ),
              _SliderControl(
                label: 'Inflation: ${_fireInflation.toStringAsFixed(1)}%',
                value: _fireInflation,
                min: 3,
                max: 10,
                divisions: 14,
                onChanged: (v) => setState(() => _fireInflation = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-fire-result'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: res.isCoastFireReached
                      ? infoColors.successBackground
                      : infoColors.informationBackground,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  res.isCoastFireReached
                      ? 'Coast-FIRE Reached Today'
                      : 'Coast-FIRE target today: $s${CompactAmountParser.format(res.coastFireNumberToday)}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: res.isCoastFireReached
                        ? infoColors.successForeground
                        : infoColors.informationForeground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _MetricGrid(
                items: [
                  _MetricTileData(
                    'Target FIRE corpus',
                    '$s${CompactAmountParser.format(res.targetFireCorpus)}',
                  ),
                  _MetricTileData(
                    'Projected current corpus',
                    '$s${CompactAmountParser.format(res.projectedCurrentCorpus)}',
                  ),
                  _MetricTileData(
                    'Required monthly SIP',
                    '$s${CompactAmountParser.format(res.requiredMonthlySip)}',
                  ),
                  _MetricTileData(
                    'Expenses at retirement',
                    '$s${CompactAmountParser.format(res.annualExpensesAtRetirement)}/yr',
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                'Illustrative projection (${res.corpusMultiplier.toStringAsFixed(1)}x expenses, ${res.safeWithdrawalRatePercent.toStringAsFixed(1)}% SWR) — not guaranteed.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSipStepUp(BuildContext context) {
    final theme = Theme.of(context);
    final s = _currencySymbol;
    final monthly =
        _parsePositive(_sipMonthlyCtrl, _defaultScale(10000, 300));
    final res = SaraFinanceCalculators.calculateSipStepUp(
      monthlySip: monthly,
      annualReturnPercent: _sipReturn,
      years: _sipYears,
      annualStepUpPercent: _sipStepUp,
    );
    final inflationDiscount = math.pow(1.0 + _sipInflation / 100.0, _sipYears);
    final realPurchasingPower =
        ((res.estimatedCorpus / inflationDiscount) * 100).round() / 100.0;

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-sip-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('SIP Step-Up & Inflation Check',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _sipMonthlyCtrl,
                label: 'Starting monthly SIP',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderControl(
                label: 'Annual salary step-up: ${_sipStepUp.toStringAsFixed(0)}%',
                value: _sipStepUp,
                min: 0,
                max: 25,
                divisions: 25,
                onChanged: (v) => setState(() => _sipStepUp = v),
              ),
              _SliderControl(
                label: 'Expected annual return: ${_sipReturn.toStringAsFixed(1)}%',
                value: _sipReturn,
                min: 4,
                max: 18,
                divisions: 28,
                onChanged: (v) => setState(() => _sipReturn = v),
              ),
              _SliderControl(
                label: 'Annual inflation: ${_sipInflation.toStringAsFixed(1)}%',
                value: _sipInflation,
                min: 0,
                max: 10,
                divisions: 20,
                onChanged: (v) => setState(() => _sipInflation = v),
              ),
              _SliderControl(
                label: 'Horizon: $_sipYears years',
                value: _sipYears.toDouble(),
                min: 1,
                max: 35,
                divisions: 34,
                onChanged: (v) => setState(() => _sipYears = v.round()),
              ),
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-sip-result'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _MetricGrid(
                items: [
                  _MetricTileData(
                    'Total invested',
                    '$s${CompactAmountParser.format(res.totalInvested)}',
                  ),
                  _MetricTileData(
                    'Nominal corpus',
                    '$s${CompactAmountParser.format(res.estimatedCorpus)}',
                  ),
                  _MetricTileData(
                    'Estimated gain',
                    '$s${CompactAmountParser.format(res.estimatedGain)}',
                  ),
                  _MetricTileData(
                    'In today\'s money',
                    '$s${CompactAmountParser.format(realPurchasingPower)}',
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                'Illustrative compounding at ${_sipReturn.toStringAsFixed(1)}% return & ${_sipInflation.toStringAsFixed(1)}% inflation — not guaranteed.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmergencyRunway(BuildContext context) {
    final theme = Theme.of(context);
    final s = _currencySymbol;
    final exp =
        _parsePositive(_efMonthlyExpenseCtrl, _defaultScale(45000, 2200));
    final liquid = _parseNonNegative(_efLiquidCtrl, 0.0);

    final ef = SaraFinanceCalculators.calculateEmergencyFund(
      monthlyEssentialExpenses: exp,
      targetMonths: _efTargetMonths,
      currentLiquidSavings: liquid,
    );
    final monthsToTarget = _efMonthlyTopUp > 0 && ef.gap > 0
        ? (ef.gap / _efMonthlyTopUp).ceil()
        : 0;

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-runway-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Emergency Runway Stress Test',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _efMonthlyExpenseCtrl,
                label: 'Monthly essential expenses',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _efLiquidCtrl,
                label: 'Current liquid savings',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              Text('Target runway', style: theme.textTheme.bodySmall),
              const SizedBox(height: 6),
              Wrap(
                spacing: DesignTokens.spacingS,
                children: [3, 6, 9, 12]
                    .map((m) => ChoiceChip(
                          label: Text('$m mo'),
                          selected: _efTargetMonths == m,
                          onSelected: (_) =>
                              setState(() => _efTargetMonths = m),
                        ))
                    .toList(),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderControl(
                label:
                    'Monthly safety top-up: $s${_efMonthlyTopUp.round()}/mo',
                value: _efMonthlyTopUp.clamp(0.0, _defaultScale(100000, 5000)),
                min: 0,
                max: _defaultScale(100000, 5000),
                divisions: 20,
                onChanged: (v) => setState(() => _efMonthlyTopUp = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-runway-result'),
          child: _MetricGrid(
            items: [
              _MetricTileData(
                'Months covered',
                '${ef.monthsCovered.toStringAsFixed(1)} mo',
              ),
              _MetricTileData(
                'Target corpus',
                '$s${CompactAmountParser.format(ef.targetCorpus)}',
              ),
              _MetricTileData(
                'Safety gap',
                '$s${CompactAmountParser.format(ef.gap)}',
              ),
              _MetricTileData(
                'Time to target',
                ef.gap <= 0
                    ? 'Fully funded'
                    : (monthsToTarget > 0
                        ? '$monthsToTarget mo'
                        : 'Add top-up'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmiPrepayment(BuildContext context) {
    final theme = Theme.of(context);
    final infoColors = InteractionStateColors.of(context);
    final s = _currencySymbol;
    final principal =
        _parsePositive(_emiPrincipalCtrl, _defaultScale(1500000, 25000));
    final lumpSum = _parseNonNegative(_emiLumpSumCtrl, 0.0);

    final res = SaraFinanceCalculators.calculateEmiPrepayment(
      principal: principal,
      annualRatePercent: _emiRate,
      tenureMonths: _emiTenureMonths,
      extraMonthlyPayment: _emiExtraMonthly,
      lumpSumPrepayment: lumpSum,
    );

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-emi-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('EMI Prepayment Accelerator',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _emiPrincipalCtrl,
                label: 'Remaining loan principal',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderControl(
                label: 'Annual interest rate: ${_emiRate.toStringAsFixed(1)}%',
                value: _emiRate,
                min: 2,
                max: 20,
                divisions: 36,
                onChanged: (v) => setState(() => _emiRate = v),
              ),
              _SliderControl(
                label: 'Remaining tenure: $_emiTenureMonths months',
                value: _emiTenureMonths.toDouble(),
                min: 6,
                max: 360,
                divisions: 59,
                onChanged: (v) =>
                    setState(() => _emiTenureMonths = v.round()),
              ),
              _SliderControl(
                label:
                    'Extra monthly prepayment: $s${_emiExtraMonthly.round()}',
                value: _emiExtraMonthly.clamp(
                    0.0, _defaultScale(100000, 3000)),
                min: 0,
                max: _defaultScale(100000, 3000),
                divisions: 20,
                onChanged: (v) => setState(() => _emiExtraMonthly = v),
              ),
              _AmountInput(
                controller: _emiLumpSumCtrl,
                label: 'One-time lump sum prepayment',
                symbol: s,
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-emi-result'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: infoColors.successBackground,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Saves $s${CompactAmountParser.format(res.interestSaved)} · ${res.monthsSaved} months shaved off',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: infoColors.successForeground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _MetricGrid(
                items: [
                  _MetricTileData(
                    'Current EMI',
                    '$s${CompactAmountParser.format(res.monthlyEmi)}',
                  ),
                  _MetricTileData(
                    'Interest saved',
                    '$s${CompactAmountParser.format(res.interestSaved)}',
                  ),
                  _MetricTileData(
                    'Months saved',
                    '${res.monthsSaved} mo',
                  ),
                  _MetricTileData(
                    'Revised interest',
                    '$s${CompactAmountParser.format(res.revisedTotalInterest)}',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTaxRegime(BuildContext context) {
    final theme = Theme.of(context);
    final infoColors = InteractionStateColors.of(context);
    final gross = _parseNonNegative(_taxGrossCtrl, 0.0);
    final other = _parseNonNegative(_taxOtherCtrl, 0.0);

    final res = SaraFinanceCalculators.calculateTaxRegimeIllustrative(
      grossAnnualIncome: gross,
      deductions80C: _tax80C,
      deductions80D: _tax80D,
      nps80Ccd1b: _taxNps,
      otherOldRegimeDeductions: other,
    );

    final winnerText = switch (res.lowerTaxRegime) {
      'new' =>
        'New Regime saves ₹${CompactAmountParser.format(res.estimatedDifference)}/yr',
      'old' =>
        'Old Regime saves ₹${CompactAmountParser.format(res.estimatedDifference)}/yr',
      _ => 'Both regimes estimate equal tax',
    };

    return Column(
      children: [
        PremiumCard(
          key: const ValueKey('simulate-tax-inputs'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Old vs New Tax Regime',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Chip(
                    label: Text(
                      'India · ${res.financialYear}',
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _AmountInput(
                controller: _taxGrossCtrl,
                label: 'Gross annual salary income',
                symbol: '₹',
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _SliderControl(
                label: 'Section 80C (PPF/ELSS/EPF): ₹${_tax80C.round()}',
                value: _tax80C,
                min: 0,
                max: 150000,
                divisions: 15,
                onChanged: (v) => setState(() => _tax80C = v),
              ),
              _SliderControl(
                label: 'Section 80D (Health Ins.): ₹${_tax80D.round()}',
                value: _tax80D,
                min: 0,
                max: 100000,
                divisions: 20,
                onChanged: (v) => setState(() => _tax80D = v),
              ),
              _SliderControl(
                label: 'NPS 80CCD(1B): ₹${_taxNps.round()}',
                value: _taxNps,
                min: 0,
                max: 50000,
                divisions: 10,
                onChanged: (v) => setState(() => _taxNps = v),
              ),
              _AmountInput(
                controller: _taxOtherCtrl,
                label: 'HRA / Home loan interest (Old Regime)',
                symbol: '₹',
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
        const SizedBox(height: DesignTokens.spacingM),
        PremiumCard(
          key: const ValueKey('simulate-tax-result'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: infoColors.successBackground,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  winnerText,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: infoColors.successForeground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: DesignTokens.spacingM),
              _MetricGrid(
                items: [
                  _MetricTileData(
                    'New Regime est. tax',
                    '₹${CompactAmountParser.format(res.newRegimeTax)}',
                  ),
                  _MetricTileData(
                    'Old Regime est. tax',
                    '₹${CompactAmountParser.format(res.oldRegimeTax)}',
                  ),
                ],
              ),
              const SizedBox(height: DesignTokens.spacingS),
              Text(
                res.disclaimer,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AmountInput extends StatelessWidget {
  const _AmountInput({
    required this.controller,
    required this.label,
    required this.symbol,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final String symbol;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      decoration: InputDecoration(
        labelText: label,
        prefixText: '$symbol ',
      ),
      keyboardType: TextInputType.text,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[0-9a-zA-Z.,\s]')),
      ],
      onChanged: onChanged,
    );
  }
}

class _SliderControl extends StatelessWidget {
  const _SliderControl({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _MetricTileData {
  const _MetricTileData(this.label, this.value);
  final String label;
  final String value;
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.items});

  final List<_MetricTileData> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final colWidth = (constraints.maxWidth - DesignTokens.spacingM) / 2;
        return Wrap(
          spacing: DesignTokens.spacingM,
          runSpacing: DesignTokens.spacingM,
          children: items
              .map(
                (item) => SizedBox(
                  width: math.max(120, colWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.label,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.value,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              )
              .toList(growable: false),
        );
      },
    );
  }
}
