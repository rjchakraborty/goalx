import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:goal_x/modules/ai_chatbot/on_device/sara_on_device_engine.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/utils/common_utils.dart';

/// Availability comes from an owner-guarded local snapshot, never chat memory.
class SuggestionAppState {
  const SuggestionAppState({
    this.goalCount,
    this.accountCount,
    this.activityCount,
  });

  factory SuggestionAppState.fromSnapshot(SaraFinanceSnapshot snapshot) =>
      SuggestionAppState(
        goalCount: snapshot.goals
            .where((goal) => goal.deletedAt == null && !goal.archived)
            .length,
        accountCount: snapshot.accounts
            .where((account) => account.deletedAt == null && !account.archived)
            .length,
        activityCount: snapshot.transactions
            .where((transaction) => transaction.deletedAt == null)
            .length,
      );

  // Null means unavailable/loading, not an empty dataset.
  final int? goalCount;
  final int? accountCount;
  final int? activityCount;

  bool allows(String suggestion) {
    final text = suggestion.toLowerCase();
    final recordRequest = RegExp(
        r'\b(show|view|find|list|check|review|edit|update|delete|my|mere|dikhao)\b|मेरे|दिखाएं');
    if (!recordRequest.hasMatch(text) ||
        RegExp(r'\b(create|add)\b').hasMatch(text)) {
      return true;
    }
    if (RegExp(r'\b(goals?|lakshya)\b|लक्ष्य').hasMatch(text) &&
        !text.contains('preference') &&
        (goalCount ?? 0) == 0) {
      return false;
    }
    if (RegExp(r'\b(accounts?|khate)\b|खाते').hasMatch(text) &&
        (accountCount ?? 0) == 0) {
      return false;
    }
    if (RegExp(r'\b(activity|transactions?|deposits?)\b|गतिविधि')
            .hasMatch(text) &&
        (activityCount ?? 0) == 0) {
      return false;
    }
    return true;
  }
}

/// On-device contextual suggestion service powered by the local knowledge
/// graph `follow_up` edges and deterministic question-answer patterns.
///
/// Zero runtime cloud calls or credit deductions.
class AnswerSuggestionService {
  /// Default constructor - uses the on-device knowledge graph + local patterns.
  AnswerSuggestionService() : _testMode = false;

  /// Test constructor - skips global engine lookup when unit testing.
  @visibleForTesting
  AnswerSuggestionService.forTesting() : _testMode = true;

  final bool _testMode;

  /// Default suggestions to show on app start or empty state.
  static const List<String> starterSuggestions = [
    'Create a goal',
    'Add an account',
    'How does GoalX work?',
  ];
  static const List<String> _defaultSuggestions = starterSuggestions;

  /// Check if smart suggestions are enabled in settings.
  bool get isEnabled => StorageManager().isAiSuggestionsEnabled();

  /// Retained as a completed no-op now that suggestions are 100% on-device.
  Future<bool> reconcilePendingSuggestions({
    required String userId,
    required String? currentSourceKey,
  }) async =>
      true;

  /// Generates contextual answer or follow-up suggestions 100% on-device.
  Future<List<String>> buildSuggestions({
    required String lastBotMessage,
    required String sourceMessageId,
    String lastUserMessage = '',
    required Map<String, dynamic> memorySnapshot,
    bool Function()? shouldAcceptResult,
    SuggestionAppState appState = const SuggestionAppState(),
    bool allowModel = true,
    String? conversationKey,
    SaraOnDeviceEngine? onDeviceEngine,
  }) async {
    if (shouldAcceptResult?.call() == false) return const [];
    final question = _latestQuestionOrMessage(lastBotMessage);
    if (lastBotMessage.trim().isEmpty || _isOpenInvitation(question)) {
      return contextualStarters(appState,
          memory: memorySnapshot, lastUserMessage: lastUserMessage);
    }
    // A saved conversation may ask the user to choose a record that has since
    // been removed. Do not invent record names as answer chips.
    final selection = RegExp(
            r'\bwhich (?:of your )?(goal|account)(?: would| do| should| shall|\?)',
            caseSensitive: false)
        .firstMatch(question);
    if (selection != null &&
        ((selection.group(1)!.toLowerCase() == 'goal'
                    ? appState.goalCount
                    : appState.accountCount) ??
                0) ==
            0) {
      return contextualStarters(appState,
          memory: memorySnapshot, lastUserMessage: question);
    }
    final suggestions = allowModel
        ? await _buildSuggestions(
            lastBotMessage: lastBotMessage,
            sourceMessageId: sourceMessageId,
            lastUserMessage: lastUserMessage,
            memorySnapshot: memorySnapshot,
            shouldAcceptResult: shouldAcceptResult,
            appState: appState,
            conversationKey: conversationKey,
            onDeviceEngine: onDeviceEngine,
          )
        : lastBotMessage.contains('?')
            ? getLocalFallback(question, memorySnapshot)
            : _graphSuggestionsIfEnabled(
                conversationKey: conversationKey,
                onDeviceEngine: onDeviceEngine,
              );
    if (shouldAcceptResult?.call() == false) return const [];
    return suggestions.where(appState.allows).toSet().take(5).toList();
  }

  List<String> contextualStarters(SuggestionAppState state,
      {Map<String, dynamic> memory = const {}, String lastUserMessage = ''}) {
    final goals =
        (state.goalCount ?? 0) > 0 ? 'Show my goals' : 'Create a goal';
    final accounts =
        (state.accountCount ?? 0) > 0 ? 'Show my accounts' : 'Add an account';
    final accountTopic =
        RegExp(r'\b(account|accounts|balance)\b', caseSensitive: false)
            .hasMatch(lastUserMessage);
    return _localizeSuggestions([
      if (accountTopic) accounts,
      goals,
      if (!accountTopic) accounts,
      if ((state.activityCount ?? 0) > 0) 'Show recent activity',
      'How does GoalX work?',
    ], memory);
  }

  bool _isOpenInvitation(String question) =>
      _containsAny(question.toLowerCase(), [
        'how can i help',
        'what can i help',
        'what would you like help',
        'what would you like to do',
        'what would you like to explore',
        'where would you like to start',
      ]);

  Future<List<String>> _buildSuggestions({
    required String lastBotMessage,
    required String sourceMessageId,
    required String lastUserMessage,
    required Map<String, dynamic> memorySnapshot,
    required SuggestionAppState appState,
    bool Function()? shouldAcceptResult,
    String? conversationKey,
    SaraOnDeviceEngine? onDeviceEngine,
  }) async {
    if (shouldAcceptResult?.call() == false) {
      return const <String>[];
    }

    if (lastBotMessage.trim().isEmpty) {
      return starterSuggestions;
    }

    final graphFollowUps = _graphSuggestionsIfEnabled(
      conversationKey: conversationKey,
      onDeviceEngine: onDeviceEngine,
    );

    if (!lastBotMessage.contains('?')) {
      return graphFollowUps;
    }

    final focusedQuestion = _latestQuestionOrMessage(lastBotMessage);
    final local = getLocalFallback(focusedQuestion, memorySnapshot);
    if (graphFollowUps.isEmpty) {
      return local;
    }
    return <String>{...graphFollowUps, ...local}.toList(growable: false);
  }

  List<String> _graphSuggestionsIfEnabled({
    String? conversationKey,
    SaraOnDeviceEngine? onDeviceEngine,
  }) {
    if (conversationKey == null || conversationKey.trim().isEmpty) {
      return const <String>[];
    }
    if (_testMode && onDeviceEngine == null) {
      return const <String>[];
    }
    // Graph follow-ups are local and free; only suppress when explicitly disabled.
    if (onDeviceEngine == null) {
      try {
        if (StorageManager().readData<bool>('ai_suggestions_enabled') == false) {
          return const <String>[];
        }
      } catch (_) {
        // StorageManager may not be initialized in unit tests.
      }
    }
    return (onDeviceEngine ?? SaraOnDeviceEngine.instance)
        .suggestionsFor(conversationKey);
  }

  /// Builds a minimal, cost-effective prompt for generating answer suggestions.
  String _buildPrompt(
    String lastBotMessage,
    String focusedQuestion,
    String lastUserMessage,
    Map<String, dynamic> memory,
  ) {
    // Extract key memory values for context (only if relevant)
    final contextParts = <String>[];

    final age = _asInt(memory['age_reported']);
    if (age != null) contextParts.add('Age: $age');

    final income = _asInt(memory['monthly_income']);
    if (income != null) {
      contextParts.add('Income: ₹${_formatCompact(income)}/mo');
    }

    final expenses = _asInt(memory['monthly_expenses']);
    if (expenses != null) {
      contextParts.add('Expenses: ₹${_formatCompact(expenses)}/mo');
    }

    final rawGuideProfile = memory['guide_profile'];
    final guideProfile = rawGuideProfile is Map
        ? rawGuideProfile.map(
            (key, value) => MapEntry(key.toString(), value.toString()),
          )
        : const <String, String>{};
    final language = guideProfile['language'] ?? 'match the current user';
    final preferenceLine = guideProfile.isEmpty
        ? ''
        : '\nExplicit guide preferences: ${jsonEncode(guideProfile)}';

    final contextLine =
        contextParts.isNotEmpty ? '\nContext: ${contextParts.join(', ')}' : '';

    final userContext = lastUserMessage.trim().isEmpty
        ? ''
        : '\nThe user just said: "$lastUserMessage"';

    // Clear instruction: generate USER answer options, not AI analysis
    return '''The assistant's latest response was: "$lastBotMessage"
The exact question the quick replies must answer is: "$focusedQuestion"$userContext
$contextLine
$preferenceLine
Generate 5 quick-reply options that a USER would tap to answer this question.
Every option must directly answer the advisor's latest question and stay consistent with the user's latest message and known context. Do not invent amounts, dates, accounts, goals, or preferences.
The saved language preference is "$language". Localize every non-numeric option to that language. For Hinglish use natural Roman-script labels such as Haan, Nahi, Pata nahi, Badalta rehta hai, Alag amount, or Abhi skip. Do not return English labels such as Yes, No, Not sure, It varies, Different amount, or Prefer not to say when Hinglish is saved.
When the question asks for expenses, do not reuse known income as an expense option. Suggested expense amounts must be plausible relative to known income.
These are clickable buttons, not your analysis. Output a valid JSON array of exactly 5 strings only. Keep commas inside Indian-formatted amounts within the string.

Examples:
- EMI question: ["₹15k/mo","₹20k/mo","₹25k/mo","₹30k/mo","Pata nahi"]
- Amount question: ["₹5,000","₹10,000","₹15,000","Badalta rehta hai","Pata nahi"]
- Rate question: ["7%","8%","9%","10%","Pata nahi"]
- Yes/No question: ["Haan","Nahi","Pata nahi","Shayad","Abhi skip"]''';
  }

  @visibleForTesting
  String buildPromptForTesting({
    required String lastBotMessage,
    required String lastUserMessage,
    required Map<String, dynamic> memorySnapshot,
  }) {
    return _buildPrompt(
      lastBotMessage,
      _latestQuestionOrMessage(lastBotMessage),
      lastUserMessage,
      memorySnapshot,
    );
  }

  /// Parses the LLM response (CSV format) into a list of suggestions.
  List<String> _parseResponse(String response) {
    try {
      String cleaned = response.trim();

      // Empty or too short response
      if (cleaned.isEmpty || cleaned.length < 2) {
        CommonUtils.printLog(
            'AnswerSuggestion: Response too short, using fallback');
        return [];
      }

      // Remove markdown code blocks if present (```csv or ``` wrapper)
      final codeBlockMatch =
          RegExp(r'```(?:\w+)?\s*([\s\S]*?)\s*```').firstMatch(cleaned);
      if (codeBlockMatch != null) {
        cleaned = codeBlockMatch.group(1)?.trim() ?? cleaned;
      }

      // PRIMARY: JSON keeps commas inside Indian-formatted amounts intact.
      if (cleaned.startsWith('[') && cleaned.endsWith(']')) {
        try {
          final decoded = jsonDecode(cleaned);
          if (decoded is List && decoded.isNotEmpty) {
            final jsonSuggestions = decoded
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty && s.length <= 25)
                .toList();
            if (jsonSuggestions.isNotEmpty) {
              CommonUtils.printLog('AnswerSuggestion: Parsed JSON array');
              return jsonSuggestions.take(5).toList();
            }
          }
        } catch (_) {
          // Fall through for compatibility with older CSV responses.
        }
      }

      // Strip leading/trailing brackets, quotes, backticks
      while (cleaned.isNotEmpty &&
          (cleaned.startsWith('[') ||
              cleaned.startsWith('{') ||
              cleaned.startsWith('"') ||
              cleaned.startsWith("'") ||
              cleaned.startsWith('`'))) {
        cleaned = cleaned.substring(1);
      }
      while (cleaned.isNotEmpty &&
          (cleaned.endsWith(']') ||
              cleaned.endsWith('}') ||
              cleaned.endsWith('"') ||
              cleaned.endsWith("'") ||
              cleaned.endsWith('`'))) {
        cleaned = cleaned.substring(0, cleaned.length - 1);
      }
      cleaned = cleaned.trim();

      // If response still looks incomplete or is just punctuation
      if (cleaned.isEmpty || cleaned.length < 2 || cleaned == ',') {
        CommonUtils.printLog(
            'AnswerSuggestion: Cleaned response invalid, using fallback');
        return [];
      }

      // LEGACY: Parse old CSV responses that do not contain formatted commas.
      // Split by comma and clean each suggestion
      final suggestions = cleaned
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty && s.length >= 2 && s.length <= 25)
          .where((s) => !s.contains('\n') && !s.contains('\r'))
          .toList();

      if (suggestions.isEmpty) {
        CommonUtils.printLog(
            'AnswerSuggestion: No valid suggestions found in CSV');
        return [];
      }

      // Validation: Check if suggestions look reasonable
      final alphanumericPattern = RegExp(r'[a-zA-Z0-9₹]');
      final structuralPattern = RegExp(r'^[\[\]\{\}<>]');
      final hasValidContent = suggestions.any((s) =>
          alphanumericPattern.hasMatch(s) && !structuralPattern.hasMatch(s));

      if (!hasValidContent) {
        CommonUtils.printLog(
            'AnswerSuggestion: Suggestions failed content validation');
        return [];
      }

      CommonUtils.printLog(
          'AnswerSuggestion: Successfully parsed ${suggestions.length} suggestions');
      return suggestions.take(5).toList();
    } catch (e) {
      CommonUtils.printLog('AnswerSuggestion parse error: $e');
    }
    return [];
  }

  /// Local fallback when API fails - uses intent detection for smart defaults.
  /// Exposed for testing.
  @visibleForTesting
  List<String> getLocalFallback(
      String lastBotMessage, Map<String, dynamic> memory) {
    return _localizeSuggestions(
      _buildLocalFallback(lastBotMessage, memory),
      memory,
    );
  }

  List<String> _buildLocalFallback(
      String lastBotMessage, Map<String, dynamic> memory) {
    final lower = _latestQuestionOrMessage(lastBotMessage).toLowerCase();

    // Ready to create confirmation
    if (_containsAny(lower, [
          'ready to create',
          'create this goal',
          'shall i create',
          'want me to create',
          'proposing to create',
        ]) ||
        (lower == 'shall i proceed?' &&
            _containsAny(lastBotMessage.toLowerCase(),
                ['ready to create', 'create this goal']))) {
      return ['Yes, create it', 'No', 'Change details', 'Cancel'];
    }

    // A follow-up about variable expenses must answer the new category, not
    // repeat the fixed/total expense value captured from the prior turn.
    if (_isVariableExpenseFollowUp(lower) &&
        _containsAny(lower, ['expense', 'spending', 'spend'])) {
      return ['₹0', '₹5,000', '₹10,000', '₹15,000', 'It varies'];
    }

    // Yes/No questions
    if (_looksYesNo(lower)) {
      return ['Yes', 'No', 'Not sure'];
    }

    // Age questions
    if (_containsAny(lower, ['how old', 'your age', 'age group'])) {
      final age = _asInt(memory['age_reported']);
      if (age != null) {
        return [
          '$age years',
          '${age - 5} years',
          '${age + 5} years',
          'Not sure'
        ];
      }
      return ['20s', '30s', '40s', '50+', 'Not sure'];
    }

    // DOB questions
    if (_containsAny(lower, ['date of birth', 'dob', 'birth date'])) {
      return ['Share DOB', 'Prefer not', 'Not sure'];
    }

    // Income questions
    if (_containsAny(lower, ['income', 'salary', 'take-home', 'earning'])) {
      final knownIncome = _asInt(memory['monthly_income']);
      if (knownIncome != null && knownIncome > 0) {
        return [
          '₹${_formatCompact(knownIncome)}/mo',
          'Different amount',
          'It varies',
          'Prefer not to say',
        ];
      }
      return ['₹50k/mo', '₹80k/mo', '₹1L/mo', '₹1.5L/mo', 'It varies'];
    }

    // Expense questions
    if (_containsAny(lower, ['expense', 'spending', 'spend'])) {
      final knownExpenses = _asInt(memory['monthly_expenses']);
      if (knownExpenses != null && knownExpenses > 0) {
        return [
          '₹${_formatCompact(knownExpenses)}/mo',
          'Different amount',
          'It varies',
        ];
      }

      final knownIncome = _asInt(memory['monthly_income']);
      if (knownIncome != null && knownIncome > 0) {
        final derived = <String>{};
        for (final ratio in const <double>[0.4, 0.6, 0.8]) {
          final rounded = ((knownIncome * ratio) / 5000).round() * 5000;
          if (rounded > 0) {
            derived.add('₹${_formatCompact(rounded)}/mo');
          }
        }
        return [...derived, 'It varies'];
      }
      return ['₹30k/mo', '₹50k/mo', '₹80k/mo', 'It varies'];
    }

    // Home/Property/Real Estate price questions (Indian market ranges)
    if (_containsAny(lower, [
      'home price',
      'house price',
      'property price',
      'property value',
      'home loan',
      'house cost',
      'real estate',
      'flat price',
      'apartment price',
      'home budget',
      'property budget',
      'dream home',
      'buy a home',
      'buy a house',
      'buy a flat',
      'purchase price',
    ])) {
      return ['₹25L', '₹50L', '₹75L', '₹1Cr', '₹1.5Cr+'];
    }

    // Car/Vehicle price questions (Indian market)
    if (_containsAny(lower, [
      'car price',
      'car budget',
      'vehicle price',
      'car loan',
      'buy a car',
      'dream car',
    ])) {
      return ['₹5L', '₹10L', '₹15L', '₹25L', '₹50L+'];
    }

    // Target/goal amount questions
    if (_containsAny(lower,
        ['target amount', 'goal amount', 'how much', 'desired target'])) {
      return ['₹1L', '₹5L', '₹10L', '₹25L', 'Not sure'];
    }

    // Debt/loan questions
    if (_containsAny(
        lower, ['outstanding', 'debt amount', 'loan amount', 'owe'])) {
      return ['₹1L', '₹5L', '₹10L', '₹25L', 'None'];
    }

    // Loan type questions
    if (_containsAny(lower, [
      'type of debt',
      'type of loan',
      'what kind of debt',
      'what kind of loan',
      'loan type',
      'debt type',
    ])) {
      return [
        'Personal loan',
        'Credit card',
        'Home loan',
        'Car loan',
        'Education loan'
      ];
    }

    // Interest rate questions
    if (_containsAny(lower, [
      'interest rate',
      'rate of interest',
      'roi',
      'annual rate',
      'loan rate',
    ])) {
      return ['7%', '8%', '9%', '10%', '11%', 'Not sure'];
    }

    // Loan tenure questions
    if (_containsAny(lower, [
      'tenure',
      'loan period',
      'repayment period',
      'how many years',
      'loan duration',
    ])) {
      return ['5 years', '10 years', '15 years', '20 years', '25 years'];
    }

    // EMI questions
    if (_containsAny(
        lower, ['emi', 'monthly payment', 'installment', 'equated monthly'])) {
      return [
        '₹15k/mo',
        '₹20k/mo',
        '₹25k/mo',
        '₹30k/mo',
        '₹40k/mo',
        'Not sure'
      ];
    }

    // SIP/Investment questions
    if (_containsAny(lower, ['sip', 'invest monthly', 'monthly investment'])) {
      return ['₹5k/mo', '₹10k/mo', '₹20k/mo', 'No SIP'];
    }

    // Savings rate questions
    if (_containsAny(
        lower, ['savings rate', 'save percentage', '% of income'])) {
      return ['10%', '20%', '30%', 'It varies'];
    }

    // Timeline questions
    if (_containsAny(
        lower, ['when', 'timeline', 'how long', 'years', 'months'])) {
      return ['6 months', '1 year', '3 years', '5 years'];
    }

    // Risk appetite questions
    if (_containsAny(lower, ['risk', 'appetite', 'tolerance'])) {
      return ['Low risk', 'Moderate', 'High risk', 'Not sure'];
    }

    // Account type questions
    if (_containsAny(
        lower, ['account type', 'bank account', 'savings account'])) {
      return ['Savings', 'Current', 'FD', 'Other'];
    }

    return _isOpenInvitation(lastBotMessage)
        ? _defaultSuggestions
        : const <String>[];
  }

  List<String> _localizeSuggestions(
    List<String> suggestions,
    Map<String, dynamic> memory,
  ) {
    final rawProfile = memory['guide_profile'];
    if (rawProfile is! Map) return suggestions;
    final language = rawProfile['language']?.toString().toLowerCase();
    if (language != 'hinglish' && language != 'hindi') return suggestions;

    final hinglish = language == 'hinglish';
    final translations = hinglish
        ? const <String, String>{
            'Yes': 'Haan',
            'No': 'Nahi',
            'Not sure': 'Pata nahi',
            'It varies': 'Badalta rehta hai',
            'Different amount': 'Alag amount',
            'Prefer not to say': 'Share nahi karna',
            'Maybe': 'Shayad',
            'Skip': 'Abhi skip',
            'Change details': 'Details badlein',
            'Cancel': 'Rehne do',
            'No SIP': 'Abhi SIP nahi',
            'Create a goal': 'Lakshya banayein',
            'Add an account': 'Khata jodein',
            'Show my goals': 'Mere lakshya dikhao',
            'Show my accounts': 'Mere khate dikhao',
            'Show recent activity': 'Haal ki activity dikhao',
            'How does GoalX work?': 'GoalX kaise kaam karta hai?',
          }
        : const <String, String>{
            'Yes': 'हाँ',
            'No': 'नहीं',
            'Not sure': 'पता नहीं',
            'It varies': 'बदलता रहता है',
            'Different amount': 'अलग राशि',
            'Prefer not to say': 'साझा नहीं करना',
            'Maybe': 'शायद',
            'Skip': 'अभी छोड़ें',
            'Change details': 'जानकारी बदलें',
            'Cancel': 'रहने दें',
            'No SIP': 'अभी SIP नहीं',
            'Create a goal': 'लक्ष्य बनाएं',
            'Add an account': 'खाता जोड़ें',
            'Show my goals': 'मेरे लक्ष्य दिखाएं',
            'Show my accounts': 'मेरे खाते दिखाएं',
            'Show recent activity': 'हाल की गतिविधि दिखाएं',
            'How does GoalX work?': 'GoalX कैसे काम करता है?',
          };
    return suggestions.map((value) => translations[value] ?? value).toList();
  }

  bool _areSuggestionsContextuallyValid(
    List<String> suggestions,
    String focusedQuestion,
    Map<String, dynamic> memory,
  ) {
    final lowerQuestion = focusedQuestion.toLowerCase();
    final rawProfile = memory['guide_profile'];
    final language = rawProfile is Map
        ? rawProfile['language']?.toString().toLowerCase()
        : null;

    if (language == 'hinglish' || language == 'hindi') {
      const englishOnlyLabels = <String>{
        'yes',
        'no',
        'not sure',
        'it varies',
        'different amount',
        'prefer not to say',
        'maybe',
        'skip',
      };
      if (suggestions.any(
        (value) => englishOnlyLabels.contains(value.trim().toLowerCase()),
      )) {
        return false;
      }
    }

    if (suggestions.any(
      (value) => RegExp(r'^\d{2,3}$').hasMatch(value.trim()),
    )) {
      return false;
    }

    if (_containsAny(lowerQuestion, const ['expense', 'spending', 'spend'])) {
      if (_isVariableExpenseFollowUp(lowerQuestion)) {
        final knownExpenses = _asInt(memory['monthly_expenses']);
        if (knownExpenses != null && knownExpenses > 0) {
          final amounts = suggestions
              .map(_extractCompactInrAmount)
              .whereType<int>()
              .toList();
          if (amounts.contains(knownExpenses)) return false;
        }
      }
      final knownIncome = _asInt(memory['monthly_income']);
      if (knownIncome != null && knownIncome > 0) {
        final amounts =
            suggestions.map(_extractCompactInrAmount).whereType<int>().toList();
        if (amounts.any((amount) => amount >= knownIncome)) return false;
      }
    }

    return true;
  }

  int? _extractCompactInrAmount(String value) {
    final cleaned = value.toLowerCase().replaceAll(',', '').replaceAll('₹', '');
    final match = RegExp(r'(\d+(?:\.\d+)?)\s*(k|l|lac|lakh|cr|crore)?')
        .firstMatch(cleaned);
    if (match == null) return null;
    final number = double.tryParse(match.group(1) ?? '');
    if (number == null) return null;
    final unit = match.group(2) ?? '';
    final multiplier = switch (unit) {
      'k' => 1000,
      'l' || 'lac' || 'lakh' => 100000,
      'cr' || 'crore' => 10000000,
      _ => 1,
    };
    return (number * multiplier).round();
  }

  bool _isVariableExpenseFollowUp(String lower) {
    return lower.contains('variable') ||
        lower.contains('apart from') ||
        lower.contains('other monthly expense') ||
        lower.contains('additional monthly expense');
  }

  @visibleForTesting
  bool validateSuggestionsForTesting({
    required List<String> suggestions,
    required String lastBotMessage,
    required Map<String, dynamic> memory,
  }) {
    return _areSuggestionsContextuallyValid(
      suggestions,
      _latestQuestionOrMessage(lastBotMessage),
      memory,
    );
  }

  @visibleForTesting
  List<String> parseResponseForTesting(String response) {
    return _parseResponse(response);
  }

  bool _looksYesNo(String lower) {
    if (!lower.contains('?')) return false;
    return lower.startsWith('do you') ||
        lower.startsWith('are you') ||
        lower.startsWith('did you') ||
        lower.startsWith('have you') ||
        lower.startsWith('can you') ||
        lower.startsWith('is it') ||
        lower.startsWith('was it') ||
        lower.startsWith('does it') ||
        lower.startsWith('would you') ||
        lower.startsWith('should i');
  }

  String _latestQuestionOrMessage(String message) {
    final normalized = message.replaceAll('\r', '').trim();
    final questionMarker = normalized.toLowerCase().lastIndexOf('question:');
    if (questionMarker >= 0) {
      final explicitQuestion =
          normalized.substring(questionMarker + 'question:'.length).trim();
      if (explicitQuestion.isNotEmpty) return explicitQuestion;
    }
    final matches = RegExp(r'([^?]{1,500}\?)').allMatches(normalized).toList();
    if (matches.isEmpty) return normalized;
    return (matches.last.group(1)?.trim() ?? normalized)
        .split(RegExp(r'\n\s*\n|[.!]\s+'))
        .last
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  bool _containsAny(String text, List<String> keywords) {
    return keywords.any((keyword) => RegExp(
          '${RegExp.escape(keyword)}(?:s|es|ing)?(?=\$|[^a-z0-9])',
          caseSensitive: false,
        ).allMatches(text).any((match) =>
            match.start == 0 ||
            !RegExp(r'[a-z0-9]', caseSensitive: false)
                .hasMatch(text[match.start - 1])));
  }

  int? _asInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is double) return v.round();
    if (v is num) return v.toInt();
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return int.tryParse(s);
  }

  String _formatCompact(int amount) {
    if (amount >= 10000000) {
      return '${(amount / 10000000).toStringAsFixed(1).replaceAll('.0', '')}Cr';
    }
    if (amount >= 100000) {
      return '${(amount / 100000).toStringAsFixed(1).replaceAll('.0', '')}L';
    }
    if (amount >= 1000) {
      return '${(amount / 1000).toStringAsFixed(0)}k';
    }
    return '$amount';
  }
}
