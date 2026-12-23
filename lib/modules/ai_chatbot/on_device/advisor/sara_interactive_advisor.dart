import 'dart:math' as math;

import 'package:goal_x/modules/ai_chatbot/models/clarification_question.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import '../calculators/sara_finance_calculators.dart';
import '../kb/sara_kb_database.dart';
import '../tools/sara_slot_parsers.dart';

/// Supported interactive personal-advisor diagnostic flows.
enum SaraAdvisorFlow {
  fireEligibility('fire_eligibility'),
  emergencyFund('emergency_fund'),
  financialHealth('financial_health'),
  affordability('affordability'),
  sipGoalGap('sip_goal_gap'),
  taxRegime('tax_regime');

  const SaraAdvisorFlow(this.wireName);
  final String wireName;

  static SaraAdvisorFlow? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireName == raw) return value;
    }
    return null;
  }
}

/// Active multi-turn state for an in-progress or recently completed advisor flow.
class SaraAdvisorSessionState {
  const SaraAdvisorSessionState({
    required this.flow,
    required this.params,
    this.pendingSlot,
    this.completed = false,
    this.suggestedGoalTitle,
    this.suggestedGoalTarget,
    this.suggestedMonthlyAmount,
    this.suggestedYears,
  });

  final SaraAdvisorFlow flow;
  final Map<String, dynamic> params;
  final String? pendingSlot;
  final bool completed;
  final String? suggestedGoalTitle;
  final double? suggestedGoalTarget;
  final double? suggestedMonthlyAmount;
  final int? suggestedYears;

  bool get isWaitingForSlot => pendingSlot != null && !completed;
}

/// Outcome returned by [SaraInteractiveAdvisor.tryHandle].
class SaraAdvisorTurnResult {
  const SaraAdvisorTurnResult({
    required this.handled,
    this.message,
    this.clarificationQuestion,
    this.suggestions = const <String>[],
    this.nextState,
    this.clearState = false,
    this.triggerFinalPlan = false,
    this.delegateToToolQuery,
  });

  const SaraAdvisorTurnResult.unhandled() : this(handled: false);

  final bool handled;
  final String? message;
  final ClarificationQuestion? clarificationQuestion;
  final List<String> suggestions;
  final SaraAdvisorSessionState? nextState;
  final bool clearState;

  /// When true, the engine should immediately emit a visual HTML5 plan.
  final bool triggerFinalPlan;

  /// When non-null, hand off to [SaraProgrammaticToolRouter] (e.g. create_goal).
  final String? delegateToToolQuery;
}

/// Deterministic, 100% on-device interactive personal finance advisor that reads
/// the user's live [SaraFinanceSnapshot], asks one [ClarificationQuestion] at a
/// time for missing inputs, persists confirmed baselines locally on-device, and
/// supports multi-turn scenario tweaks.
class SaraInteractiveAdvisor {
  const SaraInteractiveAdvisor();

  static const String _prefPrefixExpenses = 'advisor_baseline_monthly_expenses_';
  static const String _prefPrefixIncome = 'advisor_baseline_annual_income_';

  static final RegExp _cancelPattern = RegExp(
    r'\b(cancel|stop|never\s*mind|forget\s+it|exit|quit)\b',
    caseSensitive: false,
  );
  static final RegExp _visualPlanFollowUp = RegExp(
    r'\b(visual\s+plan|html\s*plan|generate\s+(?:my\s+)?(?:visual\s+)?(?:financial\s+)?plan|show\s+(?:me\s+)?(?:a\s+)?(?:visual\s+)?plan|final\s+plan)\b',
    caseSensitive: false,
  );
  static final RegExp _createGoalFollowUp = RegExp(
    r'\b(create|set\s*up|start|add|make)\b.{0,30}\b(goal|fire\s+goal|emergency\s+fund\s+goal|sip\s+goal|saving\s+goal)\b|^\s*(?:yes|sure|ok|okay|do\s+it|go\s+ahead)\b.{0,25}\b(create|goal|set\s*up)\b',
    caseSensitive: false,
  );

  // Trigger patterns for the 6 personal diagnostic flows.
  static final RegExp _pureDefinitionPrefix = RegExp(
    r'^\s*(?:what\s+is|what\s+does|define|explain|meaning\s+of|difference\s+between)\b',
    caseSensitive: false,
  );
  static final RegExp _fireDiagnosticPattern = RegExp(
    r'\b(check\s+(?:my\s+)?fire|fire\s+eligib\w*|am\s+i\s+(?:ready|eligible)\s+(?:for|to)\s+(?:fire|retire)|retire\s+early|can\s+i\s+(?:retire|fire)|my\s+fire\s+(?:number|readiness|status|plan|score|eligibility|corpus)|how\s+(?:to|can\s+i|do\s+i)\s+(?:achieve|reach|plan|start|get\s+to)\s+fire|(?:achieve|reach|plan\s+for|start)\s+fire|fire\s+(?:check|plan|roadmap|target|goal|readiness|calculator)|how\s+close\s+am\s+i\s+to\s+fire)\b',
    caseSensitive: false,
  );
  static final RegExp _emergencyDiagnosticPattern = RegExp(
    r'\b(is\s+my\s+emergency\s+fund\s+(?:enough|sufficient|ok|okay|ready)|check\s+(?:my\s+)?emergency\s+fund|emergency\s+fund\s+(?:check|status|readiness|gap|eligib\w*)|how\s+much\s+emergency\s+fund\s+do\s+i\s+need|am\s+i\s+covered\s+for\s+emergenc\w*)\b',
    caseSensitive: false,
  );
  static final RegExp _healthDiagnosticPattern = RegExp(
    r'\b(how\s+am\s+i\s+doing\s+financ\w*|check\s+(?:my\s+)?financial\s+health|financial\s+health\s+(?:check|score|review|summary)|review\s+my\s+(?:finances|money|goals)|am\s+i\s+on\s+track|audit\s+my\s+(?:finances|goals|savings))\b',
    caseSensitive: false,
  );
  static final RegExp _affordabilityPattern = RegExp(
    r'\b(can\s+i\s+afford|affordability\s+check|should\s+i\s+buy\s+(?:a|an|the|this)?\s*[a-z]+|is\s+it\s+safe\s+to\s+buy|can\s+we\s+afford)\b',
    caseSensitive: false,
  );
  static final RegExp _sipGapDiagnosticPattern = RegExp(
    r'\b(how\s+much\s+(?:sip|should\s+i\s+(?:save|invest))\s+(?:monthly|per\s+month|every\s+month|do\s+i\s+need)|plan\s+my\s+retirement|reach\s+(?:₹|rs\.?\s*|inr\s*)?\d|how\s+long\s+(?:will\s+it\s+take|to\s+reach))\b',
    caseSensitive: false,
  );
  static final RegExp _taxDiagnosticPattern = RegExp(
    r'\b(which\s+tax\s+regime\s+(?:is\s+better|suits\s+me|should\s+i\s+choose)|check\s+(?:my\s+)?(?:income\s+)?tax|calculate\s+(?:my\s+)?(?:income\s+)?tax|old\s+vs\.?\s*new\s+tax\s+(?:regime\s+)?for\s+me|tax\s+regime\s+for\s+(?:my\s+)?(?:salary|income))\b',
    caseSensitive: false,
  );

  // Scenario tweak signals when continuing a completed diagnostic.
  static final RegExp _scenarioTweakPattern = RegExp(
    r'\b(try|what\s+if|what\s+about|recalculate|change|assume|instead|with|switch\s+to|lean\s+fire|fat\s+fire|coast\s+fire|regular\s+fire|standard\s+fire|25x|30x|33x|35x|step[- ]?up|deductions?|buffer|months?|years?|return|cagr)\b',
    caseSensitive: false,
  );

  SaraAdvisorTurnResult tryHandle({
    required String userQuery,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    String? ownerUid,
    String? preferredName,
    SaraAdvisorSessionState? activeState,
  }) {
    final trimmed = userQuery.trim();
    if (trimmed.isEmpty) return const SaraAdvisorTurnResult.unhandled();

    // 1. Handle cancellation while waiting for a diagnostic slot.
    if (activeState != null &&
        activeState.isWaitingForSlot &&
        _cancelPattern.hasMatch(trimmed)) {
      return SaraAdvisorTurnResult(
        handled: true,
        clearState: true,
        message:
            'No problem — I paused that check. Whenever you want to run a FIRE, emergency fund, or goal check, just ask.',
        suggestions: const [
          'Check my financial health',
          'Is my emergency fund enough?',
          'Compare PPF vs ELSS',
        ],
      );
    }

    // 2. If user clicked/asked for a visual plan or goal creation right after a diagnostic.
    if (activeState != null && activeState.completed) {
      if (_visualPlanFollowUp.hasMatch(trimmed)) {
        return SaraAdvisorTurnResult(
          handled: true,
          nextState: activeState,
          triggerFinalPlan: true,
        );
      }
      if (_createGoalFollowUp.hasMatch(trimmed) &&
          activeState.suggestedGoalTitle != null &&
          (activeState.suggestedGoalTarget ?? 0) > 0) {
        final target = activeState.suggestedGoalTarget!.round();
        final title = activeState.suggestedGoalTitle!;
        final monthly = activeState.suggestedMonthlyAmount;
        final toolPrompt = (monthly != null && monthly >= 500)
            ? 'Create a recurring goal "$title" for $currencySymbol${monthly.round()} per month'
            : 'Create a goal "$title" for $currencySymbol$target';
        return SaraAdvisorTurnResult(
          handled: true,
          clearState: true,
          delegateToToolQuery: toolPrompt,
        );
      }
    }

    // 3. Check if a brand-new diagnostic flow is explicitly requested.
    final explicitFlow = _detectExplicitFlow(trimmed);
    if (explicitFlow != null) {
      return _startOrRunFlow(
        flow: explicitFlow,
        userQuery: trimmed,
        snapshot: snapshot,
        db: db,
        currencySymbol: currencySymbol,
        ownerUid: ownerUid,
        preferredName: preferredName,
        seedParams: <String, dynamic>{},
      );
    }

    // 4. Continue an active waiting-for-slot diagnostic turn.
    if (activeState != null && activeState.isWaitingForSlot) {
      return _continuePendingSlot(
        state: activeState,
        userQuery: trimmed,
        snapshot: snapshot,
        db: db,
        currencySymbol: currencySymbol,
        ownerUid: ownerUid,
        preferredName: preferredName,
      );
    }

    // 5. Continue a completed diagnostic if the user is tweaking parameters
    //    (e.g., "what about 30x?", "try lean fire", "what if my expenses are 80k?").
    if (activeState != null &&
        activeState.completed &&
        _looksLikeScenarioTweak(trimmed)) {
      return _applyScenarioTweak(
        state: activeState,
        userQuery: trimmed,
        snapshot: snapshot,
        db: db,
        currencySymbol: currencySymbol,
        ownerUid: ownerUid,
        preferredName: preferredName,
      );
    }

    return const SaraAdvisorTurnResult.unhandled();
  }

  SaraAdvisorFlow? _detectExplicitFlow(String query) {
    if (_pureDefinitionPrefix.hasMatch(query)) {
      return null;
    }
    if (_fireDiagnosticPattern.hasMatch(query)) {
      return SaraAdvisorFlow.fireEligibility;
    }
    if (_emergencyDiagnosticPattern.hasMatch(query)) {
      return SaraAdvisorFlow.emergencyFund;
    }
    if (_healthDiagnosticPattern.hasMatch(query)) {
      return SaraAdvisorFlow.financialHealth;
    }
    if (_affordabilityPattern.hasMatch(query)) {
      return SaraAdvisorFlow.affordability;
    }
    if (_taxDiagnosticPattern.hasMatch(query)) {
      return SaraAdvisorFlow.taxRegime;
    }
    if (_sipGapDiagnosticPattern.hasMatch(query) &&
        !RegExp(r'\b\d+\s*months?\b', caseSensitive: false).hasMatch(query)) {
      return SaraAdvisorFlow.sipGoalGap;
    }
    return null;
  }

  bool _looksLikeScenarioTweak(String query) {
    if (query.length > 90) return false;
    return _scenarioTweakPattern.hasMatch(query) ||
        SaraSlotParsers.extractIndianAmount(query) != null;
  }

  SaraAdvisorTurnResult _startOrRunFlow({
    required SaraAdvisorFlow flow,
    required String userQuery,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
    required Map<String, dynamic> seedParams,
  }) {
    final params = Map<String, dynamic>.from(seedParams);
    _extractInlineParams(flow: flow, query: userQuery, params: params);

    switch (flow) {
      case SaraAdvisorFlow.fireEligibility:
        return _runFireFlow(
          params: params,
          snapshot: snapshot,
          db: db,
          currencySymbol: currencySymbol,
          ownerUid: ownerUid,
          preferredName: preferredName,
        );
      case SaraAdvisorFlow.emergencyFund:
        return _runEmergencyFlow(
          params: params,
          snapshot: snapshot,
          db: db,
          currencySymbol: currencySymbol,
          ownerUid: ownerUid,
          preferredName: preferredName,
        );
      case SaraAdvisorFlow.financialHealth:
        return _runFinancialHealthFlow(
          snapshot: snapshot,
          db: db,
          currencySymbol: currencySymbol,
          ownerUid: ownerUid,
          preferredName: preferredName,
        );
      case SaraAdvisorFlow.affordability:
        return _runAffordabilityFlow(
          params: params,
          snapshot: snapshot,
          db: db,
          currencySymbol: currencySymbol,
          ownerUid: ownerUid,
          preferredName: preferredName,
        );
      case SaraAdvisorFlow.sipGoalGap:
        return _runSipGoalGapFlow(
          params: params,
          snapshot: snapshot,
          currencySymbol: currencySymbol,
          preferredName: preferredName,
        );
      case SaraAdvisorFlow.taxRegime:
        return _runTaxRegimeFlow(
          params: params,
          db: db,
          currencySymbol: currencySymbol,
          ownerUid: ownerUid,
          preferredName: preferredName,
        );
    }
  }

  SaraAdvisorTurnResult _continuePendingSlot({
    required SaraAdvisorSessionState state,
    required String userQuery,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final params = Map<String, dynamic>.from(state.params);
    final slot = state.pendingSlot!;
    final amount = SaraSlotParsers.extractIndianAmount(userQuery);
    final years = _extractYears(userQuery);

    if (slot == 'monthly_expenses') {
      if (amount == null || amount <= 0) {
        // User changed topic completely instead of answering the question.
        return const SaraAdvisorTurnResult.unhandled();
      }
      params['monthly_expenses'] = amount;
      _saveBaseline(db, _prefPrefixExpenses, ownerUid, amount);
    } else if (slot == 'purchase_price') {
      if (amount == null || amount <= 0) {
        return const SaraAdvisorTurnResult.unhandled();
      }
      params['purchase_price'] = amount;
    } else if (slot == 'target_corpus') {
      if (amount == null || amount <= 0) {
        return const SaraAdvisorTurnResult.unhandled();
      }
      params['target_corpus'] = amount;
    } else if (slot == 'years') {
      final parsedYears = years ?? amount?.round();
      if (parsedYears == null || parsedYears <= 0 || parsedYears > 60) {
        return const SaraAdvisorTurnResult.unhandled();
      }
      params['years'] = parsedYears;
    } else if (slot == 'annual_income') {
      if (amount == null || amount <= 0) {
        return const SaraAdvisorTurnResult.unhandled();
      }
      params['annual_income'] = amount;
      _saveBaseline(db, _prefPrefixIncome, ownerUid, amount);
    }

    return _startOrRunFlow(
      flow: state.flow,
      userQuery: userQuery,
      snapshot: snapshot,
      db: db,
      currencySymbol: currencySymbol,
      ownerUid: ownerUid,
      preferredName: preferredName,
      seedParams: params,
    );
  }

  SaraAdvisorTurnResult _applyScenarioTweak({
    required SaraAdvisorSessionState state,
    required String userQuery,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final params = Map<String, dynamic>.from(state.params);
    _extractInlineParams(flow: state.flow, query: userQuery, params: params);

    // If user typed a new monthly expense directly during FIRE/Emergency tweak.
    final lower = userQuery.toLowerCase();
    final amt = SaraSlotParsers.extractIndianAmount(userQuery);
    if (amt != null && amt > 0) {
      if ((state.flow == SaraAdvisorFlow.fireEligibility ||
              state.flow == SaraAdvisorFlow.emergencyFund) &&
          (lower.contains('expense') ||
              lower.contains('spend') ||
              lower.contains('/mo') ||
              lower.contains('month'))) {
        params['monthly_expenses'] = amt;
        _saveBaseline(db, _prefPrefixExpenses, ownerUid, amt);
      } else if (state.flow == SaraAdvisorFlow.taxRegime &&
          (lower.contains('deduction') || lower.contains('80c'))) {
        params['deductions'] = amt;
      } else if (state.flow == SaraAdvisorFlow.taxRegime &&
          (lower.contains('income') || lower.contains('salary'))) {
        params['annual_income'] = amt;
        _saveBaseline(db, _prefPrefixIncome, ownerUid, amt);
      } else if (state.flow == SaraAdvisorFlow.affordability) {
        params['purchase_price'] = amt;
      } else if (state.flow == SaraAdvisorFlow.sipGoalGap) {
        params['target_corpus'] = amt;
      }
    }

    return _startOrRunFlow(
      flow: state.flow,
      userQuery: userQuery,
      snapshot: snapshot,
      db: db,
      currencySymbol: currencySymbol,
      ownerUid: ownerUid,
      preferredName: preferredName,
      seedParams: params,
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 1: FIRE Eligibility
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runFireFlow({
    required Map<String, dynamic> params,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final ledger = _summarizeLedger(snapshot);
    final savedExpenses = _loadBaseline(db, _prefPrefixExpenses, ownerUid);
    final monthlyExpenses =
        (params['monthly_expenses'] as double?) ?? savedExpenses;
    final usedSavedBaseline =
        params['monthly_expenses'] == null && savedExpenses != null;

    if (monthlyExpenses == null || monthlyExpenses <= 0) {
      final greeting = _greet(preferredName);
      final ledgerLine = ledger.totalBalance > 0
          ? 'Right now I can see **${_fmt(currencySymbol, ledger.totalBalance)}** tracked across ${ledger.activeAccountCount} active ${ledger.activeAccountCount == 1 ? 'account' : 'accounts'}'
              '${ledger.activeGoalCount > 0 ? ' and ${ledger.activeGoalCount} active ${ledger.activeGoalCount == 1 ? 'goal' : 'goals'}' : ''}.'
          : 'I checked your GoalX accounts and do not see a saved corpus recorded yet (we can still run your FIRE check from $currencySymbol${0}).';
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            '${greeting}I can check your FIRE eligibility right now. $ledgerLine\n\n'
            'To calculate your exact FIRE target, readiness %, and monthly SIP gap, what are your typical monthly expenses (essentials + lifestyle)?',
        clarificationQuestion: const ClarificationQuestion(
          prompt: 'What are your typical monthly expenses (essentials + lifestyle)?',
          inputType: ClarificationInputType.money,
          field: 'monthly_expenses',
          options: [
            ClarificationOption(id: 'exp_40k', label: '40,000 / mo', value: '40000'),
            ClarificationOption(id: 'exp_60k', label: '60,000 / mo', value: '60000'),
            ClarificationOption(id: 'exp_1l', label: '1,00,000 / mo', value: '100000'),
          ],
        ),
        suggestions: const ['40,000', '60,000', '1,00,000'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.fireEligibility,
          params: params,
          pendingSlot: 'monthly_expenses',
        ),
      );
    }

    if (params['monthly_expenses'] != null) {
      _saveBaseline(db, _prefPrefixExpenses, ownerUid, monthlyExpenses);
    }

    final mode = (params['fire_mode'] as FireMode?) ?? FireMode.regular;
    final years = (params['years'] as int?) ?? 15;
    final multiplierOverride = params['fire_multiplier'] as double?;
    final swrPercent = multiplierOverride != null
        ? (100.0 / multiplierOverride)
        : (mode == FireMode.regular ? 3.33 : null); // 30x India conservative default
    final returnPercent = (params['return_percent'] as double?) ?? 11.0;

    final annualExpenses = monthlyExpenses * 12.0;
    final result = SaraFinanceCalculators.calculateFireCorpus(
      currentAnnualExpenses: annualExpenses,
      yearsToRetirement: years,
      currentInvestedCorpus: ledger.totalBalance,
      expectedAnnualReturnPercent: returnPercent,
      annualInflationPercent: 6.0,
      mode: mode,
      safeWithdrawalRatePercent: swrPercent,
    );

    final todayTarget = result.effectiveAnnualExpensesToday * result.corpusMultiplier;
    final readinessPct = todayTarget > 0
        ? ((ledger.totalBalance / todayTarget) * 100.0).clamp(0.0, 999.0)
        : 0.0;
    final isFireNow = ledger.totalBalance >= todayTarget;
    final modeLabel = switch (mode) {
      FireMode.lean => 'Lean FIRE',
      FireMode.regular => 'Standard India FIRE',
      FireMode.fat => 'Fat FIRE',
      FireMode.coast => 'Coast FIRE',
    };

    final verdict = isFireNow
        ? 'You have already crossed your **$modeLabel** number today (${readinessPct.toStringAsFixed(1)}% funded)!'
        : result.isCoastFireReached
            ? 'You are **${readinessPct.toStringAsFixed(1)}%** toward immediate $modeLabel — and you have already hit **Coast FIRE** for a $years-year horizon.'
            : 'You are **${readinessPct.toStringAsFixed(1)}%** of the way to immediate $modeLabel today.';

    final buf = StringBuffer();
    buf.writeln('${_greet(preferredName)}$verdict');
    buf.writeln();
    buf.writeln(
      '- **Your GoalX tracked corpus:** ${_fmt(currencySymbol, ledger.totalBalance)} '
      '(${ledger.activeAccountCount} active ${ledger.activeAccountCount == 1 ? 'account' : 'accounts'})',
    );
    buf.writeln(
      '- **Monthly expenses used:** ${_fmt(currencySymbol, monthlyExpenses)}/month'
      '${usedSavedBaseline ? ' (saved on-device — say "try 80k expenses" to change)' : ''}',
    );
    buf.writeln(
      '- **$modeLabel target (${result.corpusMultiplier.toStringAsFixed(0)}x / ${result.safeWithdrawalRatePercent.toStringAsFixed(2)}% SWR):** '
      '${_fmt(currencySymbol, todayTarget)} in today\'s money '
      '(${_fmt(currencySymbol, result.targetFireCorpus)} inflation-adjusted in $years yrs at 6% inflation)',
    );
    if (!isFireNow) {
      buf.writeln(
        '- **Monthly SIP needed over $years yrs (at ${returnPercent.toStringAsFixed(0)}% illustrative return):** '
        '${_fmt(currencySymbol, result.requiredMonthlySip)}/month '
        '(Coast FIRE number today: ${_fmt(currencySymbol, result.coastFireNumberToday)})',
      );
    }
    buf.writeln();
    buf.writeln(
      'Would you like me to create a FIRE Retirement goal for this target, test **Lean FIRE (25x)** or a **10-year horizon**, or generate your visual financial plan?',
    );

    final updatedParams = Map<String, dynamic>.from(params)
      ..['monthly_expenses'] = monthlyExpenses
      ..['fire_mode'] = mode
      ..['years'] = years
      ..['return_percent'] = returnPercent;

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: [
        'Create a FIRE goal',
        mode == FireMode.lean ? 'Try Standard India FIRE (30x)' : 'Try Lean FIRE (25x)',
        years == 10 ? 'Try 15-year horizon' : 'Try 10-year horizon',
      ],
      nextState: SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.fireEligibility,
        params: updatedParams,
        completed: true,
        suggestedGoalTitle: 'FIRE Retirement Corpus',
        suggestedGoalTarget: todayTarget,
        suggestedMonthlyAmount:
            result.requiredMonthlySip > 0 ? result.requiredMonthlySip : null,
        suggestedYears: years,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 2: Emergency Fund Check
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runEmergencyFlow({
    required Map<String, dynamic> params,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final ledger = _summarizeLedger(snapshot);
    final savedExpenses = _loadBaseline(db, _prefPrefixExpenses, ownerUid);
    final monthlyExpenses =
        (params['monthly_expenses'] as double?) ?? savedExpenses;
    final usedSavedBaseline =
        params['monthly_expenses'] == null && savedExpenses != null;

    if (monthlyExpenses == null || monthlyExpenses <= 0) {
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            '${_greet(preferredName)}I see **${_fmt(currencySymbol, ledger.liquidBalance)}** in your liquid GoalX accounts right now.\n\n'
            'To check whether your emergency fund is sufficient, how much do your essential monthly expenses run?',
        clarificationQuestion: const ClarificationQuestion(
          prompt: 'What are your essential monthly expenses (rent, groceries, bills, EMIs)?',
          inputType: ClarificationInputType.money,
          field: 'monthly_expenses',
          options: [
            ClarificationOption(id: 'em_30k', label: '30,000 / mo', value: '30000'),
            ClarificationOption(id: 'em_50k', label: '50,000 / mo', value: '50000'),
            ClarificationOption(id: 'em_80k', label: '80,000 / mo', value: '80000'),
          ],
        ),
        suggestions: const ['30,000', '50,000', '80,000'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.emergencyFund,
          params: params,
          pendingSlot: 'monthly_expenses',
        ),
      );
    }

    if (params['monthly_expenses'] != null) {
      _saveBaseline(db, _prefPrefixExpenses, ownerUid, monthlyExpenses);
    }

    final bufferMonths = (params['buffer_months'] as int?) ?? 6;
    final res = SaraFinanceCalculators.calculateEmergencyFund(
      monthlyEssentialExpenses: monthlyExpenses,
      targetMonths: bufferMonths,
      currentLiquidSavings: ledger.liquidBalance,
    );

    final statusLine = res.gap <= 0
        ? 'Your emergency fund is **fully funded** for $bufferMonths months (${res.monthsCovered.toStringAsFixed(1)} months covered).'
        : 'You currently cover **${res.monthsCovered.toStringAsFixed(1)} months** of essential expenses — about **${_fmt(currencySymbol, res.gap)}** short of a $bufferMonths-month safety buffer.';

    final monthlyPlan = res.gap > 0 ? (res.gap / 6.0) : 0.0;
    final buf = StringBuffer();
    buf.writeln('${_greet(preferredName)}$statusLine');
    buf.writeln();
    buf.writeln(
      '- **Liquid GoalX savings:** ${_fmt(currencySymbol, res.currentLiquidSavings)}',
    );
    buf.writeln(
      '- **Essential expenses used:** ${_fmt(currencySymbol, monthlyExpenses)}/month'
      '${usedSavedBaseline ? ' (saved on-device — say "try 50k expenses" to adjust)' : ''}',
    );
    buf.writeln(
      '- **$bufferMonths-month target:** ${_fmt(currencySymbol, res.targetCorpus)} '
      '(12-month conservative target: ${_fmt(currencySymbol, monthlyExpenses * 12)})',
    );
    if (res.gap > 0) {
      buf.writeln(
        '- **6-month catch-up pace:** Saving **${_fmt(currencySymbol, monthlyPlan)}/month** in a high-liquidity savings account, sweep FD, or liquid fund closes the gap in 6 months.',
      );
    }
    buf.writeln();
    buf.writeln(
      res.gap > 0
          ? 'Want me to set up an Emergency Fund goal to close this gap, or test a 12-month buffer?'
          : 'Want to test a 12-month buffer, or check your FIRE eligibility next?',
    );

    final updatedParams = Map<String, dynamic>.from(params)
      ..['monthly_expenses'] = monthlyExpenses
      ..['buffer_months'] = bufferMonths;

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: [
        if (res.gap > 0) 'Create an Emergency Fund goal',
        bufferMonths == 12 ? 'Try 6-month buffer' : 'Try 12-month buffer',
        'Check my FIRE eligibility',
      ],
      nextState: SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.emergencyFund,
        params: updatedParams,
        completed: true,
        suggestedGoalTitle: 'Emergency Fund ($bufferMonths Months)',
        suggestedGoalTarget: res.targetCorpus,
        suggestedMonthlyAmount: monthlyPlan > 0 ? monthlyPlan : null,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 3: Financial Health & Goal Pace
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runFinancialHealthFlow({
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final ledger = _summarizeLedger(snapshot);
    final savedExpenses = _loadBaseline(db, _prefPrefixExpenses, ownerUid);
    final goalPct = ledger.totalGoalTarget > 0
        ? ((ledger.totalGoalSaved / ledger.totalGoalTarget) * 100.0)
            .clamp(0.0, 999.0)
        : 0.0;

    final buf = StringBuffer();
    buf.writeln(
      '${_greet(preferredName)}Here is a live snapshot of your financial health from your on-device GoalX ledger:',
    );
    buf.writeln();
    buf.writeln(
      '- **Total tracked balances:** ${_fmt(currencySymbol, ledger.totalBalance)} across ${ledger.activeAccountCount} active ${ledger.activeAccountCount == 1 ? 'account' : 'accounts'}',
    );
    if (ledger.activeGoalCount > 0) {
      buf.writeln(
        '- **Active goals (${ledger.activeGoalCount}):** ${_fmt(currencySymbol, ledger.totalGoalSaved)} saved out of ${_fmt(currencySymbol, ledger.totalGoalTarget)} (${goalPct.toStringAsFixed(1)}% funded)',
      );
    } else {
      buf.writeln(
        '- **Active goals:** None set up yet — creating an Emergency Fund or primary savings goal gives your cash a clear job.',
      );
    }
    if (savedExpenses != null && savedExpenses > 0) {
      final months = ledger.liquidBalance / savedExpenses;
      buf.writeln(
        '- **Emergency runway (at ${_fmt(currencySymbol, savedExpenses)}/mo):** ${months.toStringAsFixed(1)} months covered',
      );
    } else {
      buf.writeln(
        '- **Emergency runway:** Share your monthly expenses anytime and I will calculate your exact safety buffer and FIRE readiness.',
      );
    }
    if (ledger.recent30DayDeposits > 0 || ledger.recent30DayWithdrawals > 0) {
      final net30 = ledger.recent30DayDeposits - ledger.recent30DayWithdrawals;
      buf.writeln(
        '- **Last 30 days cashflow:** +${_fmt(currencySymbol, ledger.recent30DayDeposits)} in / -${_fmt(currencySymbol, ledger.recent30DayWithdrawals)} out (net ${net30 >= 0 ? '+' : '-'}${_fmt(currencySymbol, net30.abs())})',
      );
    }
    buf.writeln();
    buf.writeln(
      'Which area would you like to drill into next — your **FIRE eligibility**, **emergency fund buffer**, or a **visual financial plan**?',
    );

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: const [
        'Check my FIRE eligibility',
        'Is my emergency fund enough?',
        'Generate my visual financial plan',
      ],
      nextState: const SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.financialHealth,
        params: <String, dynamic>{},
        completed: true,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 4: Big Purchase / Affordability Check
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runAffordabilityFlow({
    required Map<String, dynamic> params,
    required SaraFinanceSnapshot snapshot,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final ledger = _summarizeLedger(snapshot);
    final item = (params['purchase_item'] as String?) ?? 'this purchase';
    final price = params['purchase_price'] as double?;

    if (price == null || price <= 0) {
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            '${_greet(preferredName)}I can run an affordability check for **$item** against your **${_fmt(currencySymbol, ledger.liquidBalance)}** in liquid GoalX savings.\n\n'
            'Roughly how much does $item cost?',
        clarificationQuestion: ClarificationQuestion(
          prompt: 'What is the approximate cost of $item?',
          inputType: ClarificationInputType.money,
          field: 'purchase_price',
          options: const [
            ClarificationOption(id: 'p_50k', label: '50,000', value: '50000'),
            ClarificationOption(id: 'p_2l', label: '2,00,000', value: '200000'),
            ClarificationOption(id: 'p_10l', label: '10,00,000', value: '1000000'),
          ],
        ),
        suggestions: const ['50,000', '2,00,000', '10,00,000'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.affordability,
          params: params,
          pendingSlot: 'purchase_price',
        ),
      );
    }

    final savedExpenses = _loadBaseline(db, _prefPrefixExpenses, ownerUid);
    final protectedBuffer = savedExpenses != null ? savedExpenses * 6.0 : 0.0;
    final freeCash = math.max(0.0, ledger.liquidBalance - protectedBuffer);
    final canBuyCashComfortably = freeCash >= price;
    final remainingAfterCash = ledger.liquidBalance - price;
    final monthly12 = math.max(0.0, price - freeCash) / 12.0;

    final verdict = canBuyCashComfortably
        ? 'You can comfortably afford **$item** (${_fmt(currencySymbol, price)}) in cash while keeping your safety buffer intact.'
        : ledger.liquidBalance >= price
            ? 'You have enough cash for **$item** (${_fmt(currencySymbol, price)}), but paying outright would leave only **${_fmt(currencySymbol, remainingAfterCash)}** behind — dipping into your emergency buffer.'
            : 'Paying cash for **$item** (${_fmt(currencySymbol, price)}) is currently **${_fmt(currencySymbol, price - ledger.liquidBalance)}** above your liquid GoalX savings.';

    final buf = StringBuffer();
    buf.writeln('${_greet(preferredName)}$verdict');
    buf.writeln();
    buf.writeln(
      '- **Liquid GoalX savings:** ${_fmt(currencySymbol, ledger.liquidBalance)}',
    );
    if (protectedBuffer > 0) {
      buf.writeln(
        '- **Protected 6-month emergency buffer:** ${_fmt(currencySymbol, protectedBuffer)} (spendable surplus: ${_fmt(currencySymbol, freeCash)})',
      );
    }
    if (!canBuyCashComfortably) {
      buf.writeln(
        '- **12-month debt-free saving plan:** Setting aside **${_fmt(currencySymbol, monthly12)}/month** lets you fund it without touching your emergency buffer or paying high EMI interest.',
      );
    }
    buf.writeln();
    buf.writeln(
      'Would you like me to create a dedicated saving goal for **$item**, or test a different budget amount?',
    );

    final updatedParams = Map<String, dynamic>.from(params)
      ..['purchase_item'] = item
      ..['purchase_price'] = price;

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: [
        'Create a saving goal for $item',
        'Is my emergency fund enough?',
        'Check my financial health',
      ],
      nextState: SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.affordability,
        params: updatedParams,
        completed: true,
        suggestedGoalTitle: 'Buy ${_titleCase(item)}',
        suggestedGoalTarget: price,
        suggestedMonthlyAmount: monthly12 > 0 ? monthly12 : null,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 5: SIP / Retirement Target Gap
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runSipGoalGapFlow({
    required Map<String, dynamic> params,
    required SaraFinanceSnapshot snapshot,
    required String currencySymbol,
    required String? preferredName,
  }) {
    final ledger = _summarizeLedger(snapshot);
    final target = params['target_corpus'] as double?;
    final years = params['years'] as int?;

    if (target == null || target <= 0) {
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            '${_greet(preferredName)}I can calculate the exact monthly SIP you need (starting from your **${_fmt(currencySymbol, ledger.totalBalance)}** tracked in GoalX).\n\n'
            'What target amount are you aiming to reach?',
        clarificationQuestion: const ClarificationQuestion(
          prompt: 'What target corpus are you aiming for?',
          inputType: ClarificationInputType.money,
          field: 'target_corpus',
          options: [
            ClarificationOption(id: 't_10l', label: '10,00,000', value: '1000000'),
            ClarificationOption(id: 't_50l', label: '50,00,000', value: '5000000'),
            ClarificationOption(id: 't_1cr', label: '1,00,00,000', value: '10000000'),
          ],
        ),
        suggestions: const ['10,00,000', '50,00,000', '1,00,00,000'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.sipGoalGap,
          params: params,
          pendingSlot: 'target_corpus',
        ),
      );
    }

    if (years == null || years <= 0) {
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            'Got it — target corpus of **${_fmt(currencySymbol, target)}**. Over how many years do you want to reach it?',
        clarificationQuestion: const ClarificationQuestion(
          prompt: 'How many years is your timeline?',
          inputType: ClarificationInputType.number,
          field: 'years',
          options: [
            ClarificationOption(id: 'y_5', label: '5 years', value: '5 years'),
            ClarificationOption(id: 'y_10', label: '10 years', value: '10 years'),
            ClarificationOption(id: 'y_15', label: '15 years', value: '15 years'),
          ],
        ),
        suggestions: const ['5 years', '10 years', '15 years'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.sipGoalGap,
          params: params,
          pendingSlot: 'years',
        ),
      );
    }

    final returnPercent = (params['return_percent'] as double?) ?? 12.0;
    final gap = SaraFinanceCalculators.calculateGoalGap(
      targetAmount: target,
      currentSaved: ledger.totalBalance,
      monthsRemaining: years * 12,
      annualInflationPercent: 0.0,
      expectedAnnualReturnPercent: 0.0,
    );
    final sipGap = SaraFinanceCalculators.calculateGoalGap(
      targetAmount: target,
      currentSaved: ledger.totalBalance,
      monthsRemaining: years * 12,
      annualInflationPercent: 0.0,
      expectedAnnualReturnPercent: returnPercent,
    );
    final sipNeeded = sipGap.requiredMonthlySaving;

    final buf = StringBuffer();
    buf.writeln(
      '${_greet(preferredName)}To reach **${_fmt(currencySymbol, target)}** in **$years years** starting from your **${_fmt(currencySymbol, ledger.totalBalance)}** in GoalX:',
    );
    buf.writeln();
    if (sipNeeded <= 0) {
      buf.writeln(
        '- Your existing tracked balance projected at ${returnPercent.toStringAsFixed(0)}% CAGR already covers this target.',
      );
    } else {
      buf.writeln(
        '- **Estimated monthly SIP (at ${returnPercent.toStringAsFixed(0)}% illustrative return):** **${_fmt(currencySymbol, sipNeeded)}/month**',
      );
      buf.writeln(
        '- **Pure zero-return saving pace:** ${_fmt(currencySymbol, gap.requiredMonthlySaving)}/month',
      );
    }
    buf.writeln(
      '- **Tip:** Adding a 10% annual step-up lets you start roughly 25–30% lower in Year 1 and still hit the same corpus.',
    );
    buf.writeln();
    buf.writeln(
      'Would you like me to set up a recurring SIP goal for this, or test a different timeline or return rate?',
    );

    final updatedParams = Map<String, dynamic>.from(params)
      ..['target_corpus'] = target
      ..['years'] = years
      ..['return_percent'] = returnPercent;

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: [
        'Create a SIP goal',
        returnPercent == 10.0 ? 'Try 12% return' : 'Try 10% return',
        years == 10 ? 'Try 15 years' : 'Try 10 years',
      ],
      nextState: SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.sipGoalGap,
        params: updatedParams,
        completed: true,
        suggestedGoalTitle: 'Wealth Target (${years}Y)',
        suggestedGoalTarget: target,
        suggestedMonthlyAmount: sipNeeded > 0 ? sipNeeded : null,
        suggestedYears: years,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Flow 6: Tax Regime Comparison
  // ---------------------------------------------------------------------------
  SaraAdvisorTurnResult _runTaxRegimeFlow({
    required Map<String, dynamic> params,
    required SaraKbDatabase db,
    required String currencySymbol,
    required String? ownerUid,
    required String? preferredName,
  }) {
    final savedIncome = _loadBaseline(db, _prefPrefixIncome, ownerUid);
    final annualIncome = (params['annual_income'] as double?) ?? savedIncome;
    final deductions = (params['deductions'] as double?) ?? 150000.0;

    if (annualIncome == null || annualIncome <= 0) {
      return SaraAdvisorTurnResult(
        handled: true,
        message:
            '${_greet(preferredName)}I can compare the **Old vs. New Tax Regime** (FY 2026-27 illustrative slabs) for your numbers.\n\n'
            'What is your approximate annual gross income?',
        clarificationQuestion: const ClarificationQuestion(
          prompt: 'What is your approximate annual gross income?',
          inputType: ClarificationInputType.money,
          field: 'annual_income',
          options: [
            ClarificationOption(id: 'inc_10l', label: '10,00,000 / yr', value: '1000000'),
            ClarificationOption(id: 'inc_15l', label: '15,00,000 / yr', value: '1500000'),
            ClarificationOption(id: 'inc_24l', label: '24,00,000 / yr', value: '2400000'),
          ],
        ),
        suggestions: const ['10,00,000', '15,00,000', '24,00,000'],
        nextState: SaraAdvisorSessionState(
          flow: SaraAdvisorFlow.taxRegime,
          params: params,
          pendingSlot: 'annual_income',
        ),
      );
    }

    if (params['annual_income'] != null) {
      _saveBaseline(db, _prefPrefixIncome, ownerUid, annualIncome);
    }

    final res = SaraFinanceCalculators.calculateTaxRegimeIllustrative(
      grossAnnualIncome: annualIncome,
      deductions80C: deductions.clamp(0.0, 150000.0),
      otherOldRegimeDeductions: math.max(0.0, deductions - 150000.0),
      financialYear: 'FY 2026-27',
    );

    final buf = StringBuffer();
    buf.writeln(
      '${_greet(preferredName)}At **${_fmt(currencySymbol, annualIncome)}/year** with **${_fmt(currencySymbol, deductions)}** in Old-Regime deductions, the **${res.lowerTaxRegime}** looks better by about **${_fmt(currencySymbol, res.estimatedDifference)}**.',
    );
    buf.writeln();
    buf.writeln(
      '- **New Tax Regime (${res.financialYear}):** ~${_fmt(currencySymbol, res.newRegimeTax)} estimated tax',
    );
    buf.writeln(
      '- **Old Tax Regime (${res.financialYear}):** ~${_fmt(currencySymbol, res.oldRegimeTax)} estimated tax',
    );
    buf.writeln();
    buf.writeln('_${res.disclaimer}_');
    buf.writeln();
    buf.writeln(
      'Want to re-run this with higher deductions (like HRA + 80D + NPS), or check how much tax-saving SIP you need?',
    );

    final updatedParams = Map<String, dynamic>.from(params)
      ..['annual_income'] = annualIncome
      ..['deductions'] = deductions;

    return SaraAdvisorTurnResult(
      handled: true,
      message: buf.toString().trim(),
      suggestions: const [
        'Try with 3.5L deductions',
        'Try with 5L deductions',
        'Compare PPF vs ELSS',
      ],
      nextState: SaraAdvisorSessionState(
        flow: SaraAdvisorFlow.taxRegime,
        params: updatedParams,
        completed: true,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------
  void _extractInlineParams({
    required SaraAdvisorFlow flow,
    required String query,
    required Map<String, dynamic> params,
  }) {
    final lower = query.toLowerCase();
    final years = _extractYears(query);
    if (years != null) params['years'] = years;

    final pctMatch = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(query);
    if (pctMatch != null) {
      final pct = double.tryParse(pctMatch.group(1)!);
      if (pct != null && pct >= 3 && pct <= 25) {
        params['return_percent'] = pct;
      }
    }

    if (flow == SaraAdvisorFlow.fireEligibility) {
      if (lower.contains('lean')) {
        params['fire_mode'] = FireMode.lean;
        params.remove('fire_multiplier');
      } else if (lower.contains('fat')) {
        params['fire_mode'] = FireMode.fat;
        params.remove('fire_multiplier');
      } else if (lower.contains('coast')) {
        params['fire_mode'] = FireMode.coast;
        params.remove('fire_multiplier');
      } else if (lower.contains('regular') || lower.contains('standard')) {
        params['fire_mode'] = FireMode.regular;
      }
      final multMatch = RegExp(r'\b(25|28|30|33|35|40)\s*x\b', caseSensitive: false)
          .firstMatch(query);
      if (multMatch != null) {
        params['fire_multiplier'] = double.parse(multMatch.group(1)!);
      }
      final amt = SaraSlotParsers.extractIndianAmount(query);
      if (amt != null &&
          amt >= 5000 &&
          amt <= 2000000 &&
          (lower.contains('expense') ||
              lower.contains('spend') ||
              lower.contains('month'))) {
        params['monthly_expenses'] = amt;
      }
    } else if (flow == SaraAdvisorFlow.emergencyFund) {
      final mMatch = RegExp(r'\b(3|6|9|12)\s*[- ]?months?\b', caseSensitive: false)
          .firstMatch(query);
      if (mMatch != null) {
        params['buffer_months'] = int.parse(mMatch.group(1)!);
      }
      final amt = SaraSlotParsers.extractIndianAmount(query);
      if (amt != null && amt >= 5000 && amt <= 2000000) {
        params['monthly_expenses'] = amt;
      }
    } else if (flow == SaraAdvisorFlow.affordability) {
      final itemMatch = RegExp(
        r'\b(?:afford|buy)\s+(?:a|an|the|this)?\s*([a-z][a-z\s]{1,28}?)(?:\s+(?:worth|for|of|at|costing)\b|\?|$)',
        caseSensitive: false,
      ).firstMatch(query);
      if (itemMatch != null) {
        final candidate = itemMatch.group(1)!.trim();
        if (candidate.isNotEmpty && candidate != 'it') {
          params['purchase_item'] = candidate;
        }
      }
      final amt = SaraSlotParsers.extractIndianAmount(query);
      if (amt != null && amt > 0) {
        params['purchase_price'] = amt;
      }
    } else if (flow == SaraAdvisorFlow.sipGoalGap) {
      final amt = SaraSlotParsers.extractIndianAmount(query);
      if (amt != null && amt >= 10000) {
        params['target_corpus'] = amt;
      }
    } else if (flow == SaraAdvisorFlow.taxRegime) {
      final amt = SaraSlotParsers.extractIndianAmount(query);
      if (amt != null && amt >= 100000) {
        if (lower.contains('deduction') || lower.contains('80c')) {
          params['deductions'] = amt;
        } else {
          params['annual_income'] = amt;
        }
      }
    }
  }

  int? _extractYears(String text) {
    final m = RegExp(r'\b(\d{1,2})\s*[-]?\s*(?:years?|yrs?|y)\b',
            caseSensitive: false)
        .firstMatch(text);
    if (m == null) return null;
    final parsed = int.tryParse(m.group(1)!);
    if (parsed == null || parsed <= 0 || parsed > 60) return null;
    return parsed;
  }

  double? _loadBaseline(SaraKbDatabase db, String prefix, String? ownerUid) {
    final key = '$prefix${(ownerUid ?? 'local').trim()}';
    final raw = db.getSyncPref(key);
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = double.tryParse(raw.trim());
    return (parsed != null && parsed.isFinite && parsed > 0) ? parsed : null;
  }

  void _saveBaseline(
    SaraKbDatabase db,
    String prefix,
    String? ownerUid,
    double value,
  ) {
    if (!value.isFinite || value <= 0) return;
    final key = '$prefix${(ownerUid ?? 'local').trim()}';
    db.setSyncPref(key, value.toStringAsFixed(2));
  }

  ({
    double totalBalance,
    double liquidBalance,
    int activeAccountCount,
    int activeGoalCount,
    double totalGoalSaved,
    double totalGoalTarget,
    double recent30DayDeposits,
    double recent30DayWithdrawals,
  }) _summarizeLedger(SaraFinanceSnapshot snapshot) {
    final activeAccounts = snapshot.accounts
        .where((a) => a.deletedAt == null && !a.archived)
        .toList(growable: false);
    final activeGoals = snapshot.goals
        .where((g) => g.deletedAt == null && !g.archived && !g.completed)
        .toList(growable: false);
    final activeTx = snapshot.transactions
        .where((t) => t.deletedAt == null)
        .toList(growable: false);

    // Sum per-account currentBalance across active accounts.
    var totalBalance = 0.0;
    var liquidBalance = 0.0;
    for (final acct in activeAccounts) {
      final clamped = math.max(0.0, acct.currentBalance);
      totalBalance += clamped;
      final typeLower = acct.accountType.toLowerCase();
      if (!typeLower.contains('loan') && !typeLower.contains('credit')) {
        liquidBalance += clamped;
      }
    }

    var totalGoalSaved = 0.0;
    var totalGoalTarget = 0.0;
    for (final g in activeGoals) {
      var saved = 0.0;
      for (final tx in activeTx) {
        if (tx.goalUuid == g.uuid) {
          if (tx.type == 'deposit') {
            saved += tx.amount;
          } else if (tx.type == 'withdrawal') {
            saved -= tx.amount;
          }
        }
      }
      totalGoalSaved += math.max(0.0, saved);
      final target = g.isRecurring
          ? (g.overallTargetAmount ?? g.effectiveCycleTarget)
          : g.targetAmount;
      totalGoalTarget += math.max(0.0, target);
    }

    // Fallback when user tracks savings only in goals without accounts.
    if (totalBalance == 0.0 && totalGoalSaved > 0.0) {
      totalBalance = totalGoalSaved;
      liquidBalance = totalGoalSaved;
    }

    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    var recentIn = 0.0;
    var recentOut = 0.0;
    for (final tx in activeTx) {
      final dt = tx.date;
      if (dt.isAfter(cutoff)) {
        if (tx.type == 'deposit') {
          recentIn += tx.amount;
        } else if (tx.type == 'withdrawal') {
          recentOut += tx.amount;
        }
      }
    }

    return (
      totalBalance: totalBalance,
      liquidBalance: liquidBalance,
      activeAccountCount: activeAccounts.length,
      activeGoalCount: activeGoals.length,
      totalGoalSaved: totalGoalSaved,
      totalGoalTarget: totalGoalTarget,
      recent30DayDeposits: recentIn,
      recent30DayWithdrawals: recentOut,
    );
  }

  static String _greet(String? preferredName) {
    final clean = preferredName?.trim();
    if (clean == null || clean.isEmpty) return '';
    return '$clean, ';
  }

  static String _titleCase(String value) {
    final parts = value.trim().split(RegExp(r'\s+'));
    return parts
        .where((p) => p.isNotEmpty)
        .map((p) => p[0].toUpperCase() + p.substring(1).toLowerCase())
        .join(' ');
  }

  static String _fmt(String symbol, double amount) {
    final abs = amount.abs();
    if (symbol == '₹' && abs >= 10000000) {
      return '$symbol${(amount / 10000000).toStringAsFixed(2)} Cr';
    }
    if (symbol == '₹' && abs >= 100000) {
      return '$symbol${(amount / 100000).toStringAsFixed(2)} L';
    }
    final rounded = amount.round().toString();
    final formatted = rounded.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]},',
    );
    return '$symbol$formatted';
  }
}
