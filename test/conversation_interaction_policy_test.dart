import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_interaction_policy.dart';

void main() {
  const service = ConversationInteractionPolicyService();

  group('ConversationInteractionPolicyService', () {
    test('settings summaries and reminders do not imply an amount question',
        () {
      for (final message in [
        'Here are your current preferences:\n\nCurrency: USD.\n'
            'Goal reminders: On\n\nWould you like to adjust any of these settings?',
        'Your current monthly budget is 500. Would you like to adjust settings?',
        'Would you like goal reminders enabled?',
      ]) {
        final policy =
            service.build(lastBotMessage: message, memorySnapshot: const {});
        expect(policy.inputKind, ConversationInputKind.yesNo, reason: message);
        expect(policy.question, startsWith('Would you'));
      }
      expect(
          service.build(
              lastBotMessage: 'What amount covers your monthly expenses?',
              memorySnapshot: const {}).inputKind,
          ConversationInputKind.money);
      expect(
          service.build(
              lastBotMessage: 'What percentage above 2.5% would you prefer?',
              memorySnapshot: const {}).inputKind,
          ConversationInputKind.percentage);
    });
    test(
        'cadence questions keep text input despite incidental rates or amounts',
        () {
      for (final question in [
        'How often would you like your 10% contribution increase to happen '
            '(e.g., yearly or monthly)?',
        'Would you like the 10 percent increase monthly or annually?',
        'What frequency should the 5000 saving amount increase follow?',
        '10% increase kitni baar chahiye?',
      ]) {
        final policy = service.build(
          lastBotMessage: question,
          memorySnapshot: const {},
        );
        expect(policy.inputKind, ConversationInputKind.freeText,
            reason: question);
        expect(policy.hintText, isNot(contains('percentage')));
      }
      expect(
        service.build(
          lastBotMessage: 'What percentage increase would you like every year?',
          memorySnapshot: const {},
        ).inputKind,
        ConversationInputKind.percentage,
      );
    });

    test('uses the exact final question and money input affordances', () {
      final policy = service.build(
        lastBotMessage: 'Your income is noted. Why it matters? '
            '**Question:** What are your monthly expenses?',
        memorySnapshot: const <String, dynamic>{},
      );

      expect(policy.question, 'What are your monthly expenses?');
      expect(policy.inputKind, ConversationInputKind.money);
      expect(policy.hintText, contains('₹25,000'));
    });

    test('localizes input guidance to saved Hinglish', () {
      final policy = service.build(
        lastBotMessage: 'What are your approximate monthly expenses?',
        memorySnapshot: const <String, dynamic>{
          'guide_profile': <String, String>{'language': 'Hinglish'},
        },
      );

      expect(policy.hintText, 'Approx amount likhein, jaise ₹25,000...');
    });

    test('classifies percentage, date, duration, and yes-no questions', () {
      expect(
        service.build(
          lastBotMessage: 'What annual return rate do you expect?',
          memorySnapshot: const {},
        ).inputKind,
        ConversationInputKind.percentage,
      );
      expect(
        service.build(
          lastBotMessage: 'By when do you need this money?',
          memorySnapshot: const {},
        ).inputKind,
        ConversationInputKind.date,
      );
      expect(
        service.build(
          lastBotMessage: 'How many years can you stay invested?',
          memorySnapshot: const {},
        ).inputKind,
        ConversationInputKind.duration,
      );
      expect(
        service.build(
          lastBotMessage: 'Do you have an emergency fund?',
          memorySnapshot: const {},
        ).inputKind,
        ConversationInputKind.yesNo,
      );
    });

    test('suppresses suggestions while a financial action awaits review', () {
      final policy = service.build(
        lastBotMessage: 'I prepared the transaction. Review it?',
        memorySnapshot: const {},
        hasPendingFinancialAction: true,
      );

      expect(policy.allowQuickReplies, isFalse);
      expect(policy.hintText, 'Review the proposed action above...');
    });

    test('shows no suggestions when the assistant asked no question', () {
      final policy = service.build(
        lastBotMessage:
            'Preserve evidence and report fraud at cybercrime.gov.in.',
        memorySnapshot: const {},
      );

      expect(policy.hasQuestion, isFalse);
      expect(policy.allowQuickReplies, isFalse);
    });
  });
}
