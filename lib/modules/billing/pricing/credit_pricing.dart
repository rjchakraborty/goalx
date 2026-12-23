import 'dart:math';

/// Credits pricing + conversion.
///
/// Goal: breakeven (not profit) based on Gemini token costs.
///
/// IMPORTANT:
/// - These constants are *assumptions* and must be updated when Gemini pricing changes.
/// - We charge by actual token usage when the SDK reports it.
/// - We intentionally keep the model configurable and avoid hardcoding currency symbols here.
class CreditPricing {
  /// Free daily credits granted per user.
  ///
  /// Display-only legacy constant; the server owns the real allowance.
  static const int dailyFreeCredits = 50;

  /// Value of 1 credit in USD.
  ///
  /// Example: 1 credit = $0.001 means 1000 credits ≈ $1.
  static const double usdPerCredit = 0.001;

  /// Store/platform fees (App Store/Play Store). For true breakeven, we must
  /// price credits higher than model cost by this fraction.
  static const double platformFeeFraction = 0.30;

  /// Default minimum credits charged for any paid LLM call.
  static const int minCreditsPerCall = 1;

  /// Minimum credits required to start a feature call.
  ///
  /// This prevents users with very low balance from triggering an expensive call
  /// that they cannot afford based on token usage.
  static const Map<String, int> minCreditsByFeature = {
    'chat': 1,
    'final_plan': 20,
    'suggestions': 1,
    'conversation_summary': 1,
  };

  static int minCreditsForFeature(String feature) {
    return minCreditsByFeature[feature] ?? minCreditsPerCall;
  }

  /// Model pricing assumptions in USD per 1,000,000 tokens.
  /// Update these to match the active Gemini pricing for your project.
  /// Ref: https://ai.google.dev/gemini-api/docs/pricing
  static const Map<String, _ModelCost> modelCosts = {
    'gemini-3.1-flash-lite':
        _ModelCost(inputUsdPer1MTokens: 0.25, outputUsdPer1MTokens: 1.50),
    'gemini-3.5-flash':
        _ModelCost(inputUsdPer1MTokens: 1.50, outputUsdPer1MTokens: 9.00),
  };

  /// Feature multipliers let us allocate a little overhead for retries, safety
  /// margins, and any extra work around a call.
  static const Map<String, double> featureMultipliers = {
    'chat': 1.00,
    'final_plan': 1.15,
    'suggestions': 1.00,
    'conversation_summary': 1.00,
  };

  /// Minimum expected tokens per feature (Loophole L2 mitigation).
  ///
  /// If reported tokens are suspiciously low, we charge the minimum.
  /// This prevents modified clients from reporting 0 tokens.
  static const Map<String, int> minExpectedOutputTokens = {
    'chat': 50,
    'final_plan': 500,
    'suggestions': 20,
    'conversation_summary': 100,
  };

  static int minExpectedOutputForFeature(String feature) {
    return minExpectedOutputTokens[feature] ?? 50;
  }

  static double estimateUsdCost({
    required String model,
    required int inputTokens,
    required int outputTokens,
  }) {
    final cost = modelCosts[model] ?? modelCosts.values.first;
    final inputUsd = (inputTokens / 1e6) * cost.inputUsdPer1MTokens;
    final outputUsd = (outputTokens / 1e6) * cost.outputUsdPer1MTokens;
    return inputUsd + outputUsd;
  }

  static int creditsForUsage({
    required String feature,
    required String model,
    required int inputTokens,
    required int outputTokens,
  }) {
    // Loophole L2 mitigation: Enforce minimum expected tokens.
    // If reported tokens are suspiciously low, use minimum expected values.
    final effectiveOutputTokens =
        max(outputTokens, minExpectedOutputForFeature(feature));

    final usd = estimateUsdCost(
        model: model,
        inputTokens: inputTokens,
        outputTokens: effectiveOutputTokens);
    final multiplier = featureMultipliers[feature] ?? 1.0;

    // Convert cost -> credits, then include store fee padding for breakeven.
    final usdWithFee = usd / (1.0 - platformFeeFraction);
    final rawCredits = (usdWithFee / usdPerCredit) * multiplier;

    return max(minCreditsPerCall, rawCredits.ceil());
  }
}

class _ModelCost {
  const _ModelCost({
    required this.inputUsdPer1MTokens,
    required this.outputUsdPer1MTokens,
  });

  final double inputUsdPer1MTokens;
  final double outputUsdPer1MTokens;
}
