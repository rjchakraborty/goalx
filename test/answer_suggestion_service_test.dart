import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/answer_suggestion_service.dart';

void main() {
  group('App-aware suggestions', () {
    final service = AnswerSuggestionService.forTesting();
    Future<List<String>> build(SuggestionAppState state,
            {String bot = 'What would you like help with?',
            String user = '',
            bool Function()? accept}) =>
        service.buildSuggestions(
          lastBotMessage: bot,
          sourceMessageId: 'message',
          lastUserMessage: user,
          memorySnapshot: const {},
          appState: state,
          shouldAcceptResult: accept,
        );

    test('first-use invitation suggests setup, never missing records',
        () async {
      expect(
          await build(const SuggestionAppState(
              goalCount: 0, accountCount: 0, activityCount: 0)),
          ['Create a goal', 'Add an account', 'How does GoalX work?']);
    });

    test('mixed and populated states only browse available record types',
        () async {
      expect(
          await build(const SuggestionAppState(goalCount: 2, accountCount: 0)),
          ['Show my goals', 'Add an account', 'How does GoalX work?']);
      expect(
          await build(const SuggestionAppState(goalCount: 0, accountCount: 1)),
          ['Create a goal', 'Show my accounts', 'How does GoalX work?']);
      expect(
          await build(const SuggestionAppState(
              goalCount: 1, accountCount: 1, activityCount: 1)),
          [
            'Show my goals',
            'Show my accounts',
            'Show recent activity',
            'How does GoalX work?'
          ]);
    });

    test('unknown storage state never advertises existing records', () async {
      expect(await build(const SuggestionAppState()),
          AnswerSuggestionService.starterSuggestions);
    });

    test('latest account discussion prioritizes the relevant next action',
        () async {
      expect(
          (await build(const SuggestionAppState(accountCount: 1),
                  user: 'Tell me about my accounts'))
              .first,
          'Show my accounts');
    });

    test('a specific name question is not an open invitation', () async {
      expect(
          await build(const SuggestionAppState(),
              bot: 'What would you like to name this goal?'),
          isEmpty);
    });

    test('specific follow-up and statements do not fall back to starters',
        () async {
      expect(
          await build(const SuggestionAppState(),
              bot: 'What is your monthly income?'),
          contains('₹50k/mo'));
      expect(
          await build(const SuggestionAppState(),
              bot: 'Your changes have been saved.'),
          isEmpty);
      expect(
          await build(const SuggestionAppState(),
              bot: 'Which of these details needs correcting?'),
          isEmpty);
    });

    test('old and generated record requests are filtered by current data', () {
      const empty =
          SuggestionAppState(goalCount: 0, accountCount: 0, activityCount: 0);
      for (final chip in [
        'Show my goals',
        'View accounts',
        'Edit my goal',
        'Show recent activity',
        'Find my transactions',
        'Mere khate dikhao',
        'मेरे लक्ष्य दिखाएं'
      ]) {
        expect(empty.allows(chip), isFalse, reason: chip);
      }
      for (final chip in [
        'Create my goal',
        'Add an account',
        'Yes',
        'Show my goal preferences'
      ]) {
        expect(empty.allows(chip), isTrue, reason: chip);
      }
    });

    test('deleting the last records replaces old browsing chips', () async {
      expect(
          await build(const SuggestionAppState(goalCount: 1, accountCount: 1)),
          contains('Show my goals'));
      expect(
          await build(const SuggestionAppState(goalCount: 0, accountCount: 0)),
          isNot(contains('Show my goals')));
    });

    test('local invitations honor stale-conversation guard', () async {
      expect(await build(const SuggestionAppState(), accept: () => false),
          isEmpty);
    });

    test('missing record selection offers setup instead of invented names',
        () async {
      expect(
          await build(const SuggestionAppState(goalCount: 0),
              bot: 'Which goal would you like to review?'),
          contains('Create a goal'));
      expect(
          await build(const SuggestionAppState(accountCount: 0),
              bot: 'Which account do you want to use?'),
          contains('Add an account'));
      expect(
          await build(const SuggestionAppState(),
              bot: 'Which account type would you like?'),
          ['Savings', 'Current', 'FD', 'Other']);
    });

    test('result is discarded when context changes during generation',
        () async {
      var checks = 0;
      expect(
          await build(const SuggestionAppState(),
              bot: 'What is your monthly income?', accept: () => ++checks < 3),
          isEmpty);
    });

    test('setup and browsing starters honor explicit language preference', () {
      expect(
          service.contextualStarters(const SuggestionAppState(), memory: const {
            'guide_profile': {'language': 'Hinglish'}
          }),
          ['Lakshya banayein', 'Khata jodein', 'GoalX kaise kaam karta hai?']);
    });
  });
  group('AnswerSuggestionService', () {
    test('AI prompt anchors replies to the latest user and assistant messages',
        () {
      final service = AnswerSuggestionService.forTesting();

      final prompt = service.buildPromptForTesting(
        lastBotMessage: 'What are your essential monthly expenses?',
        lastUserMessage: 'My take-home salary is ₹50,000.',
        memorySnapshot: const {'monthly_income': 50000},
      );

      expect(prompt, contains('What are your essential monthly expenses?'));
      expect(prompt, contains('My take-home salary is ₹50,000.'));
      expect(prompt, contains('Do not invent amounts'));
      expect(prompt, contains('valid JSON array'));
    });

    // Note: These tests verify the local fallback behavior.
    // The service now uses AI for suggestions but falls back to local logic
    // when the API is unavailable or fails.

    late AnswerSuggestionService service;

    setUp(() {
      // Use test constructor to avoid requiring dotenv initialization
      service = AnswerSuggestionService.forTesting();
    });

    test('returns yes/no chips for yes-no questions (fallback)', () async {
      // The service uses AI, but on timeout/error falls back to local logic.
      // We can't easily mock the Gemini API, so we test the fallback path
      // by checking that the local fallback produces expected results.
      final suggestions = service.getLocalFallback(
        'Do you have any loans?',
        const <String, dynamic>{},
      );

      expect(suggestions, containsAll(<String>['Yes', 'No']));
    });

    test('answers the final question instead of the preceding paragraph', () {
      final suggestions = service.getLocalFallback(
        'I can help. Can you share more details? Is it regulated by the RBI?',
        const <String, dynamic>{},
      );

      expect(suggestions, containsAll(<String>['Yes', 'No']));
      expect(suggestions, isNot(contains('Budget help')));
    });

    test('settings questions never inherit EMI chips from reminders or current',
        () {
      for (final message in [
        'Here are your current preferences:\n\nCurrency: USD.\n'
            'Goal reminders: On\n\nWould you like to adjust any of these settings?',
        'Your current monthly budget is 500. Would you like to adjust settings?',
        'Would you like goal reminders enabled?',
      ]) {
        expect(service.getLocalFallback(message, const {}),
            containsAll(['Yes', 'No']),
            reason: message);
        expect(
            service.getLocalFallback(
                message, const {}).any((s) => s.contains('/mo')),
            isFalse,
            reason: message);
      }
    });

    test(
        'returns ready-to-create chips for goal creation confirmation (fallback)',
        () async {
      final suggestions = service.getLocalFallback(
        'I am ready to create this goal for you. Shall I proceed?',
        const <String, dynamic>{},
      );

      expect(suggestions, containsAll(<String>['Yes, create it', 'No']));
    });

    test('returns income chips for income questions (fallback)', () async {
      final suggestions = service.getLocalFallback(
        'What is your monthly income?',
        const <String, dynamic>{},
      );

      expect(suggestions.any((s) => s.contains('₹')), isTrue);
      expect(suggestions.any((s) => s.contains('/mo')), isTrue);
    });

    test('uses the known income as the first income answer', () {
      final suggestions = service.getLocalFallback(
        'What is your monthly take-home income?',
        const <String, dynamic>{'monthly_income': 75000},
      );

      expect(suggestions.first, '₹75k/mo');
    });

    test('derives expense answers from known conversation income', () {
      final suggestions = service.getLocalFallback(
        'What are your essential monthly expenses?',
        const <String, dynamic>{'monthly_income': 75000},
      );

      expect(suggestions, <String>[
        '₹30k/mo',
        '₹45k/mo',
        '₹60k/mo',
        'It varies',
      ]);
      expect(suggestions, isNot(contains('₹80k/mo')));
    });

    test('uses known expenses instead of generating ranges', () {
      final suggestions = service.getLocalFallback(
        'What are your monthly expenses?',
        const <String, dynamic>{'monthly_expenses': 42000},
      );

      expect(suggestions.first, '₹42k/mo');
    });

    test('does not reuse fixed expenses for a variable-expense follow-up', () {
      const message =
          'Question: Do you also have any variable expenses, like dining out?';
      const memory = <String, dynamic>{'monthly_expenses': 45000};

      expect(
        service.getLocalFallback(message, memory),
        <String>['₹0', '₹5,000', '₹10,000', '₹15,000', 'It varies'],
      );
      expect(
        service.validateSuggestionsForTesting(
          suggestions: const <String>[
            '₹45k/mo',
            'Different amount',
            'It varies',
          ],
          lastBotMessage: message,
          memory: memory,
        ),
        isFalse,
      );
      expect(
        service.getLocalFallback(
          'Question: Do you have any other monthly expenses apart from the fixed ones?',
          memory,
        ),
        <String>['₹0', '₹5,000', '₹10,000', '₹15,000', 'It varies'],
      );
    });

    test('uses the explicit final question for expense chips', () {
      expect(
        service.getLocalFallback(
          'You mentioned your monthly take-home income is ₹80,000. '
          'Next, let us look at expenses.\n\n'
          '**Question:** What are your approximate total fixed monthly expenses? '
          '(For example rent, EMIs, or subscriptions.)',
          const <String, dynamic>{'monthly_income': 80000},
        ),
        <String>['₹30k/mo', '₹50k/mo', '₹65k/mo', 'It varies'],
      );
    });

    test('rejects paid suggestions that repeat income as an expense', () {
      const message = 'Income is ₹80,000.\n\n'
          '**Question:** What are your fixed monthly expenses?';
      const memory = <String, dynamic>{
        'monthly_income': 80000,
        'guide_profile': <String, String>{'language': 'Hinglish'},
      };

      expect(
        service.validateSuggestionsForTesting(
          suggestions: const <String>[
            '₹80k/mo',
            'Alag amount',
            'Badalta rehta hai',
          ],
          lastBotMessage: message,
          memory: memory,
        ),
        isFalse,
      );
      expect(
        service.validateSuggestionsForTesting(
          suggestions: const <String>[
            '₹30k/mo',
            '₹50k/mo',
            'Badalta rehta hai',
          ],
          lastBotMessage: message,
          memory: memory,
        ),
        isTrue,
      );
    });

    test('localizes fallback labels and rejects English under Hinglish', () {
      const memory = <String, dynamic>{
        'guide_profile': <String, String>{'language': 'Hinglish'},
      };
      expect(
        service.getLocalFallback('Do you have any loans?', memory),
        <String>['Haan', 'Nahi', 'Pata nahi'],
      );
      expect(
        service.validateSuggestionsForTesting(
          suggestions: const <String>['Yes', 'No', 'Not sure'],
          lastBotMessage: 'Do you have any loans?',
          memory: memory,
        ),
        isFalse,
      );
    });

    test('keeps Indian-formatted amount commas inside one suggestion', () {
      final suggestions = service.parseResponseForTesting(
        '["₹5,000","₹10,000","₹15,000","Badalta rehta hai","Pata nahi"]',
      );

      expect(suggestions, <String>[
        '₹5,000',
        '₹10,000',
        '₹15,000',
        'Badalta rehta hai',
        'Pata nahi',
      ]);
      expect(suggestions, isNot(contains('000')));
    });

    test('returns age chips for age questions (fallback)', () async {
      final suggestions = service.getLocalFallback(
        'How old are you?',
        const <String, dynamic>{},
      );

      expect(suggestions, containsAll(<String>['20s', '30s']));
    });

    test('returns personalized age if known in memory (fallback)', () async {
      final suggestions = service.getLocalFallback(
        'What is your age?',
        const <String, dynamic>{'age_reported': 32},
      );

      expect(suggestions.first, '32 years');
    });

    test('returns default suggestions for generic messages (fallback)',
        () async {
      final suggestions = service.getLocalFallback(
        'Hello! How can I help you today?',
        const <String, dynamic>{},
      );

      expect(suggestions, AnswerSuggestionService.starterSuggestions);
    });

    test('discards suggestions for a stale conversation', () async {
      final suggestions = await service.buildSuggestions(
        lastBotMessage: 'What is your monthly income?',
        sourceMessageId: 'test-question-1',
        memorySnapshot: const <String, dynamic>{},
        shouldAcceptResult: () => false,
      );

      expect(suggestions, isEmpty);
    });

    test('returns no chips when the assistant did not ask a question',
        () async {
      final suggestions = await service.buildSuggestions(
        lastBotMessage:
            'Preserve evidence and report threats at cybercrime.gov.in.',
        sourceMessageId: 'test-message-2',
        memorySnapshot: const <String, dynamic>{},
      );

      expect(suggestions, isEmpty);
    });
  });
}
