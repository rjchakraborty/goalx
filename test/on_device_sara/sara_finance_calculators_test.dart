import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';

void main() {
  group('SaraFinanceCalculators', () {
    test('calculateSipStepUp handles flat, step-up, and 0% return', () {
      final zeroReturn = SaraFinanceCalculators.calculateSipStepUp(
        monthlySip: 5000,
        annualReturnPercent: 0,
        years: 2,
      );
      expect(zeroReturn.totalInvested, 120000);
      expect(zeroReturn.estimatedCorpus, 120000);
      expect(zeroReturn.estimatedGain, 0);
      expect(zeroReturn.yearlyBreakdown, hasLength(2));

      final flat = SaraFinanceCalculators.calculateSipStepUp(
        monthlySip: 10000,
        annualReturnPercent: 12,
        years: 10,
      );
      final stepUp = SaraFinanceCalculators.calculateSipStepUp(
        monthlySip: 10000,
        annualReturnPercent: 12,
        years: 10,
        annualStepUpPercent: 10,
      );
      expect(flat.totalInvested, 1200000);
      expect(flat.estimatedCorpus, greaterThan(2300000));
      expect(stepUp.totalInvested, greaterThan(flat.totalInvested));
      expect(stepUp.estimatedCorpus, greaterThan(flat.estimatedCorpus));
    });

    test('calculateGoalGap handles inflation, existing savings, and fully funded goals', () {
      final gap = SaraFinanceCalculators.calculateGoalGap(
        targetAmount: 600000,
        currentSaved: 120000,
        monthsRemaining: 24,
      );
      expect(gap.inflationAdjustedTarget, 600000);
      expect(gap.remainingGap, 480000);
      expect(gap.requiredMonthlySaving, 20000);

      final funded = SaraFinanceCalculators.calculateGoalGap(
        targetAmount: 100000,
        currentSaved: 150000,
        monthsRemaining: 12,
      );
      expect(funded.remainingGap, 0);
      expect(funded.requiredMonthlySaving, 0);
    });

    test('calculateEmergencyFund computes target, coverage, and shortfall', () {
      final res = SaraFinanceCalculators.calculateEmergencyFund(
        monthlyEssentialExpenses: 40000,
        targetMonths: 6,
        currentLiquidSavings: 100000,
      );
      expect(res.targetCorpus, 240000);
      expect(res.gap, 140000);
      expect(res.monthsCovered, 2.5);
    });

    test('calculateFdRd computes quarterly-compounded FD and RD maturity', () {
      final fd = SaraFinanceCalculators.calculateFdRd(
        principalOrMonthly: 100000,
        annualRatePercent: 7,
        months: 36,
        isRecurringDeposit: false,
      );
      expect(fd.totalDeposited, 100000);
      expect(fd.maturityAmount, closeTo(123143.93, 1.0));
      expect(fd.interestEarned, closeTo(23143.93, 1.0));

      final rd = SaraFinanceCalculators.calculateFdRd(
        principalOrMonthly: 5000,
        annualRatePercent: 6.75,
        months: 24,
        isRecurringDeposit: true,
      );
      expect(rd.totalDeposited, 120000);
      expect(rd.maturityAmount, greaterThan(128000));
      expect(rd.interestEarned, greaterThan(8000));
    });

    test('calculateEmiPrepayment computes EMI and prepayment savings', () {
      final res = SaraFinanceCalculators.calculateEmiPrepayment(
        principal: 3000000,
        annualRatePercent: 8.5,
        tenureMonths: 240,
        extraMonthlyPayment: 5000,
        lumpSumPrepayment: 100000,
      );
      expect(res.monthlyEmi, closeTo(26034.70, 1.0));
      expect(res.revisedTotalInterest, lessThan(res.baseTotalInterest));
      expect(res.interestSaved, greaterThan(500000));
      expect(res.monthsSaved, greaterThan(40));
    });

    test('calculateTaxRegimeIllustrative compares regimes and includes FY disclaimer', () {
      final rebateNew = SaraFinanceCalculators.calculateTaxRegimeIllustrative(
        grossAnnualIncome: 1200000,
      );
      expect(rebateNew.newRegimeTax, 0);
      expect(rebateNew.lowerTaxRegime, 'new');
      expect(rebateNew.disclaimer, contains('FY 2026-27'));

      final heavyOldDeductions =
          SaraFinanceCalculators.calculateTaxRegimeIllustrative(
        grossAnnualIncome: 1800000,
        deductions80C: 150000,
        deductions80D: 75000,
        nps80Ccd1b: 50000,
        otherOldRegimeDeductions: 450000,
      );
      expect(heavyOldDeductions.oldRegimeTax,
          lessThan(heavyOldDeductions.newRegimeTax));
      expect(heavyOldDeductions.lowerTaxRegime, 'old');
    });

    test('calculateFireCorpus computes Lean/Regular/Fat/Coast FIRE accurately', () {
      final regular = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 1200000, // ₹1L/month
        currentInvestedCorpus: 0,
        yearsToRetirement: 15,
        annualInflationPercent: 6.0,
        expectedAnnualReturnPercent: 11.0,
        mode: FireMode.regular,
      );
      // 12L * (1.06^15) ~= 28,75,870; 3.5% SWR -> ~28.57x -> ~8.216 Cr
      expect(regular.safeWithdrawalRatePercent, 3.5);
      expect(regular.corpusMultiplier, closeTo(28.57, 0.01));
      expect(regular.annualExpensesAtRetirement, closeTo(2875870, 50));
      expect(regular.targetFireCorpus, greaterThan(80000000));
      expect(regular.remainingCorpusGap, regular.targetFireCorpus);
      expect(regular.requiredMonthlySip, greaterThan(150000));
      expect(regular.isCoastFireReached, isFalse);

      // Lean FIRE (4% SWR = 25x) vs Fat FIRE (3% SWR = 33.33x)
      final lean = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        yearsToRetirement: 10,
        mode: FireMode.lean,
      );
      final fat = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        yearsToRetirement: 10,
        mode: FireMode.fat,
      );
      expect(lean.corpusMultiplier, 25.0);
      expect(fat.corpusMultiplier, closeTo(33.33, 0.01));
      expect(fat.targetFireCorpus, greaterThan(lean.targetFireCorpus));

      // Coast FIRE reached when existing corpus compounds past target
      final coastReached = SaraFinanceCalculators.calculateFireCorpus(
        currentAnnualExpenses: 600000,
        currentInvestedCorpus: 12000000, // ₹1.2 Cr today
        yearsToRetirement: 15,
        annualInflationPercent: 6.0,
        expectedAnnualReturnPercent: 12.0,
        mode: FireMode.coast,
      );
      expect(coastReached.isCoastFireReached, isTrue);
      expect(coastReached.remainingCorpusGap, 0);
      expect(coastReached.requiredMonthlySip, 0);
      expect(
        coastReached.coastFireNumberToday,
        lessThanOrEqualTo(12000000),
      );
    });

    test('rejects negative, zero-tenure, and non-finite inputs', () {
      expect(
        () => SaraFinanceCalculators.calculateSipStepUp(
          monthlySip: -100,
          annualReturnPercent: 10,
          years: 5,
        ),
        throwsArgumentError,
      );
      expect(
        () => SaraFinanceCalculators.calculateGoalGap(
          targetAmount: 100000,
          currentSaved: 0,
          monthsRemaining: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SaraFinanceCalculators.calculateEmergencyFund(
          monthlyEssentialExpenses: double.nan,
        ),
        throwsArgumentError,
      );
    });
  });
}
