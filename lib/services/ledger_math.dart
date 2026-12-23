class LedgerMath {
  const LedgerMath._();

  /// Add the decimal representations of recorded amounts. Binary floating-point
  /// addition can otherwise make 0.30 - 0.10 smaller than a 0.20 withdrawal.
  /// Keep input precision rather than assuming every amount has two decimals.
  static double addAmounts(double left, double right) {
    if (!left.isFinite || !right.isFinite) return left + right;
    final (leftUnits, leftScale) = _decimalParts(left);
    final (rightUnits, rightScale) = _decimalParts(right);
    final scale = leftScale > rightScale ? leftScale : rightScale;
    final ten = BigInt.from(10);
    final units = leftUnits * ten.pow(scale - leftScale) +
        rightUnits * ten.pow(scale - rightScale);
    return _fromDecimalParts(units, scale);
  }

  static double multiplyByCount(double amount, int count) {
    if (!amount.isFinite) return amount * count;
    final (units, scale) = _decimalParts(amount);
    return _fromDecimalParts(units * BigInt.from(count), scale);
  }

  /// Compound a positive planning amount and round half-up to currency cents
  /// using decimal units rather than binary floating-point midpoint rounding.
  static double increasePercentRounded(double amount, double percent) {
    final (amountUnits, amountScale) = _decimalParts(amount);
    final (percentUnits, percentScale) = _decimalParts(percent);
    final hundred = BigInt.from(100);
    final percentBase = hundred * BigInt.from(10).pow(percentScale);
    final numerator = amountUnits * (percentBase + percentUnits) * hundred;
    final denominator = BigInt.from(10).pow(amountScale) * percentBase;
    final cents =
        (numerator * BigInt.two + denominator) ~/ (denominator * BigInt.two);
    return _fromDecimalParts(cents, 2);
  }

  static double _fromDecimalParts(BigInt units, int scale) {
    if (scale == 0) return double.parse(units.toString());
    final digits = units.abs().toString().padLeft(scale + 1, '0');
    final split = digits.length - scale;
    return double.parse('${units.isNegative ? '-' : ''}'
        '${digits.substring(0, split)}.${digits.substring(split)}');
  }

  static double subtractAmounts(double left, double right) =>
      addAmounts(left, -right);

  static (BigInt, int) _decimalParts(double amount) {
    final scientific = amount.toString().toLowerCase().split('e');
    final mantissa = scientific.first;
    final exponent = scientific.length == 2 ? int.parse(scientific[1]) : 0;
    final point = mantissa.indexOf('.');
    var scale = (point < 0 ? 0 : mantissa.length - point - 1) - exponent;
    var units = BigInt.parse(mantissa.replaceAll('.', ''));
    if (scale < 0) {
      units *= BigInt.from(10).pow(-scale);
      scale = 0;
    }
    return (units, scale);
  }

  static double applyToAccountBalance({
    required double balance,
    required String transactionType,
    required double amount,
    int schemaVersion = 4,
  }) =>
      addAmounts(
          balance,
          accountEffect(
              transactionType: transactionType,
              amount: amount,
              schemaVersion: schemaVersion));

  /// Versions 1-3 allocated existing account funds outside the account.
  /// Version 4 records deposits/withdrawals within the selected account.
  static double accountEffect(
      {required String transactionType,
      required double amount,
      int schemaVersion = 4}) {
    final saving = transactionType == 'credit' ? amount : -amount;
    return schemaVersion >= 4 ? saving : -saving;
  }

  static double reverseFromAccountBalance({
    required double balance,
    required String transactionType,
    required double amount,
    int schemaVersion = 4,
  }) =>
      subtractAmounts(
          balance,
          accountEffect(
              transactionType: transactionType,
              amount: amount,
              schemaVersion: schemaVersion));

  static double replaceOnAccountBalance({
    required double balance,
    required String oldTransactionType,
    required double oldAmount,
    required String newTransactionType,
    required double newAmount,
    int schemaVersion = 4,
  }) {
    final balanceWithoutOld = reverseFromAccountBalance(
      balance: balance,
      transactionType: oldTransactionType,
      amount: oldAmount,
      schemaVersion: schemaVersion,
    );
    return applyToAccountBalance(
      balance: balanceWithoutOld,
      transactionType: newTransactionType,
      amount: newAmount,
      schemaVersion: schemaVersion,
    );
  }

  static double effectOnGoalProgress({
    required String transactionType,
    required double amount,
  }) =>
      transactionType == 'credit' ? amount : -amount;

  static double goalProgress(Iterable<({String type, double amount})> entries) {
    return entries.fold<double>(
      0,
      (total, entry) => addAmounts(
          total,
          effectOnGoalProgress(
            transactionType: entry.type,
            amount: entry.amount,
          )),
    );
  }
}

/// Exact decimal totals for read-only summaries of finite recorded amounts.
/// Keep the stored decimal representation through aggregation and subtraction;
/// converting an intermediate total to double can discard smaller records.
class LedgerDecimal {
  const LedgerDecimal._(this._units, this._scale);

  static final zero = LedgerDecimal._(BigInt.zero, 0);

  final BigInt _units;
  final int _scale;

  factory LedgerDecimal.fromAmount(double amount) {
    if (!amount.isFinite) {
      throw ArgumentError.value(amount, 'amount', 'Must be finite');
    }
    final (units, scale) = LedgerMath._decimalParts(amount);
    return LedgerDecimal._(units, scale);
  }

  LedgerDecimal addAmount(double amount) =>
      _combine(LedgerDecimal.fromAmount(amount), subtract: false);

  LedgerDecimal subtract(LedgerDecimal other) =>
      _combine(other, subtract: true);

  LedgerDecimal _combine(LedgerDecimal other, {required bool subtract}) {
    final scale = _scale > other._scale ? _scale : other._scale;
    final ten = BigInt.from(10);
    final left = _units * ten.pow(scale - _scale);
    final right = other._units * ten.pow(scale - other._scale);
    return LedgerDecimal._(subtract ? left - right : left + right, scale);
  }

  bool get isNegative => _units.isNegative;

  String get absoluteDecimal {
    if (_units == BigInt.zero) return '0';
    final digits = _units.abs().toString().padLeft(_scale + 1, '0');
    if (_scale == 0) return digits;
    final split = digits.length - _scale;
    return '${digits.substring(0, split)}.${digits.substring(split)}'
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  String get decimal => '${isNegative ? '-' : ''}$absoluteDecimal';

  /// Compatibility conversion only; exact displays must use [decimal].
  double toDouble() => double.parse(decimal);
}
