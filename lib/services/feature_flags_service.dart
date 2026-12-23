/// Capability flags for GoalX features.
///
/// Phase 1 (v1.1.0–v1.4.0) capabilities are 100% free and enabled by default.
/// Phase 2 flags establish clean boundaries for future opt-in extensions
/// without coupling UI or domain code to paywall logic.
enum GoalXFeatureFlag {
  guidedSetup,
  planHub,
  paydaySplit,
  proactiveInsights,
  freeCashGuard,
  quickLogChips,
  billsRadar,
  forecastLayer,
  simulateLab,
  sharedFamilyGoals,
  advancedTaxExport,
}

class GoalXFeatureFlags {
  const GoalXFeatureFlags._();

  static const Map<GoalXFeatureFlag, bool> _defaults = {
    GoalXFeatureFlag.guidedSetup: true,
    GoalXFeatureFlag.planHub: true,
    GoalXFeatureFlag.paydaySplit: true,
    GoalXFeatureFlag.proactiveInsights: true,
    GoalXFeatureFlag.freeCashGuard: true,
    GoalXFeatureFlag.quickLogChips: true,
    GoalXFeatureFlag.billsRadar: true,
    GoalXFeatureFlag.forecastLayer: true,
    GoalXFeatureFlag.simulateLab: true,
    GoalXFeatureFlag.sharedFamilyGoals: false,
    GoalXFeatureFlag.advancedTaxExport: false,
  };

  static bool isEnabled(GoalXFeatureFlag flag) => _defaults[flag] ?? false;
}
