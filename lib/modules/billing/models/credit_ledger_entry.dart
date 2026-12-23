enum CreditLedgerEntryType {
  dailyGrant,
  purchase,
  usage,
}

/// Platform where a purchase was made.
enum PurchasePlatform {
  /// iOS App Store
  iosIap,

  /// Google Play Store
  androidIap,

  /// Stripe (Web)
  webStripe,
}

class CreditLedgerEntry {
  const CreditLedgerEntry({
    required this.id,
    required this.type,
    required this.delta,
    required this.balanceAfter,
    required this.createdAtMillis,
    this.feature,
    this.model,
    this.inputTokens,
    this.outputTokens,
    this.estimatedUsdCost,
    this.note,
    this.platform,
    this.transactionId,
    this.productId,
  });

  final String id;
  final CreditLedgerEntryType type;

  /// Positive for grants/purchases, negative for usage.
  final int delta;

  /// Total credits after applying delta.
  final int balanceAfter;

  final int createdAtMillis;

  /// For usage entries.
  final String? feature;
  final String? model;
  final int? inputTokens;
  final int? outputTokens;
  final double? estimatedUsdCost;

  final String? note;

  /// Platform where purchase was made (for purchase entries).
  final PurchasePlatform? platform;

  /// Platform-specific transaction ID (for purchase entries).
  /// Format: "apple_{transaction_id}", "google_{order_id}", "stripe_{payment_intent}"
  final String? transactionId;

  /// Product ID from the store (for purchase entries).
  final String? productId;

  Map<String, dynamic> toJson() {
    return {
      'type': type.name,
      'delta': delta,
      'balanceAfter': balanceAfter,
      'createdAtMillis': createdAtMillis,
      'feature': feature,
      'model': model,
      'inputTokens': inputTokens,
      'outputTokens': outputTokens,
      'estimatedUsdCost': estimatedUsdCost,
      'note': note,
      'platform': platform?.name,
      'transactionId': transactionId,
      'productId': productId,
    };
  }

  factory CreditLedgerEntry.fromJson(String id, Map<String, dynamic> json) {
    final rawType =
        (json['type'] as String?) ?? CreditLedgerEntryType.usage.name;
    final type = CreditLedgerEntryType.values.firstWhere(
      (e) => e.name == rawType,
      orElse: () => CreditLedgerEntryType.usage,
    );

    // Parse platform
    PurchasePlatform? platform;
    final rawPlatform = json['platform'] as String?;
    if (rawPlatform != null) {
      // Handle both snake_case (from Cloud Functions) and camelCase
      switch (rawPlatform) {
        case 'ios_iap':
        case 'iosIap':
          platform = PurchasePlatform.iosIap;
          break;
        case 'android_iap':
        case 'androidIap':
          platform = PurchasePlatform.androidIap;
          break;
        case 'web_stripe':
        case 'webStripe':
          platform = PurchasePlatform.webStripe;
          break;
      }
    }

    return CreditLedgerEntry(
      id: id,
      type: type,
      delta: (json['delta'] as num?)?.toInt() ?? 0,
      balanceAfter: (json['balanceAfter'] as num?)?.toInt() ?? 0,
      createdAtMillis: (json['createdAtMillis'] as num?)?.toInt() ?? 0,
      feature: json['feature'] as String?,
      model: json['model'] as String?,
      inputTokens: (json['inputTokens'] as num?)?.toInt(),
      outputTokens: (json['outputTokens'] as num?)?.toInt(),
      estimatedUsdCost: (json['estimatedUsdCost'] as num?)?.toDouble(),
      note: json['note'] as String?,
      platform: platform,
      transactionId: json['transactionId'] as String?,
      productId: json['productId'] as String?,
    );
  }

  /// Get a display name for the platform.
  String get platformDisplayName {
    switch (platform) {
      case PurchasePlatform.iosIap:
        return 'App Store';
      case PurchasePlatform.androidIap:
        return 'Google Play';
      case PurchasePlatform.webStripe:
        return 'Card Payment';
      case null:
        return '';
    }
  }
}
