import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/calculators/sara_finance_calculators.dart';
import 'package:goal_x/services/affordability_shield_service.dart';

void main() {
  group('AffordabilityShieldService', () {
    test('evaluates cash purchase runway impact comfortably vs stretch', () {
      final comfortable = AffordabilityShieldService.evaluate(
        purchaseAmount: 20000,
        currentLiquidSavings: 300000,
        monthlyEssentialExpenses: 40000,
        monthlySurplus: 30000,
        now: DateTime(2026, 12, 10),
      );
      expect(comfortable.verdict, AffordabilityVerdict.comfortable);
      expect(comfortable.runwayBeforeMonths, 7.5);
      expect(comfortable.runwayAfterMonths, 7.0);
      expect(comfortable.waitAndSaveMonths, 1);

      final stretch = AffordabilityShieldService.evaluate(
        purchaseAmount: 240000,
        currentLiquidSavings: 300000,
        monthlyEssentialExpenses: 40000,
        monthlySurplus: 25000,
        selectedGoalRemainingAmount: 240000,
        selectedGoalMonthlyContribution: 20000,
        now: DateTime(2026, 12, 10),
      );
      expect(stretch.verdict, AffordabilityVerdict.stretch);
      expect(stretch.runwayAfterMonths, 1.5);
      expect(stretch.goalDelayMonths, 12.0);
      expect(stretch.waitAndSaveMonths, 10);
    });

    test('evaluates EMI mode 1:1 against SaraFinanceCalculators EMI math', () {
      final result = AffordabilityShieldService.evaluate(
        purchaseAmount: 120000,
        currentLiquidSavings: 200000,
        monthlyEssentialExpenses: 40000,
        monthlySurplus: 30000,
        isEmi: true,
        emiAnnualRatePercent: 14.0,
        emiTenureMonths: 12,
        now: DateTime(2026, 12, 10),
      );
      final calc = SaraFinanceCalculators.calculateEmiPrepayment(
        principal: 120000,
        annualRatePercent: 14.0,
        tenureMonths: 12,
      );
      expect(result.monthlyEmi, calc.monthlyEmi);
      expect(result.totalEmiInterest, calc.baseTotalInterest);
      expect(result.runwayAfterMonths, result.runwayBeforeMonths);
      expect(result.verdict, AffordabilityVerdict.caution);
    });
  });
}
