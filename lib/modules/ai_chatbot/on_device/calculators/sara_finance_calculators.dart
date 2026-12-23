import 'dart:math' as math;

/// Yearly row produced by [SaraFinanceCalculators.calculateSipStepUp].
class SipYearBreakdown {
  const SipYearBreakdown({
    required this.year,
    required this.monthlyContribution,
    required this.cumulativeInvested,
    required this.cumulativeCorpus,
  });

  final int year;
  final double monthlyContribution;
  final double cumulativeInvested;
  final double cumulativeCorpus;
}

/// Output of [SaraFinanceCalculators.calculateSipStepUp].
class SipCalculationResult {
  const SipCalculationResult({
    required this.totalInvested,
    required this.estimatedCorpus,
    required this.estimatedGain,
    required this.yearlyBreakdown,
  });

  final double totalInvested;
  final double estimatedCorpus;
  final double estimatedGain;
  final List<SipYearBreakdown> yearlyBreakdown;
}

/// Output of [SaraFinanceCalculators.calculateGoalGap].
class GoalGapResult {
  const GoalGapResult({
    required this.inflationAdjustedTarget,
    required this.remainingGap,
    required this.requiredMonthlySaving,
  });

  final double inflationAdjustedTarget;
  final double remainingGap;
  final double requiredMonthlySaving;
}

/// Output of [SaraFinanceCalculators.calculateEmergencyFund].
class EmergencyFundResult {
  const EmergencyFundResult({
    required this.targetCorpus,
    required this.currentLiquidSavings,
    required this.gap,
    required this.monthsCovered,
  });

  final double targetCorpus;
  final double currentLiquidSavings;
  final double gap;
  final double monthsCovered;
}

/// Output of [SaraFinanceCalculators.calculateFdRd].
class FdRdResult {
  const FdRdResult({
    required this.totalDeposited,
    required this.maturityAmount,
    required this.interestEarned,
  });

  final double totalDeposited;
  final double maturityAmount;
  final double interestEarned;
}

/// Output of [SaraFinanceCalculators.calculateEmiPrepayment].
class EmiPrepaymentResult {
  const EmiPrepaymentResult({
    required this.monthlyEmi,
    required this.baseTotalInterest,
    required this.revisedTotalInterest,
    required this.interestSaved,
    required this.monthsSaved,
  });

  final double monthlyEmi;
  final double baseTotalInterest;
  final double revisedTotalInterest;
  final double interestSaved;
  final int monthsSaved;
}

/// Output of [SaraFinanceCalculators.calculateTaxRegimeIllustrative].
class TaxRegimeComparisonResult {
  const TaxRegimeComparisonResult({
    required this.financialYear,
    required this.newRegimeTaxableIncome,
    required this.newRegimeTax,
    required this.oldRegimeTaxableIncome,
    required this.oldRegimeTax,
    required this.lowerTaxRegime,
    required this.estimatedDifference,
    required this.disclaimer,
  });

  final String financialYear;
  final double newRegimeTaxableIncome;
  final double newRegimeTax;
  final double oldRegimeTaxableIncome;
  final double oldRegimeTax;
  final String lowerTaxRegime;
  final double estimatedDifference;
  final String disclaimer;
}

/// Supported Financial Independence, Retire Early (FIRE) planning variants.
enum FireMode {
  lean,
  regular,
  fat,
  coast,
}

/// Output of [SaraFinanceCalculators.calculateFireCorpus].
class FireCalculationResult {
  const FireCalculationResult({
    required this.mode,
    required this.safeWithdrawalRatePercent,
    required this.corpusMultiplier,
    required this.effectiveAnnualExpensesToday,
    required this.annualExpensesAtRetirement,
    required this.targetFireCorpus,
    required this.projectedCurrentCorpus,
    required this.remainingCorpusGap,
    required this.requiredMonthlySip,
    required this.coastFireNumberToday,
    required this.isCoastFireReached,
  });

  final FireMode mode;
  final double safeWithdrawalRatePercent;
  final double corpusMultiplier;
  final double effectiveAnnualExpensesToday;
  final double annualExpensesAtRetirement;
  final double targetFireCorpus;
  final double projectedCurrentCorpus;
  final double remainingCorpusGap;
  final double requiredMonthlySip;
  final double coastFireNumberToday;
  final bool isCoastFireReached;
}

/// Deterministic, finite-checked financial calculators for GoalX on-device Sara.
class SaraFinanceCalculators {
  const SaraFinanceCalculators._();

  /// Computes monthly-compounded SIP growth with optional annual percentage step-up.
  static SipCalculationResult calculateSipStepUp({
    required double monthlySip,
    required double annualReturnPercent,
    required int years,
    double annualStepUpPercent = 0,
  }) {
    _requirePositiveFinite(monthlySip, 'monthlySip');
    _requireNonNegativeFinite(annualReturnPercent, 'annualReturnPercent');
    _requireNonNegativeFinite(annualStepUpPercent, 'annualStepUpPercent');
    if (years <= 0 || years > 100) {
      throw ArgumentError.value(years, 'years', 'Must be between 1 and 100.');
    }

    final monthlyRate = annualReturnPercent / 100.0 / 12.0;
    final stepFactor = 1.0 + annualStepUpPercent / 100.0;

    var currentMonthly = monthlySip;
    var invested = 0.0;
    var corpus = 0.0;
    final breakdown = <SipYearBreakdown>[];

    for (var year = 1; year <= years; year++) {
      for (var month = 0; month < 12; month++) {
        invested += currentMonthly;
        corpus = (corpus + currentMonthly) * (1.0 + monthlyRate);
      }
      breakdown.add(SipYearBreakdown(
        year: year,
        monthlyContribution: _round2(currentMonthly),
        cumulativeInvested: _round2(invested),
        cumulativeCorpus: _round2(corpus),
      ));
      currentMonthly *= stepFactor;
    }

    final roundedInvested = _round2(invested);
    final roundedCorpus = _round2(corpus);
    return SipCalculationResult(
      totalInvested: roundedInvested,
      estimatedCorpus: roundedCorpus,
      estimatedGain: _round2(math.max(0.0, roundedCorpus - roundedInvested)),
      yearlyBreakdown: List<SipYearBreakdown>.unmodifiable(breakdown),
    );
  }

  /// Computes remaining goal shortfall and required monthly contribution.
  static GoalGapResult calculateGoalGap({
    required double targetAmount,
    required double currentSaved,
    required int monthsRemaining,
    double annualInflationPercent = 0,
    double expectedAnnualReturnPercent = 0,
  }) {
    _requireNonNegativeFinite(targetAmount, 'targetAmount');
    _requireNonNegativeFinite(currentSaved, 'currentSaved');
    _requireNonNegativeFinite(annualInflationPercent, 'annualInflationPercent');
    _requireNonNegativeFinite(
        expectedAnnualReturnPercent, 'expectedAnnualReturnPercent');
    if (monthsRemaining <= 0 || monthsRemaining > 1200) {
      throw ArgumentError.value(
          monthsRemaining, 'monthsRemaining', 'Must be between 1 and 1200.');
    }

    final inflationFactor = math.pow(
      1.0 + annualInflationPercent / 100.0,
      monthsRemaining / 12.0,
    );
    final adjustedTarget = targetAmount * inflationFactor;
    final monthlyRate = expectedAnnualReturnPercent / 100.0 / 12.0;
    final fvSaved = currentSaved * math.pow(1.0 + monthlyRate, monthsRemaining);
    final gap = math.max(0.0, adjustedTarget - fvSaved);

    double requiredMonthly;
    if (gap <= 0.0) {
      requiredMonthly = 0.0;
    } else if (monthlyRate == 0.0) {
      requiredMonthly = gap / monthsRemaining;
    } else {
      final annuityDueFactor =
          ((math.pow(1.0 + monthlyRate, monthsRemaining) - 1.0) / monthlyRate) *
              (1.0 + monthlyRate);
      requiredMonthly = gap / annuityDueFactor;
    }

    return GoalGapResult(
      inflationAdjustedTarget: _round2(adjustedTarget),
      remainingGap: _round2(gap),
      requiredMonthlySaving: _round2(requiredMonthly),
    );
  }

  /// Computes emergency corpus target, current coverage in months, and shortfall.
  static EmergencyFundResult calculateEmergencyFund({
    required double monthlyEssentialExpenses,
    int targetMonths = 6,
    double currentLiquidSavings = 0,
  }) {
    _requirePositiveFinite(
        monthlyEssentialExpenses, 'monthlyEssentialExpenses');
    _requireNonNegativeFinite(currentLiquidSavings, 'currentLiquidSavings');
    if (targetMonths <= 0 || targetMonths > 60) {
      throw ArgumentError.value(
          targetMonths, 'targetMonths', 'Must be between 1 and 60.');
    }

    final targetCorpus = monthlyEssentialExpenses * targetMonths;
    final gap = math.max(0.0, targetCorpus - currentLiquidSavings);
    final monthsCovered = currentLiquidSavings / monthlyEssentialExpenses;

    return EmergencyFundResult(
      targetCorpus: _round2(targetCorpus),
      currentLiquidSavings: _round2(currentLiquidSavings),
      gap: _round2(gap),
      monthsCovered: _round2(monthsCovered),
    );
  }

  /// Computes pre-tax maturity and interest for Fixed Deposits or Recurring Deposits.
  static FdRdResult calculateFdRd({
    required double principalOrMonthly,
    required double annualRatePercent,
    required int months,
    required bool isRecurringDeposit,
    int compoundingsPerYear = 4,
  }) {
    _requirePositiveFinite(principalOrMonthly, 'principalOrMonthly');
    _requireNonNegativeFinite(annualRatePercent, 'annualRatePercent');
    if (months <= 0 || months > 600) {
      throw ArgumentError.value(months, 'months', 'Must be between 1 and 600.');
    }
    if (compoundingsPerYear <= 0 || compoundingsPerYear > 365) {
      throw ArgumentError.value(
          compoundingsPerYear, 'compoundingsPerYear', 'Must be positive.');
    }

    final r = annualRatePercent / 100.0;
    if (!isRecurringDeposit) {
      final deposited = principalOrMonthly;
      final maturity = r == 0.0
          ? deposited
          : deposited *
              math.pow(
                1.0 + r / compoundingsPerYear,
                compoundingsPerYear * (months / 12.0),
              );
      final roundedDeposited = _round2(deposited);
      final roundedMaturity = _round2(maturity);
      return FdRdResult(
        totalDeposited: roundedDeposited,
        maturityAmount: roundedMaturity,
        interestEarned:
            _round2(math.max(0.0, roundedMaturity - roundedDeposited)),
      );
    }

    final totalDeposited = principalOrMonthly * months;
    var maturity = 0.0;
    if (r == 0.0) {
      maturity = totalDeposited;
    } else {
      final ratePerPeriod = r / compoundingsPerYear;
      for (var k = 0; k < months; k++) {
        final remainingMonths = months - k;
        final periods = (remainingMonths * compoundingsPerYear) / 12.0;
        maturity += principalOrMonthly * math.pow(1.0 + ratePerPeriod, periods);
      }
    }

    final roundedDeposited = _round2(totalDeposited);
    final roundedMaturity = _round2(maturity);
    return FdRdResult(
      totalDeposited: roundedDeposited,
      maturityAmount: roundedMaturity,
      interestEarned:
          _round2(math.max(0.0, roundedMaturity - roundedDeposited)),
    );
  }

  /// Computes standard EMI and simulates interest + tenure saved via prepayments.
  static EmiPrepaymentResult calculateEmiPrepayment({
    required double principal,
    required double annualRatePercent,
    required int tenureMonths,
    double extraMonthlyPayment = 0,
    double lumpSumPrepayment = 0,
  }) {
    _requirePositiveFinite(principal, 'principal');
    _requireNonNegativeFinite(annualRatePercent, 'annualRatePercent');
    _requireNonNegativeFinite(extraMonthlyPayment, 'extraMonthlyPayment');
    _requireNonNegativeFinite(lumpSumPrepayment, 'lumpSumPrepayment');
    if (tenureMonths <= 0 || tenureMonths > 600) {
      throw ArgumentError.value(
          tenureMonths, 'tenureMonths', 'Must be between 1 and 600.');
    }

    final monthlyRate = annualRatePercent / 100.0 / 12.0;
    final emi = monthlyRate == 0.0
        ? principal / tenureMonths
        : principal *
            monthlyRate *
            math.pow(1.0 + monthlyRate, tenureMonths) /
            (math.pow(1.0 + monthlyRate, tenureMonths) - 1.0);

    final base = _simulateAmortization(
      startingPrincipal: principal,
      monthlyRate: monthlyRate,
      monthlyPayment: emi,
      maxMonths: tenureMonths + 12,
    );

    final revisedPrincipal = math.max(0.0, principal - lumpSumPrepayment);
    final revised = revisedPrincipal <= 0.0
        ? (totalInterest: 0.0, monthsTaken: 0)
        : _simulateAmortization(
            startingPrincipal: revisedPrincipal,
            monthlyRate: monthlyRate,
            monthlyPayment: emi + extraMonthlyPayment,
            maxMonths: tenureMonths + 12,
          );

    final baseInterest = _round2(base.totalInterest);
    final revisedInterest = _round2(revised.totalInterest);
    return EmiPrepaymentResult(
      monthlyEmi: _round2(emi),
      baseTotalInterest: baseInterest,
      revisedTotalInterest: revisedInterest,
      interestSaved: _round2(math.max(0.0, baseInterest - revisedInterest)),
      monthsSaved: math.max(0, base.monthsTaken - revised.monthsTaken),
    );
  }

  /// Illustrative comparison of New vs Old Indian Income Tax Regimes for salaried
  /// individuals (excludes surcharge/special capital-gain rates; verify on ITD).
  static TaxRegimeComparisonResult calculateTaxRegimeIllustrative({
    required double grossAnnualIncome,
    double deductions80C = 0,
    double deductions80D = 0,
    double nps80Ccd1b = 0,
    double otherOldRegimeDeductions = 0,
    String financialYear = 'FY 2026-27',
  }) {
    _requireNonNegativeFinite(grossAnnualIncome, 'grossAnnualIncome');
    _requireNonNegativeFinite(deductions80C, 'deductions80C');
    _requireNonNegativeFinite(deductions80D, 'deductions80D');
    _requireNonNegativeFinite(nps80Ccd1b, 'nps80Ccd1b');
    _requireNonNegativeFinite(
        otherOldRegimeDeductions, 'otherOldRegimeDeductions');
    final fy = financialYear.trim().isEmpty ? 'FY 2026-27' : financialYear.trim();

    // New regime: ₹75,000 flat salaried standard deduction.
    final newTaxable = math.max(0.0, grossAnnualIncome - 75000.0);
    var newBaseTax = _computeNewRegimeBaseTax(newTaxable);
    if (newTaxable <= 1200000.0) {
      newBaseTax = 0.0;
    } else {
      // Marginal relief around the ₹12,00,000 rebate threshold.
      final excessOver12L = newTaxable - 1200000.0;
      if (newBaseTax > excessOver12L) {
        newBaseTax = excessOver12L;
      }
    }
    final newTotalTax = _round2(newBaseTax * 1.04);

    // Old regime: ₹50,000 standard deduction + capped Chapter VI-A deductions.
    final capped80C = math.min(deductions80C, 150000.0);
    final capped80D = math.min(deductions80D, 100000.0);
    final cappedNps = math.min(nps80Ccd1b, 50000.0);
    final oldDeductions =
        50000.0 + capped80C + capped80D + cappedNps + otherOldRegimeDeductions;
    final oldTaxable = math.max(0.0, grossAnnualIncome - oldDeductions);
    var oldBaseTax = _computeOldRegimeBaseTax(oldTaxable);
    if (oldTaxable <= 500000.0) {
      oldBaseTax = math.max(0.0, oldBaseTax - 12500.0);
    }
    final oldTotalTax = _round2(oldBaseTax * 1.04);

    final diff = _round2((newTotalTax - oldTotalTax).abs());
    final winner = diff == 0.0
        ? 'tie'
        : (newTotalTax < oldTotalTax ? 'new' : 'old');

    return TaxRegimeComparisonResult(
      financialYear: fy,
      newRegimeTaxableIncome: _round2(newTaxable),
      newRegimeTax: newTotalTax,
      oldRegimeTaxableIncome: _round2(oldTaxable),
      oldRegimeTax: oldTotalTax,
      lowerTaxRegime: winner,
      estimatedDifference: diff,
      disclaimer:
          'Illustrative salaried estimate for $fy including 4% cess (excludes '
          'surcharge, special capital-gains rates, and age-based slabs). '
          'Verify current rules on incometax.gov.in or with a qualified tax professional.',
    );
  }

  /// Default illustrative Safe Withdrawal Rate (%) per [FireMode].
  static double defaultFireSwrPercent(FireMode mode) => switch (mode) {
        FireMode.lean => 4.0,
        FireMode.regular => 3.5,
        FireMode.fat => 3.0,
        FireMode.coast => 3.5,
      };

  /// Computes target FIRE corpus (Lean / Regular / Fat / Coast FIRE),
  /// inflation-adjusted retirement expenses, compounding gap from current
  /// investments, Coast FIRE threshold today, and required monthly SIP.
  static FireCalculationResult calculateFireCorpus({
    required double currentAnnualExpenses,
    double currentInvestedCorpus = 0,
    int yearsToRetirement = 15,
    double annualInflationPercent = 6.0,
    double expectedAnnualReturnPercent = 11.0,
    double? safeWithdrawalRatePercent,
    FireMode mode = FireMode.regular,
    bool scaleExpensesByMode = false,
  }) {
    _requirePositiveFinite(currentAnnualExpenses, 'currentAnnualExpenses');
    _requireNonNegativeFinite(currentInvestedCorpus, 'currentInvestedCorpus');
    _requireNonNegativeFinite(annualInflationPercent, 'annualInflationPercent');
    _requireNonNegativeFinite(
      expectedAnnualReturnPercent,
      'expectedAnnualReturnPercent',
    );
    if (yearsToRetirement < 0 || yearsToRetirement > 60) {
      throw ArgumentError.value(
        yearsToRetirement,
        'yearsToRetirement',
        'Must be between 0 and 60.',
      );
    }

    final swr = safeWithdrawalRatePercent ?? defaultFireSwrPercent(mode);
    if (!swr.isFinite || swr <= 0.0 || swr > 12.0) {
      throw ArgumentError.value(
        swr,
        'safeWithdrawalRatePercent',
        'Must be finite and within (0, 12].',
      );
    }

    final modeScale = switch (mode) {
      FireMode.lean => 0.75,
      FireMode.regular => 1.0,
      FireMode.fat => 1.5,
      FireMode.coast => 1.0,
    };
    final effectiveAnnualExpenses =
        scaleExpensesByMode ? currentAnnualExpenses * modeScale : currentAnnualExpenses;

    final multiplier = 100.0 / swr;
    final annualExpensesAtRetirement = effectiveAnnualExpenses *
        math.pow(1.0 + annualInflationPercent / 100.0, yearsToRetirement);
    final targetCorpus = annualExpensesAtRetirement * multiplier;

    final months = yearsToRetirement * 12;
    final monthlyRate = expectedAnnualReturnPercent / 100.0 / 12.0;
    final growthFactor = months == 0
        ? 1.0
        : math.pow(1.0 + monthlyRate, months).toDouble();
    final projectedCurrent = currentInvestedCorpus * growthFactor;
    final gap = math.max(0.0, targetCorpus - projectedCurrent);
    final coastTargetToday =
        growthFactor > 0.0 ? targetCorpus / growthFactor : targetCorpus;
    final coastReached = currentInvestedCorpus >= coastTargetToday;

    double requiredMonthlySip;
    if (gap <= 0.0 || months == 0) {
      requiredMonthlySip = 0.0;
    } else if (monthlyRate == 0.0) {
      requiredMonthlySip = gap / months;
    } else {
      final annuityDueFactor =
          ((growthFactor - 1.0) / monthlyRate) * (1.0 + monthlyRate);
      requiredMonthlySip = gap / annuityDueFactor;
    }

    return FireCalculationResult(
      mode: mode,
      safeWithdrawalRatePercent: _round2(swr),
      corpusMultiplier: _round2(multiplier),
      effectiveAnnualExpensesToday: _round2(effectiveAnnualExpenses),
      annualExpensesAtRetirement: _round2(annualExpensesAtRetirement),
      targetFireCorpus: _round2(targetCorpus),
      projectedCurrentCorpus: _round2(projectedCurrent),
      remainingCorpusGap: _round2(gap),
      requiredMonthlySip: _round2(requiredMonthlySip),
      coastFireNumberToday: _round2(coastTargetToday),
      isCoastFireReached: coastReached,
    );
  }

  static ({double totalInterest, int monthsTaken}) _simulateAmortization({
    required double startingPrincipal,
    required double monthlyRate,
    required double monthlyPayment,
    required int maxMonths,
  }) {
    var balance = startingPrincipal;
    var totalInterest = 0.0;
    var months = 0;

    while (balance > 0.005 && months < maxMonths) {
      months++;
      final interest = balance * monthlyRate;
      totalInterest += interest;
      final payment = math.min(balance + interest, monthlyPayment);
      final principalPaid = payment - interest;
      if (principalPaid <= 0 && balance > 0) {
        throw ArgumentError('Monthly payment is too small to amortize loan.');
      }
      balance -= principalPaid;
    }

    return (totalInterest: totalInterest, monthsTaken: months);
  }

  static double _computeNewRegimeBaseTax(double taxable) {
    // Illustrative FY 2025-26 / 2026-27 New Regime slabs:
    // 0-4L: 0%, 4-8L: 5%, 8-12L: 10%, 12-16L: 15%, 16-20L: 20%, 20-24L: 25%, >24L: 30%.
    return _progressiveTax(taxable, const <(double, double)>[
      (400000.0, 0.0),
      (800000.0, 0.05),
      (1200000.0, 0.10),
      (1600000.0, 0.15),
      (2000000.0, 0.20),
      (2400000.0, 0.25),
      (double.infinity, 0.30),
    ]);
  }

  static double _computeOldRegimeBaseTax(double taxable) {
    // Standard Old Regime (<60 yrs) slabs: 0-2.5L: 0%, 2.5-5L: 5%, 5-10L: 20%, >10L: 30%.
    return _progressiveTax(taxable, const <(double, double)>[
      (250000.0, 0.0),
      (500000.0, 0.05),
      (1000000.0, 0.20),
      (double.infinity, 0.30),
    ]);
  }

  static double _progressiveTax(double income, List<(double, double)> slabs) {
    var tax = 0.0;
    var previousLimit = 0.0;
    for (final (upper, rate) in slabs) {
      if (income <= previousLimit) break;
      final taxableInSlab = math.min(income, upper) - previousLimit;
      tax += taxableInSlab * rate;
      previousLimit = upper;
    }
    return tax;
  }

  static void _requirePositiveFinite(double value, String name) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError.value(value, name, 'Must be a finite positive value.');
    }
  }

  static void _requireNonNegativeFinite(double value, String name) {
    if (!value.isFinite || value < 0) {
      throw ArgumentError.value(
          value, name, 'Must be a finite non-negative value.');
    }
  }

  static double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;
}
