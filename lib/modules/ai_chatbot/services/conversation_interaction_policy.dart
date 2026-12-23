enum ConversationInputKind {
  freeText,
  money,
  percentage,
  date,
  duration,
  yesNo,
}

class ConversationInteractionPolicy {
  const ConversationInteractionPolicy({
    required this.inputKind,
    required this.hintText,
    required this.question,
    required this.allowQuickReplies,
    required this.isHinglish,
  });

  final ConversationInputKind inputKind;
  final String hintText;
  final String question;
  final bool allowQuickReplies;
  final bool isHinglish;

  bool get hasQuestion => question.isNotEmpty;
}

/// Derives small UI affordances from the exact current assistant question.
///
/// This service is intentionally deterministic and local. It never calls AI,
/// spends allowance, persists data, or executes a financial action.
class ConversationInteractionPolicyService {
  const ConversationInteractionPolicyService();

  ConversationInteractionPolicy build({
    required String lastBotMessage,
    required Map<String, dynamic> memorySnapshot,
    bool hasPendingFinancialAction = false,
  }) {
    final profile = _guideProfile(memorySnapshot);
    final isHinglish =
        (profile['language'] ?? '').toLowerCase().contains('hinglish');

    if (hasPendingFinancialAction) {
      return ConversationInteractionPolicy(
        inputKind: ConversationInputKind.freeText,
        hintText: isHinglish
            ? 'Pehle proposed action review karein...'
            : 'Review the proposed action above...',
        question: '',
        allowQuickReplies: false,
        isHinglish: isHinglish,
      );
    }

    final question = _latestQuestion(lastBotMessage);
    if (question.isEmpty) {
      return ConversationInteractionPolicy(
        inputKind: ConversationInputKind.freeText,
        hintText: isHinglish
            ? 'Apne money goal ke baare mein poochhein...'
            : 'Ask about your money goal...',
        question: '',
        allowQuickReplies: false,
        isHinglish: isHinglish,
      );
    }

    final lower = question.toLowerCase();
    final inputKind = _inputKind(lower);

    return ConversationInteractionPolicy(
      inputKind: inputKind,
      hintText: _hint(inputKind, isHinglish),
      question: question,
      allowQuickReplies: true,
      isHinglish: isHinglish,
    );
  }

  ConversationInputKind _inputKind(String lower) {
    if (RegExp(
      r'\b(how often|how frequently|(?:what|which) frequency|kitni baar)\b|'
      r'(?:monthly|yearly|annually)\s+or\s+(?:monthly|yearly|annually)|कितनी बार',
    ).hasMatch(lower)) {
      return ConversationInputKind.freeText;
    }
    if (_containsAny(lower,
        const ['%', 'percent', 'percentage', 'interest rate', 'return rate'])) {
      return ConversationInputKind.percentage;
    }
    if (_containsAny(lower, const [
      'income',
      'salary',
      'expense',
      'spend',
      'rent',
      'emi',
      'amount',
      'corpus',
      'budget',
      'save each',
      'invest each',
      '₹',
      'rupee',
      'kitna',
    ])) {
      return ConversationInputKind.money;
    }
    if (_containsAny(lower, const [
      'which date',
      'what date',
      'target date',
      'deadline',
      'by when',
      'kab tak',
    ])) {
      return ConversationInputKind.date;
    }
    if (_containsAny(lower, const [
      'how many years',
      'how many months',
      'how long',
      'time horizon',
      'kitne saal',
      'kitne mahine',
    ])) {
      return ConversationInputKind.duration;
    }
    if (RegExp(
      r'^(do|does|did|are|is|was|were|can|could|would|will|have|has|shall|should)\b',
    ).hasMatch(lower)) {
      return ConversationInputKind.yesNo;
    }
    return ConversationInputKind.freeText;
  }

  String _hint(ConversationInputKind kind, bool isHinglish) {
    if (isHinglish) {
      switch (kind) {
        case ConversationInputKind.money:
          return 'Approx amount likhein, jaise ₹25,000...';
        case ConversationInputKind.percentage:
          return 'Approx percentage likhein...';
        case ConversationInputKind.date:
          return 'Target date ya month likhein...';
        case ConversationInputKind.duration:
          return 'Time period likhein...';
        case ConversationInputKind.yesNo:
          return 'Haan, nahi, ya thoda context...';
        case ConversationInputKind.freeText:
          return 'Apna answer likhein...';
      }
    }
    switch (kind) {
      case ConversationInputKind.money:
        return 'Enter an approximate amount, e.g. ₹25,000...';
      case ConversationInputKind.percentage:
        return 'Enter an approximate percentage...';
      case ConversationInputKind.date:
        return 'Enter a target date or month...';
      case ConversationInputKind.duration:
        return 'Enter a time period...';
      case ConversationInputKind.yesNo:
        return 'Yes, no, or add a little context...';
      case ConversationInputKind.freeText:
        return 'Type your answer...';
    }
  }

  String _latestQuestion(String message) {
    final normalized = message.replaceAll('\r', '').trim();
    final matches = RegExp(r'[^?]*\?').allMatches(normalized).toList();
    if (matches.isEmpty) return '';
    var question = matches.last.group(0)?.trim() ?? '';
    // A final question can follow a settings summary containing finance words.
    // Keep decimal values and wrapped lines, but discard completed sentences
    // and earlier paragraphs before choosing the input affordance.
    question = question.split(RegExp(r'\n\s*\n|[.!]\s+')).last.trim();
    question = question.replaceFirst(
      RegExp(
        r'^(?:\*\*)?(?:question|sawaal)(?:\*\*)?\s*:\s*',
        caseSensitive: false,
      ),
      '',
    );
    return question.replaceFirst(RegExp(r'^[\s*_#:\-]+'), '');
  }

  Map<String, String> _guideProfile(Map<String, dynamic> memory) {
    final raw = memory['guide_profile'];
    if (raw is! Map) return const <String, String>{};
    return raw.map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    );
  }

  bool _containsAny(String value, List<String> needles) =>
      needles.any((needle) => (needle == '%' || needle == '₹')
          ? value.contains(needle)
          : RegExp(
              '${RegExp.escape(needle)}(?:s|es|ing)?(?=\$|[^a-z0-9])',
              caseSensitive: false,
            ).allMatches(value).any((match) =>
              match.start == 0 ||
              !RegExp(r'[a-z0-9]', caseSensitive: false)
                  .hasMatch(value[match.start - 1])));
}
