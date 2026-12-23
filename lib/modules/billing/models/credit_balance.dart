class CreditBalance {
  const CreditBalance({
    required this.dailyCreditsRemaining,
    required this.purchasedCreditsRemaining,
    required this.lastDailyResetDate,
    required this.lifetimeCreditsGranted,
    required this.lifetimeCreditsPurchased,
    required this.lifetimeCreditsConsumed,
    required this.updatedAtMillis,
  });

  /// Free credits that reset daily at local midnight.
  final int dailyCreditsRemaining;

  /// Credits purchased by the user (do not expire).
  final int purchasedCreditsRemaining;

  /// Local date marker of last reset in `yyyy-MM-dd`.
  final String lastDailyResetDate;

  final int lifetimeCreditsGranted;
  final int lifetimeCreditsPurchased;
  final int lifetimeCreditsConsumed;

  /// Epoch millis for last update.
  final int updatedAtMillis;

  int get totalCredits => dailyCreditsRemaining + purchasedCreditsRemaining;

  Map<String, dynamic> toJson() {
    return {
      'dailyCreditsRemaining': dailyCreditsRemaining,
      'purchasedCreditsRemaining': purchasedCreditsRemaining,
      'lastDailyResetDate': lastDailyResetDate,
      'lifetimeCreditsGranted': lifetimeCreditsGranted,
      'lifetimeCreditsPurchased': lifetimeCreditsPurchased,
      'lifetimeCreditsConsumed': lifetimeCreditsConsumed,
      'updatedAtMillis': updatedAtMillis,
    };
  }

  factory CreditBalance.fromJson(Map<String, dynamic> json) {
    return CreditBalance(
      dailyCreditsRemaining:
          (json['dailyCreditsRemaining'] as num?)?.toInt() ?? 0,
      purchasedCreditsRemaining:
          (json['purchasedCreditsRemaining'] as num?)?.toInt() ?? 0,
      lastDailyResetDate:
          (json['lastDailyResetDate'] as String?) ?? '1970-01-01',
      lifetimeCreditsGranted:
          (json['lifetimeCreditsGranted'] as num?)?.toInt() ?? 0,
      lifetimeCreditsPurchased:
          (json['lifetimeCreditsPurchased'] as num?)?.toInt() ?? 0,
      lifetimeCreditsConsumed:
          (json['lifetimeCreditsConsumed'] as num?)?.toInt() ?? 0,
      updatedAtMillis: (json['updatedAtMillis'] as num?)?.toInt() ?? 0,
    );
  }

  CreditBalance copyWith({
    int? dailyCreditsRemaining,
    int? purchasedCreditsRemaining,
    String? lastDailyResetDate,
    int? lifetimeCreditsGranted,
    int? lifetimeCreditsPurchased,
    int? lifetimeCreditsConsumed,
    int? updatedAtMillis,
  }) {
    return CreditBalance(
      dailyCreditsRemaining:
          dailyCreditsRemaining ?? this.dailyCreditsRemaining,
      purchasedCreditsRemaining:
          purchasedCreditsRemaining ?? this.purchasedCreditsRemaining,
      lastDailyResetDate: lastDailyResetDate ?? this.lastDailyResetDate,
      lifetimeCreditsGranted:
          lifetimeCreditsGranted ?? this.lifetimeCreditsGranted,
      lifetimeCreditsPurchased:
          lifetimeCreditsPurchased ?? this.lifetimeCreditsPurchased,
      lifetimeCreditsConsumed:
          lifetimeCreditsConsumed ?? this.lifetimeCreditsConsumed,
      updatedAtMillis: updatedAtMillis ?? this.updatedAtMillis,
    );
  }
}
