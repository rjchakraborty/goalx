import 'dart:math' as math;

import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';

enum AffordabilityVerdict { comfortable, caution, stretch }

class AffordabilityResult {
  const AffordabilityResult({
    required this.verdict,
    required this.purchaseAmount,
    required this.isEmi,
    required this.monthlyEmi,
    required this.totalEmiInterest,
    required this.runwayBeforeMonths,
    required this.runwayAfterMonths,
    required this.goalDelayMonths,
    required this.waitAndSaveMonths,
    required this.safePurchaseDate,
    required this.summaryLine,
  });

  final AffordabilityVerdict verdict;
  final double purchaseAmount;
  final bool isEmi;
  final double monthlyEmi;
  final double totalEmiInterest;
  final double runwayBeforeMonths;
  final double runwayAfterMonths;
  final double goalDelayMonths;
  final int? waitAndSaveMonths;
  final DateTime? safePurchaseDate;
  final String summaryLine;
}

/// Evaluates whether an impulse or planned purchase fits cleanly without
/// eroding emergency runway or delaying priority savings goals.
class AffordabilityShieldService {
  const AffordabilityShieldService._();

  static AffordabilityResult evaluate({
    required double purchaseAmount,
    required double currentLiquidSavings,
    required double monthlyEssentialExpenses,
    required double monthlySurplus,
    bool isEmi = false,
    double emiAnnualRatePercent = 14.0,
    int emiTenureMonths = 12,
    double selectedGoalRemainingAmount = 0.0,
    double selectedGoalMonthlyContribution = 0.0,
    DateTime? now,
  }) {
    final effectiveNow = now ?? DateTime.now();
    final safePurchase = math.max(0.0, purchaseAmount);
    final safeLiquid = math.max(0.0, currentLiquidSavings);
    final safeExpenses =
        monthlyEssentialExpenses > 0 ? monthlyEssentialExpenses : 1.0;

    final efBefore = SaraFinanceCalculators.calculateEmergencyFund(
      monthlyEssentialExpenses: safeExpenses,
      targetMonths: 6,
      currentLiquidSavings: safeLiquid,
    );

    var monthlyEmi = 0.0;
    var totalEmiInterest = 0.0;
    if (isEmi && safePurchase > 0) {
      final emiCalc = SaraFinanceCalculators.calculateEmiPrepayment(
        principal: safePurchase,
        annualRatePercent: math.max(0.0, emiAnnualRatePercent),
        tenureMonths: emiTenureMonths.clamp(1, 600),
      );
      monthlyEmi = emiCalc.monthlyEmi;
      totalEmiInterest = emiCalc.baseTotalInterest;
    }

    final liquidAfter =
        isEmi ? safeLiquid : math.max(0.0, safeLiquid - safePurchase);
    final efAfter = SaraFinanceCalculators.calculateEmergencyFund(
      monthlyEssentialExpenses: safeExpenses,
      targetMonths: 6,
      currentLiquidSavings: liquidAfter,
    );

    var goalDelayMonths = 0.0;
    if (safePurchase > 0 && selectedGoalRemainingAmount > 0) {
      final monthlyPace = selectedGoalMonthlyContribution > 0
          ? selectedGoalMonthlyContribution
          : math.max(0.0, monthlySurplus);
      if (isEmi && monthlySurplus > 0) {
        final effectivePaceAfterEmi = math.max(0.0, monthlyPace - monthlyEmi);
        if (monthlyPace > 0 && effectivePaceAfterEmi > 0) {
          final baseMonths = selectedGoalRemainingAmount / monthlyPace;
          final delayedMonths =
              selectedGoalRemainingAmount / effectivePaceAfterEmi;
          goalDelayMonths = math.max(0.0, delayedMonths - baseMonths);
        } else if (monthlyPace > 0) {
          goalDelayMonths = emiTenureMonths.toDouble();
        }
      } else if (!isEmi && monthlyPace > 0) {
        goalDelayMonths = safePurchase / monthlyPace;
      }
    }

    int? waitAndSaveMonths;
    DateTime? safeDate;
    if (safePurchase > 0 && monthlySurplus > 0) {
      waitAndSaveMonths = (safePurchase / monthlySurplus).ceil().clamp(1, 240);
      safeDate = DateTime(
        effectiveNow.year,
        effectiveNow.month + waitAndSaveMonths,
        effectiveNow.day,
      );
    }

    final AffordabilityVerdict verdict;
    if (!isEmi) {
      if (safePurchase > safeLiquid ||
          (efAfter.monthsCovered < 3.0 && safePurchase > 0)) {
        verdict = AffordabilityVerdict.stretch;
      } else if (efAfter.monthsCovered < 6.0 &&
          safePurchase > math.max(0.0, monthlySurplus) * 2) {
        verdict = AffordabilityVerdict.caution;
      } else {
        verdict = AffordabilityVerdict.comfortable;
      }
    } else {
      if (monthlySurplus <= 0 || monthlyEmi > monthlySurplus * 0.65) {
        verdict = AffordabilityVerdict.stretch;
      } else if (monthlyEmi > monthlySurplus * 0.35 || goalDelayMonths > 2.0) {
        verdict = AffordabilityVerdict.caution;
      } else {
        verdict = AffordabilityVerdict.comfortable;
      }
    }

    final summaryLine = switch (verdict) {
      AffordabilityVerdict.comfortable => isEmi
          ? 'Fits comfortably within your monthly surplus without derailing core goals.'
          : 'Your emergency buffer stays healthy after this purchase.',
      AffordabilityVerdict.caution => isEmi
          ? 'Manageable EMI, though it slows goal progress and adds interest cost.'
          : 'Affordable, but trims your emergency cushion below 6 months.',
      AffordabilityVerdict.stretch => isEmi
          ? 'High EMI burden relative to monthly surplus — consider waiting and saving.'
          : 'Depletes liquid runway below safe levels — wait-and-save is safer.',
    };

    return AffordabilityResult(
      verdict: verdict,
      purchaseAmount: _round2(safePurchase),
      isEmi: isEmi,
      monthlyEmi: _round2(monthlyEmi),
      totalEmiInterest: _round2(totalEmiInterest),
      runwayBeforeMonths: efBefore.monthsCovered,
      runwayAfterMonths: efAfter.monthsCovered,
      goalDelayMonths: _round1(goalDelayMonths),
      waitAndSaveMonths: waitAndSaveMonths,
      safePurchaseDate: safeDate,
      summaryLine: summaryLine,
    );
  }

  static double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;
  static double _round1(double value) => (value * 10.0).roundToDouble() / 10.0;
}
