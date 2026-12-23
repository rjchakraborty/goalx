import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';

void main() {
  final service = GeminiChatService();

  test('explicit step-up opt-outs do not upgrade a simple goal', () {
    for (final input in [
      'Create a one-time goal for 1000 by 2027-12-31. No step-up.',
      'Save 1000 without step up.',
      'No step-up, save a flat 100 each month.',
    ]) {
      expect(service.usesAdvancedForTesting(input, []), isFalse, reason: input);
    }
    expect(service.usesAdvancedForTesting('Name it Holiday', [
      ChatMessage(text: 'Save a flat 100 monthly. No step-up.', isBot: false),
      ChatMessage(text: 'What is the goal name?', isBot: true),
    ]), isFalse);
  });

  test('step-up opt-outs preserve real rate and plan reasoning', () {
    for (final input in [
      'No step-up. Calculate 5% interest.',
      'No step-up. Use ten percent annual returns.',
      'No step-up. Explain compounding for my goal.',
      'No step-up limit; increase contributions yearly.',
      'Create a detailed plan without step-up.',
      'Create a retirement goal. No step-up.',
    ]) {
      expect(service.usesAdvancedForTesting(input, []), isTrue, reason: input);
    }
    expect(service.usesAdvancedForTesting('No step-up.', [
      ChatMessage(text: 'Project my savings with 5% interest.', isBot: false),
    ]), isTrue);
    expect(service.usesAdvancedForTesting('No step-up.', [],
        forceFinalPlan: true), isTrue);
  });

  test('standalone financial definitions use basic chat without making a report', () {
    for (final input in [
      'What is compound interest?',
      'Define compounding.',
      'Explain compound interest in two short sentences. Do not change any records.',
      'Please explain compounding in plain English.',
      'Could you explain compound interest briefly?',
      'What does compound interest mean?',
      'How does compounding work?',
      'Explain the meaning of compound interest.',
      'Explain what a step-up contribution is.',
      'What is a step-up savings goal?',
      'Define percentage.',
      'What is a portfolio?',
      'What is retirement?',
      'Explain what a final plan means.',
      'Explain compound interest in 2 short sentences.',
      'Explain compound interest in one short sentence.',
      'Define percentage in 1 word.',
      'Explain inflation in one short sentence.',
      'What is inflation?',
    ]) {
      expect(service.usesAdvancedForTesting(input, []), isFalse, reason: input);
      expect(service.requestsFinalPlanForTesting(input, []), isFalse, reason: input);
    }
  });

  test('definition routing cannot downgrade calculations or requested changes', () {
    for (final input in [
      'What is my compound interest over 12 months?',
      'Explain compound interest at 5% on 1000.',
      'Explain compound interest and create a goal.',
      'Explain compound interest; increase my monthly contribution.',
      'Define a step-up savings goal and set it up for me.',
      'What is a step-up contribution for my target?',
      'Explain compound interest without changing records, then generate a final plan.',
      'Explain compounding for ten percent each year.',
      'Explain compound interest in one sentence and calculate it at 5%.',
      'Leave that proposal unapplied. Explain compound interest in one short sentence.',
    ]) {
      expect(service.usesAdvancedForTesting(input, []), isTrue, reason: input);
    }
    final history = [
      ChatMessage(text: 'Create monthly savings with a 10% increase.', isBot: false),
      ChatMessage(text: 'How often should contributions increase?', isBot: true),
    ];
    expect(service.usesAdvancedForTesting('Every year', history), isTrue);
    expect(service.usesAdvancedForTesting('Use that rate for my goal.', history), isTrue);
    expect(service.usesAdvancedForTesting('Define compounding.', [
      ChatMessage(text: '<html>Plan</html>', isBot: true, type: MessageType.htmlPreview),
    ]), isTrue);
    expect(service.usesAdvancedForTesting('Define compounding.', [],
        forceFinalPlan: true), isTrue);
  });

  test('concept guidance distinguishes planned increases from recorded saving', () {
    final prompt=service.buildPromptForTesting(history: [], memorySnapshot: {},
        toolsEnabled: true,
        latestUserInput: 'Explain what a step-up contribution is.');
    expect(prompt, contains('scheduled planned contributions'));
    expect(prompt, contains('users record saving manually'));
    expect(prompt, contains('no bank payment or transfer is automated'));
  });

  test('generic fresh goal creation uses a bounded clarification prompt', () {
    const input = 'Help me create a savings goal.';
    final prompt = service.buildPromptForTesting(
        history: [ChatMessage(text: 'Hi, I am Sara.', isBot: true),
          ChatMessage(text: input, isBot: false)],
        memorySnapshot: {'guide_profile': {'language': 'Hinglish'},
          'goalxApp': {'privateRecord': 'PRIVATE RECORD'}},
        latestUserInput: input, toolsEnabled: true);
    expect(prompt, startsWith('INITIAL GOAL CLARIFICATION'));
    expect(prompt, contains('Hinglish'));
    expect(prompt, contains('Review & Apply'));
    expect(prompt, contains('"actions":[],"toolRequests":[]'));
    expect(prompt, isNot(contains('PRIVATE RECORD')));
    expect(prompt.length, lessThan(3000));
  });

  test('goal details, history and existing-record requests retain full guidance', () {
    for (final input in ['Create a goal for retirement',
      'Create a goal of 5000 by December', 'Do not create a goal',
      'Create a goal and delete my accounts', 'Edit my goal']) {
      expect(service.buildPromptForTesting(history: [], memorySnapshot: {},
          latestUserInput: input, toolsEnabled: true),
          isNot(startsWith('INITIAL GOAL CLARIFICATION')));
    }
    const input = 'Create a goal';
    for (final prompt in [
      service.buildPromptForTesting(history: [ChatMessage(text: 'For retirement', isBot: false)], memorySnapshot: {}, latestUserInput: input, toolsEnabled: true),
      service.buildPromptForTesting(history: [], memorySnapshot: {'target_amount': 5000}, latestUserInput: input, toolsEnabled: true),
      service.buildPromptForTesting(history: [], memorySnapshot: {}, latestUserInput: input, toolsEnabled: true, goalRecordReadRequired: true),
      service.buildPromptForTesting(history: [], memorySnapshot: {}, latestUserInput: input, toolsEnabled: true, forceFinalPlan: true),
      service.buildPromptForTesting(history: [], memorySnapshot: {}, latestUserInput: input, toolsEnabled: true, toolExchanges: [{'tool': 'list_goals'}]),
    ]) {
      expect(prompt, isNot(startsWith('INITIAL GOAL CLARIFICATION')));
    }
  });

  test('fresh concepts omit record previews but retain quoted preferences', () {
    const input = 'Explain compound interest in two short sentences.';
    final memory = <String, dynamic>{
      'guide_profile': {'language': 'Hinglish', 'detail_level': 'brief'},
      'goalxApp': {'accounts': {'items': [{'name': 'PRIVATE RECORD'}]}},
      '_saraToolTurn': {'initialPrompt': 'PRIVATE JOURNAL'},
    };
    final prompt = service.buildPromptForTesting(
        history: [ChatMessage(text: 'Hi, I am Sara.', isBot: true),
          ChatMessage(text: input, isBot: false)],
        memorySnapshot: memory, latestUserInput: input, toolsEnabled: true);
    expect(prompt, startsWith('STANDALONE CONCEPT EXPLANATION'));
    expect(prompt, contains('Hinglish'));
    expect(prompt, contains('saved language wins'));
    expect(prompt, contains('CURRENT APP CURRENCY'));
    expect(prompt, contains('Review & Apply'));
    expect(prompt, contains('never connects to a bank or moves money'));
    expect(prompt, contains('does not imply the user has no records'));
    expect(prompt, contains('"actions":[],"toolRequests":[]'));
    expect(prompt, isNot(contains('PRIVATE RECORD')));
    expect(prompt, isNot(contains('PRIVATE JOURNAL')));
    expect(prompt.length, lessThan(6000));
    expect(memory['goalxApp'], isNotNull);
    expect(memory['_saraToolTurn'], isNotNull);
  });

  test('singular-length definitions use the same bounded fresh concept path', () {
    for (final input in [
      'Explain compound interest in one short sentence.',
      'Define percentage in 1 word.',
      'Explain inflation in one short sentence.',
      'What is inflation?',
    ]) {
      final prompt = service.buildPromptForTesting(history: [],
          memorySnapshot: {}, latestUserInput: input, toolsEnabled: true);
      expect(prompt, startsWith('STANDALONE CONCEPT EXPLANATION'));
      expect(prompt, contains('Review & Apply'));
      expect(prompt, contains(input));
    }
  });

  test('compact app definitions retain their distinct product meanings', () {
    String prompt(String input) => service.buildPromptForTesting(history: [],
        memorySnapshot: {}, latestUserInput: input, toolsEnabled: true);
    final stepup = prompt('Explain what a step-up contribution is.');
    expect(stepup, contains('Only the planned schedule increases'));
    expect(stepup, contains('users record saving manually'));
    expect(stepup, isNot(contains('educational visual financial report')));
    for (final input in ['Explain what a final plan means.',
      'What is a detailed plan?']) {
      final report = prompt(input);
      expect(report, startsWith('STANDALONE CONCEPT EXPLANATION'));
      expect(report, contains('educational visual financial report'));
      expect(report, contains('separate from creating or changing a saved goal'));
      expect(report, contains('do not generate a report'));
      expect(report, isNot(contains('scheduled planned contributions')));
    }
    final compound = prompt('Define compounding.');
    expect(compound, isNot(contains('scheduled planned contributions')));
    expect(compound, isNot(contains('educational visual financial report')));
  });

  test('contextual, tool and final-plan turns retain full prompts', () {
    const input = 'Define compounding.';
    final contextual = <List<ChatMessage>>[
      [ChatMessage(text: 'Use 5 percent for my goal.', isBot: false)],
      [ChatMessage(text: 'Choose a goal', isBot: true,
        resultData: {'clarification': {'field': 'goal'}})],
      [ChatMessage(text: '<html>Plan</html>', isBot: true,
        type: MessageType.htmlPreview)],
    ];
    for (final history in contextual) {
      final prompt = service.buildPromptForTesting(history: history,
          memorySnapshot: {}, latestUserInput: input, toolsEnabled: true);
      expect(prompt, isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
      expect(prompt, contains('Tool catalog:'));
    }
    for (final memory in <Map<String, dynamic>>[
      {'goalPurpose': 'Retirement'},
      {'pendingClarification': {'field': 'amount'}},
    ]) {
      expect(service.buildPromptForTesting(history: [], memorySnapshot: memory,
          latestUserInput: input, toolsEnabled: true),
          isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
    }
    for (final input in [
      'Explain compounding and create a goal.',
      'Explain compound interest at 5% on 1000.',
      'Show my accounts.',
      'Explain inflation and create a goal.',
      'Calculate inflation at 5% on my retirement goal.',
      'Explain my inflation adjusted savings.',
    ]) {
      expect(service.buildPromptForTesting(history: [], memorySnapshot: {},
          latestUserInput: input, toolsEnabled: true),
          isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
    }
    expect(service.buildPromptForTesting(history: [], memorySnapshot: {},
        latestUserInput: input, forceFinalPlan: true),
        isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
    expect(service.buildPromptForTesting(history: [], memorySnapshot: {},
        latestUserInput: input, toolsEnabled: true, goalRecordReadRequired: true),
        isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
    expect(service.buildPromptForTesting(history: [], memorySnapshot: {},
        latestUserInput: input, toolsEnabled: true,
        toolExchanges: [{'requests': [], 'results': []}]),
        isNot(startsWith('STANDALONE CONCEPT EXPLANATION')));
  });

  test('step-up and rate clarification use advanced chat without making a report', () {
    for (final input in [
      'Raise my weekly contribution by 2.5% every month.',
      'Increase what I put aside by ten percent each year.',
      'हर साल दस प्रतिशत बढ़ाऊंगा।',
      'Set up a step-up saving goal.',
    ]) {
      expect(service.usesAdvancedForTesting(input, []), isTrue);
      expect(service.requestsFinalPlanForTesting(input, []), isFalse);
    }
    final history = [
      ChatMessage(text: 'Create monthly savings with a 10% increase.', isBot: false),
      ChatMessage(text: 'How often should contributions increase?', isBot: true),
    ];
    expect(service.usesAdvancedForTesting('Every year', history), isTrue);
    expect(service.requestsFinalPlanForTesting('Every year', history), isFalse);
    expect(service.usesAdvancedForTesting('Save 5000 monthly', []), isFalse);
  });

  test('explicit final-plan requests select the metered report path', () {
    for (final input in [
      'Please craft the detailed plan now.',
      'Prepare a final plan.',
      'Could you generate my detailed financial plan?',
      'Show me the final plan; do not apply any changes.',
      'I need a final plan now.',
      'Final plan, please.',
      'Give me my detailed plan.',
      'Plan P1018. Prepare a final plan now. For a hypothetical educational '
          'scenario: age 30, monthly take-home 30000, essential spending 20000, '
          'no debts, emergency savings 10000, savings target 50000 over '
          '12 months. Use the app selected currency. Include a concise monthly '
          'calculation, simple budget and assumptions. Do not create accounts, '
          'goals or transactions. Do not move money.',
    ]) {
      expect(service.requestsFinalPlanForTesting(input, []), isTrue,
          reason: input);
    }
    expect(
        service.requestsFinalPlanForTesting('Prepare my plan.', [],
            forceFinalPlan: true),
        isTrue);
  });

  test('mentions, refusals and routine goal records stay in chat', () {
    for (final input in [
      'Explain what a final plan means.',
      'How do I create a detailed plan?',
      "Don't generate a final plan.",
      'Please do not generate a detailed plan.',
      'Create a goal named Create a detailed plan with targetAmount 5000.',
      'Propose a oneTime savings goal, not a final plan.',
      'I want a final plan later.',
      'Please generate my detailed plan tomorrow.',
    ]) {
      expect(service.requestsFinalPlanForTesting(input, []), isFalse,
          reason: input);
    }
  });

  test('affirmation needs the last bot to offer a final plan', () {
    expect(
        service.requestsFinalPlanForTesting('Yes, please.', [
          ChatMessage(
              text: 'Would you like me to create your detailed plan now?',
              isBot: true),
        ]),
        isTrue);
    for (final question in [
      'Would you like to create an emergency goal?',
      'What is a final plan? Would you like to edit a goal?',
      'Would you like to avoid making a detailed plan?',
      'Would you like a final plan later?',
      'Would you like a detailed plan later? For now, should I create a goal?',
    ]) {
      expect(
          service.requestsFinalPlanForTesting('Yes', [
            ChatMessage(text: question, isBot: true),
          ]),
          isFalse,
          reason: question);
    }
    expect(
        service.requestsFinalPlanForTesting('No', [
          ChatMessage(text: 'Would you like a final plan?', isBot: true),
        ]),
        isFalse);
  });

  test('detailed routine goal fields do not select an expensive tier by length',
      () {
    const input =
        'Propose a custom oneTime savings goal titled Emergency reserve with '
        'targetAmount 50000 and targetDate 2027-12-31. Include the complete '
        'title, amount, date and goalMode in the action for my review. Do not '
        'apply it, move money or choose an account automatically.';
    expect(input.length, greaterThan(220));
    expect(service.usesAdvancedForTesting(input, []), isFalse);
    expect(
        service.usesAdvancedForTesting(
            List.filled(30, 'मेरी बचत का लक्ष्य समझाइए।').join(' '), []),
        isFalse);
  });

  test('explicit planning and forced final plan retain advanced routing', () {
    expect(
        service.usesAdvancedForTesting('Prepare a detailed plan.', []), isTrue);
    expect(
        service.usesAdvancedForTesting('Prepare my plan.', [],
            forceFinalPlan: true),
        isTrue);
  });

  test('existing plan followup stays advanced but a text reply does not', () {
    expect(
        service.usesAdvancedForTesting('Adjust the amount.', [
          ChatMessage(
              text: '<html>Plan</html>',
              isBot: true,
              type: MessageType.htmlPreview),
        ]),
        isTrue);
    expect(
        service.usesAdvancedForTesting('Adjust the amount.', [
          ChatMessage(text: 'Tell me the amount.', isBot: true),
        ]),
        isFalse);
  });
}
