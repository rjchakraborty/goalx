class ConversationFactsExtractor {
  const ConversationFactsExtractor();

  /// Extracts stable, time-aware facts from a user utterance.
  ///
  /// Returns a map suitable for merging into ConversationContext.collectedData.
  ///
  /// Notes:
  /// - If the user provides only an age, we store `age_reported` + `age_reported_at`
  ///   and an estimated `birth_year_estimate` based on the current year.
  /// - If the user provides a birth year, we store `birth_year` (stronger signal).
  /// - If the user provides a full DOB, we store `dob` as `yyyy-MM-dd` (strongest).
  Map<String, dynamic> extractFactsFromUserMessage(
    String messageText, {
    required DateTime now,
  }) {
    final text = messageText.trim();
    if (text.isEmpty) return <String, dynamic>{};

    final updates = <String, dynamic>{};

    // 1) Try to extract explicit DOB first (strongest).
    final dob = _extractDob(text);
    if (dob != null) {
      updates['dob'] = _formatDate(dob);
      updates['birth_year'] = dob.year;
      updates['dob_reported_at'] = now.toIso8601String();
      return updates;
    }

    // 2) Extract birth year.
    final birthYear = _extractBirthYear(text);
    if (birthYear != null) {
      updates['birth_year'] = birthYear;
      updates['birth_year_reported_at'] = now.toIso8601String();
      return updates;
    }

    // 3) Extract age.
    final age = _extractAge(text);
    if (age != null) {
      updates['age_reported'] = age;
      updates['age_reported_at'] = now.toIso8601String();
      updates['birth_year_estimate'] = now.year - age;
      return updates;
    }

    return updates;
  }

  DateTime? _extractDob(String text) {
    // yyyy-mm-dd
    final iso =
        RegExp(r'\b(19\d{2}|20\d{2})-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])\b');
    final isoMatch = iso.firstMatch(text);
    if (isoMatch != null) {
      try {
        return DateTime.parse(isoMatch.group(0)!);
      } catch (_) {
        // ignore
      }
    }

    // dd/mm/yyyy or dd-mm-yyyy
    final dmy = RegExp(
        r'\b(0[1-9]|[12]\d|3[01])[\/-](0[1-9]|1[0-2])[\/-]((?:19\d{2})|(?:20\d{2}))\b');
    final dmyMatch = dmy.firstMatch(text);
    if (dmyMatch != null) {
      try {
        final day = int.parse(dmyMatch.group(1)!);
        final month = int.parse(dmyMatch.group(2)!);
        final year = int.parse(dmyMatch.group(3)!);
        final dt = DateTime(year, month, day);
        // Basic sanity: DateTime will normalize invalid dates; verify it round-trips.
        if (dt.year == year && dt.month == month && dt.day == day) {
          return dt;
        }
      } catch (_) {
        // ignore
      }
    }

    return null;
  }

  int? _extractBirthYear(String text) {
    final lower = text.toLowerCase();

    // Examples: "born in 1994", "birth year 1994", "dob year 1994".
    final by =
        RegExp(r'\b(born\s+in|birth\s+year|dob\s+year)\s*(19\d{2}|20\d{2})\b');
    final match = by.firstMatch(lower);
    if (match != null) {
      final year = int.tryParse(match.group(2) ?? '');
      if (year == null) return null;
      if (year < 1900) return null;
      return year;
    }

    // Fallback: if the message is explicitly about birthyear and contains a year.
    if (lower.contains('birth') || lower.contains('born')) {
      final anyYear = RegExp(r'\b(19\d{2}|20\d{2})\b').firstMatch(lower);
      if (anyYear != null) {
        final year = int.tryParse(anyYear.group(1) ?? '');
        if (year == null) return null;
        if (year < 1900) return null;
        return year;
      }
    }

    return null;
  }

  int? _extractAge(String text) {
    final lower = text.toLowerCase();

    // Common patterns: "I'm 28", "I am 28", "my age is 28", "28 years old".
    final patterns = <RegExp>[
      RegExp(r"\b(i\s*am|i'm|im|my\s+age\s+is)\s*(\d{1,3})\b"),
      RegExp(r"\b(\d{1,3})\s*(years\s*old|yrs\s*old|yo)\b"),
      RegExp(r"\bage\s*[:=]?\s*(\d{1,3})\b"),
    ];

    for (final re in patterns) {
      final match = re.firstMatch(lower);
      if (match == null) continue;

      final raw = match.groupCount >= 2 ? match.group(2) : match.group(1);
      final value = int.tryParse(raw ?? '');
      if (value == null) continue;
      if (value < 10 || value > 120) continue;
      return value;
    }

    return null;
  }

  String _formatDate(DateTime date) {
    final mm = date.month.toString().padLeft(2, '0');
    final dd = date.day.toString().padLeft(2, '0');
    return '${date.year}-$mm-$dd';
  }
}
