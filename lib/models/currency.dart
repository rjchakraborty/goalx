class Currency {
  final String name;
  final String symbol;
  final double exchangeRateToUSD;

  Currency({
    required this.name,
    required this.symbol,
    required this.exchangeRateToUSD,
  });

  factory Currency.fromJson(Map<String, dynamic> json) {
    return Currency(
      name: json['name'],
      symbol: json['symbol'],
      exchangeRateToUSD: (json['exchangeRateToUSD'] as num).toDouble(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'symbol': symbol,
      'exchangeRateToUSD': exchangeRateToUSD,
    };
  }
}
