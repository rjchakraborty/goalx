import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/utils/chatbot_access_policy.dart';

void main() {
  group('ChatbotAccessPolicy.canUseChatbot', () {
    test('allows signed-out user offline and on-device', () {
      expect(
        ChatbotAccessPolicy.canUseChatbot(
          isReleaseMode: true,
          hasUser: false,
          isAnonymous: true,
        ),
        isTrue,
      );
    });

    test('allows anonymous in non-release', () {
      expect(
        ChatbotAccessPolicy.canUseChatbot(
          isReleaseMode: false,
          hasUser: true,
          isAnonymous: true,
        ),
        isTrue,
      );
    });

    test('allows anonymous in release', () {
      expect(
        ChatbotAccessPolicy.canUseChatbot(
          isReleaseMode: true,
          hasUser: true,
          isAnonymous: true,
        ),
        isTrue,
      );
    });

    test('allows non-anonymous in release', () {
      expect(
        ChatbotAccessPolicy.canUseChatbot(
          isReleaseMode: true,
          hasUser: true,
          isAnonymous: false,
        ),
        isTrue,
      );
    });
  });

  group('ChatbotAccessPolicy.shouldEnforceCredits', () {
    test('never enforces credits in non-release', () {
      expect(
        ChatbotAccessPolicy.shouldEnforceCredits(
          isReleaseMode: false,
          isAnonymous: true,
        ),
        isFalse,
      );
    });

    test('never enforces credits for anonymous in release', () {
      expect(
        ChatbotAccessPolicy.shouldEnforceCredits(
          isReleaseMode: true,
          isAnonymous: true,
        ),
        isFalse,
      );
    });

    test('never enforces credits for signed-in users', () {
      expect(
        ChatbotAccessPolicy.shouldEnforceCredits(
          isReleaseMode: true,
          isAnonymous: false,
        ),
        isFalse,
      );
    });
  });
}
