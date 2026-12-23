class SensitiveFinancialDataDetector {
  const SensitiveFinancialDataDetector();

  static final RegExp _pan = RegExp(
    r'\b[A-Z]{5}[0-9]{4}[A-Z]\b',
    caseSensitive: false,
  );
  static final RegExp _aadhaar = RegExp(
    r'\b[2-9][0-9]{3}[ -]?[0-9]{4}[ -]?[0-9]{4}\b',
  );
  static final RegExp _indianPhone = RegExp(
    r'(?<![0-9])(?:\+?91[ -]?)?[6-9][0-9]{9}(?![0-9])',
  );
  static final RegExp _accountNumber = RegExp(
    r'\b(?:bank account|account number|account no|acct|a/c)\b.{0,24}\b[0-9]{9,18}\b',
    caseSensitive: false,
  );
  static final RegExp _secret = RegExp(
    r'\b(?:otp|upi[ -]?pin|pin|password|cvv)\b\s*(?:is|:|-)?\s*[A-Z0-9]{3,}',
    caseSensitive: false,
  );
  static final RegExp _cardCandidate = RegExp(
    r'(?<![0-9])(?:[0-9][ -]?){13,19}(?![0-9])',
  );

  bool containsSensitiveData(String input) {
    return _pan.hasMatch(input) ||
        _aadhaar.hasMatch(input) ||
        _indianPhone.hasMatch(input) ||
        _accountNumber.hasMatch(input) ||
        _secret.hasMatch(input) ||
        _containsValidCardNumber(input);
  }

  bool _containsValidCardNumber(String input) {
    for (final match in _cardCandidate.allMatches(input)) {
      final digits = match.group(0)!.replaceAll(RegExp(r'[^0-9]'), '');
      if (_passesLuhn(digits)) return true;
    }
    return false;
  }

  bool _passesLuhn(String digits) {
    if (digits.length < 13 || digits.length > 19) return false;

    var sum = 0;
    var doubleNext = false;
    for (var index = digits.length - 1; index >= 0; index--) {
      var value = digits.codeUnitAt(index) - 0x30;
      if (doubleNext) {
        value *= 2;
        if (value > 9) value -= 9;
      }
      sum += value;
      doubleNext = !doubleNext;
    }
    return sum % 10 == 0;
  }
}
