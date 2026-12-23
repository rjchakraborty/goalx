class CompactAmountParser {
  static const double maximumAmount = 999999999999;

  static const Map<String, double> _multipliers = {
    'k': 1000,
    'thousand': 1000,
    'l': 100000,
    'lac': 100000,
    'lakh': 100000,
    'lakhs': 100000,
    'm': 1000000,
    'million': 1000000,
    'cr': 10000000,
    'crore': 10000000,
    'crores': 10000000,
    'b': 1000000000,
    'bn': 1000000000,
    'billion': 1000000000,
  };

  static final RegExp _inputPattern = RegExp(
    r'^([0-9][0-9,]*(?:\.[0-9]+)?)\s*([a-zA-Z]+)?$',
  );
  static final RegExp _plainNumber = RegExp(r'^\d+(?:\.\d+)?$');
  static final RegExp _westernGrouping =
      RegExp(r'^\d{1,3}(?:,\d{3})+(?:\.\d+)?$');
  static final RegExp _indianGrouping =
      RegExp(r'^\d{1,2}(?:,\d{2})*,\d{3}(?:\.\d+)?$');

  /// Parses plain amounts and deterministic magnitude suffixes.
  ///
  /// Supported examples: `50000`, `50,000`, `50k`, `1.2 L`,
  /// `3.2 lakh`, `1.2 cr`, and `10 billion`.
  static double? parse(String? input) {
    final value = input?.trim();
    if (value == null || value.isEmpty) return null;

    final match = _inputPattern.firstMatch(value);
    if (match == null) return null;

    final numberText = match.group(1)!;
    if (!_hasValidGrouping(numberText)) return null;

    final suffix = match.group(2)?.toLowerCase();
    final multiplier = suffix == null ? 1.0 : _multipliers[suffix];
    if (multiplier == null) return null;

    final base = double.tryParse(numberText.replaceAll(',', ''));
    if (base == null || !base.isFinite) return null;

    final amount = base * multiplier;
    return amount.isFinite ? amount : null;
  }

  /// Formats a parsed amount with Indian digit grouping without changing value.
  static String? normalize(String? input) {
    final amount = parse(input);
    return amount == null ? null : format(amount);
  }

  static String format(double amount) {
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(
          amount, 'amount', 'Must be finite and non-negative');
    }

    var canonical = amount.toString();
    if (canonical.contains('e') || canonical.contains('E')) {
      // Expand the stored decimal representation without rounding tiny records
      // to zero or discarding precision when displaying their history.
      final parts = canonical.toLowerCase().split('e');
      final mantissa = parts.first;
      final dot = mantissa.indexOf('.');
      final digits = mantissa.replaceAll('.', '');
      final point = (dot < 0 ? mantissa.length : dot) + int.parse(parts.last);
      if (point <= 0) {
        canonical = '0.${'0' * -point}$digits';
      } else if (point >= digits.length) {
        canonical = digits.padRight(point, '0');
      } else {
        canonical = '${digits.substring(0, point)}.${digits.substring(point)}';
      }
    }
    return _groupDecimal(canonical);
  }

  /// Groups a non-negative decimal total without converting it to double.
  static String formatDecimal(String amount) {
    if (!_plainNumber.hasMatch(amount)) {
      throw ArgumentError.value(
          amount, 'amount', 'Must be a non-negative decimal');
    }
    return _groupDecimal(amount);
  }

  static String _groupDecimal(String canonical) {
    // Only trim zeroes from the fractional portion. The previous expression
    // also consumed significant integer zeroes, so `20k` (20000.0) became `2`
    // when an amount field normalized on blur.
    if (canonical.contains('.')) {
      canonical = canonical.replaceFirst(RegExp(r'0+$'), '');
      canonical = canonical.replaceFirst(RegExp(r'\.$'), '');
    }

    final parts = canonical.split('.');
    final integer = parts.first;
    final decimal = parts.length == 2 ? '.${parts.last}' : '';
    if (integer.length <= 3) return '$integer$decimal';

    final lastThree = integer.substring(integer.length - 3);
    var remaining = integer.substring(0, integer.length - 3);
    final groups = <String>[];
    while (remaining.length > 2) {
      groups.insert(0, remaining.substring(remaining.length - 2));
      remaining = remaining.substring(0, remaining.length - 2);
    }
    if (remaining.isNotEmpty) groups.insert(0, remaining);

    return '${groups.join(',')},$lastThree$decimal';
  }

  static bool _hasValidGrouping(String value) {
    if (!value.contains(',')) return _plainNumber.hasMatch(value);
    return _westernGrouping.hasMatch(value) || _indianGrouping.hasMatch(value);
  }
}
