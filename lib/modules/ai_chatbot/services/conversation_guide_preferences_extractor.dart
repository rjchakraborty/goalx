class ConversationGuidePreferencesExtractor {
  const ConversationGuidePreferencesExtractor();

  /// Extracts only preferences the user states explicitly. The guide must not
  /// infer personality, risk tolerance, or private attributes from casual chat.
  Map<String, String> extractFromUserMessage(String messageText) {
    final text = messageText.trim();
    if (text.isEmpty) return const <String, String>{};

    final lower = text.toLowerCase().replaceAll('’', "'");
    final updates = <String, String>{};

    final preferredName = _extractPreferredName(text);
    if (preferredName != null) updates['preferred_name'] = preferredName;

    if (_containsAny(lower, const [
      'reply in hinglish',
      'speak in hinglish',
      'hinglish mein',
      'hinglish me',
    ])) {
      updates['language'] = 'Hinglish';
    } else if (_containsAny(lower, const [
      'reply in hindi',
      'speak in hindi',
      'hindi mein',
      'hindi me',
    ])) {
      updates['language'] = 'Hindi';
    } else if (_containsAny(lower, const [
      'reply in english',
      'speak in english',
      'english mein',
      'english me',
    ])) {
      updates['language'] = 'English';
    }

    if (_containsAny(lower, const [
      'keep it short',
      'short answers',
      'be concise',
      'brief answers',
    ])) {
      updates['detail_level'] = 'Concise';
    } else if (_containsAny(lower, const [
      'explain in detail',
      'detailed answers',
      'go deep',
      'deep explanation',
    ])) {
      updates['detail_level'] = 'Detailed';
    } else if (_containsAny(lower, const [
      'step by step',
      'step-by-step',
      'keep it simple',
      'explain simply',
    ])) {
      updates['detail_level'] = 'Simple steps';
    }

    if (_containsAny(lower, const [
      'be direct',
      'be blunt',
      'straight answer',
      'no sugarcoating',
      'no sugar-coating',
    ])) {
      updates['coaching_style'] = 'Direct';
    } else if (_containsAny(lower, const [
      'be gentle',
      'gentle guidance',
      'go easy on me',
    ])) {
      updates['coaching_style'] = 'Gentle';
    }

    if (_containsAny(lower, const [
      "i'm a beginner",
      'i am a beginner',
      "i'm new to finance",
      'i am new to finance',
      'finance beginner',
    ])) {
      updates['experience_level'] = 'Beginner';
    } else if (_containsAny(lower, const [
      "i'm experienced",
      'i am experienced',
      'advanced investor',
      'experienced investor',
    ])) {
      updates['experience_level'] = 'Experienced';
    }

    final focus = _extractPrimaryFocus(lower);
    if (focus != null) updates['primary_focus'] = focus;

    return updates;
  }

  String? _extractPreferredName(String text) {
    final match = RegExp(
      r"\b(?:call me|my name is)\s+([A-Za-z][A-Za-z '-]{0,38}[A-Za-z])(?:[,.!]|$)",
      caseSensitive: false,
    ).firstMatch(text);
    final raw = match?.group(1)?.trim();
    if (raw == null || raw.length < 2 || raw.split(RegExp(r'\s+')).length > 4) {
      return null;
    }
    return raw
        .split(RegExp(r'\s+'))
        .map((part) => part.isEmpty
            ? part
            : '${part[0].toUpperCase()}${part.substring(1).toLowerCase()}')
        .join(' ');
  }

  String? _extractPrimaryFocus(String lower) {
    final explicitlyPrimary = _containsAny(lower, const [
      'my main goal',
      'my primary goal',
      'my priority',
      'i want to focus on',
    ]);
    if (!explicitlyPrimary) return null;

    if (_containsAny(lower, const ['emergency fund', 'rainy day'])) {
      return 'Emergency fund';
    }
    if (_containsAny(lower, const ['debt free', 'debt-free', 'pay off debt'])) {
      return 'Debt freedom';
    }
    if (_containsAny(
        lower, const ['financial independence', 'fire', 'retire'])) {
      return 'Financial independence';
    }
    if (_containsAny(lower, const ['buy a home', 'home purchase', 'house'])) {
      return 'Home purchase';
    }
    if (_containsAny(lower, const ['invest', 'wealth'])) {
      return 'Long-term investing';
    }
    if (_containsAny(lower, const ['education', 'college'])) {
      return 'Education';
    }
    return null;
  }

  bool _containsAny(String haystack, List<String> needles) {
    return needles.any(haystack.contains);
  }
}
