import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

/// Result of fuzzy-matching a user query against live snapshot records.
sealed class SnapshotEntityMatch<T> {
  const SnapshotEntityMatch();
}

class UniqueMatch<T> extends SnapshotEntityMatch<T> {
  const UniqueMatch(this.record);
  final T record;
}

class AmbiguousMatch<T> extends SnapshotEntityMatch<T> {
  const AmbiguousMatch(this.candidates);
  final List<T> candidates;
}

class NoMatch<T> extends SnapshotEntityMatch<T> {
  const NoMatch();
}

/// Extracted step-up parameters or an explicit unsupported-constraint note.
class StepUpParseResult {
  const StepUpParseResult({
    this.percent,
    this.intervalMonths,
    this.requestedFlat = false,
    this.unsupportedConstraint,
  });

  final double? percent;
  final int? intervalMonths;
  final bool requestedFlat;
  final String? unsupportedConstraint;

  bool get hasUnsupported => unsupportedConstraint != null;
  bool get isComplete => percent != null && intervalMonths != null;
}

/// Deterministic parsers for Indian amounts, dates, durations, recurrences,
/// step-up constraints, account types, and snapshot entity resolution.
class SaraSlotParsers {
  const SaraSlotParsers._();

  static const Map<String, int> _monthMap = <String, int>{
    'jan': 1,
    'january': 1,
    'feb': 2,
    'february': 2,
    'mar': 3,
    'march': 3,
    'apr': 4,
    'april': 4,
    'may': 5,
    'jun': 6,
    'june': 6,
    'jul': 7,
    'july': 7,
    'aug': 8,
    'august': 8,
    'sep': 9,
    'sept': 9,
    'september': 9,
    'oct': 10,
    'october': 10,
    'nov': 11,
    'november': 11,
    'dec': 12,
    'december': 12,
  };

  /// Extracts a positive finite Indian or standard amount (e.g. `₹5,000`, `5k`,
  /// `1.5 lakh`, `2.5L`, `1 cr`, `2 hazaar`), ignoring percentage tokens.
  static double? extractIndianAmount(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'\b\d+(?:\.\d+)?\s*%'), ' ')
        .replaceAll(RegExp(r'\bhazaar\b', caseSensitive: false), 'k')
        .replaceAll(RegExp(r'\bhazar\b', caseSensitive: false), 'k')
        .replaceAll(RegExp(r'\blacs\b', caseSensitive: false), 'lakh')
        .replaceAll(RegExp(r'\bcrores?\b', caseSensitive: false), 'cr');

    final currencyFirst = RegExp(
      r'(?:₹|rs\.?|inr|\$)?\s*([0-9]+(?:,[0-9]+)*(?:\.[0-9]+)?)\s*(k|thousand|l|lac|lakh|lakhs|m|million|cr|b|bn|billion)?\b',
      caseSensitive: false,
    );

    // Prefer matches explicitly marked with currency or magnitude suffixes.
    double? firstPlain;
    for (final match in currencyFirst.allMatches(cleaned)) {
      final rawMatch = match.group(0) ?? '';
      final numberPart = match.group(1) ?? '';
      final suffix = match.group(2) ?? '';
      final candidate = '$numberPart${suffix.isEmpty ? '' : ' $suffix'}';
      final parsed = CompactAmountParser.parse(candidate);
      if (parsed == null || !parsed.isFinite || parsed <= 0) continue;

      final hasExplicitMarker = suffix.isNotEmpty ||
          rawMatch.contains('₹') ||
          RegExp(r'\b(?:rs\.?|inr|\$)', caseSensitive: false)
              .hasMatch(rawMatch);
      if (hasExplicitMarker) return parsed;
      firstPlain ??= parsed;
    }
    return firstPlain;
  }

  /// Extracts a normalized `yyyy-MM-dd` date from ISO, relative, or named dates.
  static String? extractDate(String text, {required DateTime now}) {
    final lower = text.toLowerCase();

    final isoMatch = RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b').firstMatch(text);
    if (isoMatch != null) {
      final y = int.parse(isoMatch.group(1)!);
      final m = int.parse(isoMatch.group(2)!);
      final d = int.parse(isoMatch.group(3)!);
      if (_isValidDate(y, m, d)) {
        return _formatDate(DateTime(y, m, d));
      }
    }

    final dmyMatch =
        RegExp(r'\b(\d{1,2})[/-](\d{1,2})[/-](\d{4})\b').firstMatch(text);
    if (dmyMatch != null) {
      final d = int.parse(dmyMatch.group(1)!);
      final m = int.parse(dmyMatch.group(2)!);
      final y = int.parse(dmyMatch.group(3)!);
      if (_isValidDate(y, m, d)) {
        return _formatDate(DateTime(y, m, d));
      }
    }

    final dayMonthYear = RegExp(
      r'\b(\d{1,2})(?:st|nd|rd|th)?\s+([a-z]{3,9})[,\s]+(\d{4})\b',
      caseSensitive: false,
    ).firstMatch(lower);
    if (dayMonthYear != null) {
      final d = int.parse(dayMonthYear.group(1)!);
      final m = _monthMap[dayMonthYear.group(2)!];
      final y = int.parse(dayMonthYear.group(3)!);
      if (m != null && _isValidDate(y, m, d)) {
        return _formatDate(DateTime(y, m, d));
      }
    }

    final monthDayYear = RegExp(
      r'\b([a-z]{3,9})\s+(\d{1,2})(?:st|nd|rd|th)?[,\s]+(\d{4})\b',
      caseSensitive: false,
    ).firstMatch(lower);
    if (monthDayYear != null) {
      final m = _monthMap[monthDayYear.group(1)!];
      final d = int.parse(monthDayYear.group(2)!);
      final y = int.parse(monthDayYear.group(3)!);
      if (m != null && _isValidDate(y, m, d)) {
        return _formatDate(DateTime(y, m, d));
      }
    }

    final today = DateTime(now.year, now.month, now.day);
    if (RegExp(r'\b(?:today|aaj)\b', caseSensitive: false).hasMatch(lower)) {
      return _formatDate(today);
    }
    if (RegExp(r'\b(?:tomorrow|agla din)\b', caseSensitive: false)
        .hasMatch(lower)) {
      return _formatDate(today.add(const Duration(days: 1)));
    }
    if (RegExp(r'\byesterday\b', caseSensitive: false).hasMatch(lower)) {
      return _formatDate(today.subtract(const Duration(days: 1)));
    }
    if (RegExp(r'\bkal\b', caseSensitive: false).hasMatch(lower)) {
      // Context-dependent in Hinglish: past-tense hints mean yesterday; otherwise tomorrow.
      final pastHint = RegExp(
        r'\b(?:spent|paid|added|deposited|withdrew|tha|kiya|diya|liya)\b',
        caseSensitive: false,
      ).hasMatch(lower);
      return _formatDate(
        pastHint
            ? today.subtract(const Duration(days: 1))
            : today.add(const Duration(days: 1)),
      );
    }
    if (RegExp(r'\b(?:next month|agle mahine|agla mahina)\b',
            caseSensitive: false)
        .hasMatch(lower)) {
      final nextMonth = DateTime(today.year, today.month + 1, 1);
      return _formatDate(nextMonth);
    }
    if (RegExp(r'\b(?:next week|agle hafte)\b', caseSensitive: false)
        .hasMatch(lower)) {
      return _formatDate(today.add(const Duration(days: 7)));
    }
    if (RegExp(r'\b(?:next year|agle saal)\b', caseSensitive: false)
        .hasMatch(lower)) {
      return _formatDate(DateTime(today.year + 1, 1, 1));
    }

    return null;
  }

  /// Extracts a duration in months or installment count from phrases like
  /// `for 24 months`, `for 3 years`, or `12 installments`.
  static ({int? months, int? installmentCount}) extractDurationOrCount(
    String text,
  ) {
    final lower = text.toLowerCase();
    final yearMatch = RegExp(
      r'\b(?:for\s+)?(\d{1,3})\s*(?:years?|yrs?|saal)\b',
    ).firstMatch(lower);
    if (yearMatch != null) {
      final years = int.parse(yearMatch.group(1)!);
      if (years > 0 && years <= 100) {
        return (months: years * 12, installmentCount: null);
      }
    }

    final monthMatch = RegExp(
      r'\b(?:for\s+)?(\d{1,4})\s*(?:months?|mos?|mahine|mahina)\b',
    ).firstMatch(lower);
    if (monthMatch != null) {
      final months = int.parse(monthMatch.group(1)!);
      if (months > 0 && months <= 1200) {
        return (months: months, installmentCount: null);
      }
    }

    final countMatch = RegExp(
      r'\b(\d{1,4})\s*(?:installments?|contributions?|cycles?|times?|payments?|kiste?n?)\b',
    ).firstMatch(lower);
    if (countMatch != null) {
      final count = int.parse(countMatch.group(1)!);
      if (count > 0 && count <= 10000) {
        return (months: null, installmentCount: count);
      }
    }

    return (months: null, installmentCount: null);
  }

  /// Maps English and Hinglish cadence phrases to GoalX recurrence frequencies.
  static String? extractRecurrenceFrequency(String text) {
    final lower = text.toLowerCase();
    if (RegExp(r'\b(?:daily|every\s+day|roz|rozana|har\s+din)\b')
        .hasMatch(lower)) {
      return 'daily';
    }
    if (RegExp(r'\b(?:weekly|every\s+week|hafte|har\s+hafte)\b')
        .hasMatch(lower)) {
      return 'weekly';
    }
    if (RegExp(
      r'\b(?:half[- ]?yearly|semi[- ]?annual|every\s+6\s+months?|chhah\s+mahine)\b',
    ).hasMatch(lower)) {
      return 'halfYearly';
    }
    if (RegExp(r'\b(?:quarterly|every\s+quarter|every\s+3\s+months?|timahi)\b')
        .hasMatch(lower)) {
      return 'quarterly';
    }
    if (RegExp(
      r'\b(?:yearly|annual|annually|every\s+year|per\s+year|har\s+saal|saalana)\b',
    ).hasMatch(lower)) {
      return 'yearly';
    }
    if (RegExp(
      r'\b(?:monthly|every\s+month|per\s+month|har\s+mahine|mahine)\b',
    ).hasMatch(lower)) {
      return 'monthly';
    }
    return null;
  }

  /// Extracts percentage step-up rules and flags unsupported step-up variants.
  static StepUpParseResult extractStepUp(String text) {
    final lower = text.toLowerCase();

    if (RegExp(r'\b(?:flat|no\s+step[- ]?up|without\s+step[- ]?up|fixed\s+contribution)\b')
        .hasMatch(lower)) {
      return const StepUpParseResult(requestedFlat: true);
    }

    final mentionsStepUp = RegExp(
      r'\b(?:step[- ]?up|top[- ]?up|increase(?:\s+(?:my|the|by))?|grow(?:th)?|badha)\b',
    ).hasMatch(lower);

    if (!mentionsStepUp && !lower.contains('%')) {
      return const StepUpParseResult();
    }

    // Unsupported constraints per GoalX contract: fixed rupee step-up, caps,
    // custom first-increase dates, or salary-triggered increases.
    if (RegExp(
      r'\b(?:salary\s+(?:hike|appraisal|increase)|when\s+(?:my\s+)?salary|'
      r'cap(?:ped)?\s+at|maximum\s+contribution|custom\s+increase\s+date)\b',
    ).hasMatch(lower)) {
      return const StepUpParseResult(
        unsupportedConstraint:
            'Salary-triggered increases, contribution caps, and custom first-increase dates are not supported. Only a fixed percentage step-up every month or every year (anchored to the first contribution date) is supported.',
      );
    }
    if (mentionsStepUp &&
        !lower.contains('%') &&
        RegExp(r'(?:increase|step[- ]?up|top[- ]?up).{0,25}(?:₹|rs\.?|inr|\b\d{3,}\b)')
            .hasMatch(lower)) {
      return const StepUpParseResult(
        unsupportedConstraint:
            'Fixed-amount step-ups are not supported in GoalX. Only percentage increases (0.01%–100%) every month or every year are supported.',
      );
    }

    double? percent;
    final pctMatch = RegExp(r'(\d+(?:\.\d+)?)\s*%').firstMatch(lower);
    if (pctMatch != null) {
      final parsed = double.tryParse(pctMatch.group(1)!);
      if (parsed != null && parsed >= 0.01 && parsed <= 100.0) {
        percent = parsed;
      }
    }

    int? intervalMonths;
    if (RegExp(
      r'\b(?:every\s+year|yearly|annual|annually|har\s+saal|per\s+year)\b',
    ).hasMatch(lower)) {
      intervalMonths = 12;
    } else if (RegExp(
      r'\b(?:every\s+month|monthly|har\s+mahine|per\s+month)\b',
    ).hasMatch(lower) &&
        mentionsStepUp) {
      intervalMonths = 1;
    }

    if (mentionsStepUp &&
        intervalMonths == null &&
        RegExp(r'\b(?:every\s+(?:quarter|6\s+months?|2\s+years?)|quarterly|half[- ]?yearly)\b')
            .hasMatch(lower)) {
      return const StepUpParseResult(
        unsupportedConstraint:
            'Step-up intervals are limited to monthly (every 1 month) or yearly (every 12 months).',
      );
    }

    return StepUpParseResult(percent: percent, intervalMonths: intervalMonths);
  }

  /// Extracts a GoalX `AccountType` wire name from natural phrasing.
  static String? extractAccountType(String text) {
    final lower = text.toLowerCase();
    if (RegExp(r'\b(?:mutual\s+fund|mf|sip\s+account|equity\s+fund)\b')
        .hasMatch(lower)) {
      return AccountType.mutualFund.name;
    }
    if (RegExp(r'\b(?:fixed\s+deposit|fd|term\s+deposit)\b').hasMatch(lower)) {
      return AccountType.fixedDeposit.name;
    }
    if (RegExp(r'\b(?:piggy\s*bank|cash\s*jar|gulak|gullak)\b')
        .hasMatch(lower)) {
      return AccountType.piggyBank.name;
    }
    if (RegExp(r'\b(?:bank|savings(?:\s+account)?|checking|salary\s+account)\b')
        .hasMatch(lower)) {
      return AccountType.bankSavings.name;
    }
    if (RegExp(r'\bother\b').hasMatch(lower)) {
      return AccountType.other.name;
    }
    return null;
  }

  /// Resolves a goal from [snapshot] by exact or boundary-aware title match.
  static SnapshotEntityMatch<SavingsGoal> resolveGoalFromSnapshot(
    SaraFinanceSnapshot snapshot,
    String query, {
    bool includeArchived = false,
  }) {
    final active = snapshot.goals
        .where((g) => g.deletedAt == null && (includeArchived || !g.archived))
        .toList(growable: false);
    return _resolveByLabel<SavingsGoal>(
      candidates: active,
      labelOf: (g) => g.title ?? '',
      query: query,
    );
  }

  /// Resolves an account from [snapshot] by exact or boundary-aware name match.
  static SnapshotEntityMatch<Account> resolveAccountFromSnapshot(
    SaraFinanceSnapshot snapshot,
    String query, {
    bool includeArchived = false,
  }) {
    final active = snapshot.accounts
        .where((a) => a.deletedAt == null && (includeArchived || !a.archived))
        .toList(growable: false);
    return _resolveByLabel<Account>(
      candidates: active,
      labelOf: (a) => a.name,
      query: query,
    );
  }

  static SnapshotEntityMatch<T> _resolveByLabel<T>({
    required List<T> candidates,
    required String Function(T) labelOf,
    required String query,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || candidates.isEmpty) return NoMatch<T>();

    final lowerQuery = trimmed.toLowerCase();
    // 1. Exact case-insensitive match (e.g. when user replied directly with name).
    final exactMatches = candidates
        .where((c) => labelOf(c).trim().toLowerCase() == lowerQuery)
        .toList(growable: false);
    if (exactMatches.length == 1) return UniqueMatch<T>(exactMatches.single);
    if (exactMatches.length > 1) return AmbiguousMatch<T>(exactMatches);

    // 2. Boundary-aware label contained inside natural-language query.
    final boundaryMatches = <T>[];
    for (final candidate in candidates) {
      final label = labelOf(candidate).trim();
      if (label.isEmpty) continue;
      final pattern = RegExp(
        r'(^|[^\p{L}\p{N}_])' + RegExp.escape(label) + r'($|[^\p{L}\p{N}_])',
        caseSensitive: false,
        unicode: true,
      );
      if (pattern.hasMatch(trimmed)) {
        boundaryMatches.add(candidate);
      }
    }
    if (boundaryMatches.length == 1) {
      return UniqueMatch<T>(boundaryMatches.single);
    }
    if (boundaryMatches.length > 1) {
      return AmbiguousMatch<T>(boundaryMatches);
    }

    // 3. Token overlap fallback for partial or multi-word matches without guessing on ties.
    final queryTokens = _tokens(lowerQuery);
    if (queryTokens.isEmpty) return NoMatch<T>();
    final scored = <(T, int)>[];
    for (final candidate in candidates) {
      final labelTokens = _tokens(labelOf(candidate).toLowerCase());
      if (labelTokens.isEmpty) continue;
      final overlap = queryTokens.intersection(labelTokens).length;
      if (overlap > 0 &&
          (overlap == labelTokens.length || overlap == queryTokens.length)) {
        scored.add((candidate, overlap));
      }
    }
    if (scored.length == 1) return UniqueMatch<T>(scored.single.$1);
    if (scored.length > 1) {
      return AmbiguousMatch<T>(scored.map((e) => e.$1).toList(growable: false));
    }

    return NoMatch<T>();
  }

  static Set<String> _tokens(String input) => RegExp(r'[\p{L}\p{N}]+', unicode: true)
      .allMatches(input)
      .map((m) => m.group(0)!)
      .where((t) => t.length >= 2)
      .toSet();

  static bool _isValidDate(int year, int month, int day) {
    if (year < 1900 || year > 2200 || month < 1 || month > 12 || day < 1) {
      return false;
    }
    final parsed = DateTime(year, month, day);
    return parsed.year == year && parsed.month == month && parsed.day == day;
  }

  static String _formatDate(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-'
      '${dt.month.toString().padLeft(2, '0')}-'
      '${dt.day.toString().padLeft(2, '0')}';
}
