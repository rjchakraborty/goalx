class ConversationFinancialFactsExtractor {
  const ConversationFinancialFactsExtractor();

  Map<String, dynamic> extractFactsFromUserMessage(
    String messageText, {
    required DateTime now,
    String? lastBotMessage,
  }) {
    final text = messageText.trim();
    if (text.isEmpty) return <String, dynamic>{};

    final intent = _inferIntent(lastBotMessage ?? '');
    final updates = <String, dynamic>{};

    // Percent based (savings rate).
    final pct = _extractPercent(text);
    if (pct != null &&
        (intent == _FinancialIntent.savingsRate ||
            _containsAny(text, const ['save', 'saving', '%']))) {
      updates['savings_rate_percent'] = pct;
      updates['savings_rate_reported_at'] = now.toIso8601String();
      return updates;
    }

    final amount = _extractInrAmount(text);
    if (amount == null) return updates;

    // Prefer question-driven assignment: if bot asked income/expenses/investment and user replies with a number.
    switch (intent) {
      case _FinancialIntent.monthlyIncome:
        updates['monthly_income'] = amount;
        updates['monthly_income_reported_at'] = now.toIso8601String();
        return updates;
      case _FinancialIntent.monthlyExpenses:
        updates['monthly_expenses'] = amount;
        updates['monthly_expenses_reported_at'] = now.toIso8601String();
        return updates;
      case _FinancialIntent.investedAmount:
        updates['invested_amount'] = amount;
        updates['invested_amount_reported_at'] = now.toIso8601String();
        return updates;
      case _FinancialIntent.sipAmount:
        updates['monthly_investment'] = amount;
        updates['monthly_investment_reported_at'] = now.toIso8601String();
        return updates;
      case _FinancialIntent.savingsRate:
        // already handled
        break;
      case _FinancialIntent.unknown:
        break;
    }

    // Keyword-driven fallback assignment.
    final lower = text.toLowerCase();
    if (_containsAny(
        lower, const ['income', 'salary', 'take home', 'take-home'])) {
      updates['monthly_income'] = amount;
      updates['monthly_income_reported_at'] = now.toIso8601String();
      return updates;
    }

    if (_containsAny(lower, const ['expense', 'spend', 'spending'])) {
      updates['monthly_expenses'] = amount;
      updates['monthly_expenses_reported_at'] = now.toIso8601String();
      return updates;
    }

    if (_containsAny(lower, const [
      'invest',
      'invested',
      'portfolio',
      'mutual',
      'stock',
      'equity'
    ])) {
      updates['invested_amount'] = amount;
      updates['invested_amount_reported_at'] = now.toIso8601String();
      return updates;
    }

    return updates;
  }

  _FinancialIntent _inferIntent(String lastBotMessage) {
    final lower = lastBotMessage.toLowerCase();
    final hasMonthly = lower.contains('monthly') ||
        lower.contains('/mo') ||
        lower.contains('per month');

    if (hasMonthly &&
        (lower.contains('income') ||
            lower.contains('salary') ||
            lower.contains('take-home') ||
            lower.contains('take home'))) {
      return _FinancialIntent.monthlyIncome;
    }

    if (hasMonthly &&
        (lower.contains('expense') ||
            lower.contains('spend') ||
            lower.contains('spending'))) {
      return _FinancialIntent.monthlyExpenses;
    }

    if (lower.contains('sip') || (hasMonthly && lower.contains('invest'))) {
      return _FinancialIntent.sipAmount;
    }

    if (lower.contains('invested') ||
        lower.contains('investments') ||
        lower.contains('portfolio')) {
      return _FinancialIntent.investedAmount;
    }

    if (lower.contains('%') &&
        (lower.contains('save') || lower.contains('savings'))) {
      return _FinancialIntent.savingsRate;
    }

    return _FinancialIntent.unknown;
  }

  int? _extractPercent(String text) {
    final match = RegExp(r'\b(\d{1,2})\s*%\b').firstMatch(text);
    if (match == null) return null;
    final value = int.tryParse(match.group(1) ?? '');
    if (value == null) return null;
    if (value < 0 || value > 100) return null;
    return value;
  }

  int? _extractInrAmount(String text) {
    var raw = text.toLowerCase();
    raw = raw.replaceAll(',', '');
    raw = raw.replaceAll('₹', '');

    // Examples:
    // - 80000
    // - 80k / 80 k
    // - 1l / 1L / 1 lakh / 1 lac
    // - 2.5l
    final re = RegExp(r'\b(\d+(?:\.\d+)?)\s*(k|l|lac|lakh|cr|crore)?\b');
    final match = re.firstMatch(raw);
    if (match == null) return null;

    final number = double.tryParse(match.group(1) ?? '');
    if (number == null) return null;

    final unit = (match.group(2) ?? '').trim();
    double multiplier = 1;

    switch (unit) {
      case 'k':
        multiplier = 1000;
        break;
      case 'l':
      case 'lac':
      case 'lakh':
        multiplier = 100000;
        break;
      case 'cr':
      case 'crore':
        multiplier = 10000000;
        break;
      default:
        multiplier = 1;
    }

    final value = (number * multiplier).round();
    if (value <= 0) return null;
    return value;
  }

  bool _containsAny(String haystack, List<String> needles) {
    final lower = haystack.toLowerCase();
    for (final n in needles) {
      if (lower.contains(n)) return true;
    }
    return false;
  }
}

enum _FinancialIntent {
  monthlyIncome,
  monthlyExpenses,
  investedAmount,
  sipAmount,
  savingsRate,
  unknown,
}
