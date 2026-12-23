import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_guide_preferences_extractor.dart';

void main() {
  const extractor = ConversationGuidePreferencesExtractor();

  test('extracts only explicitly stated guide preferences', () {
    final result = extractor.extractFromUserMessage(
      'Call me Rohan. Reply in Hinglish, keep it simple and be direct. '
      "I'm a beginner. My main goal is financial independence.",
    );

    expect(result, <String, String>{
      'preferred_name': 'Rohan',
      'language': 'Hinglish',
      'detail_level': 'Simple steps',
      'coaching_style': 'Direct',
      'experience_level': 'Beginner',
      'primary_focus': 'Financial independence',
    });
  });

  test('does not infer preferences from an ordinary finance question', () {
    final result = extractor.extractFromUserMessage(
      'Should I invest ₹10,000 each month in mutual funds?',
    );

    expect(result, isEmpty);
  });

  test('normalizes the smart apostrophe entered by iOS', () {
    final result = extractor.extractFromUserMessage("I’m a beginner.");

    expect(result['experience_level'], 'Beginner');
  });

  test('does not treat a casual goal mention as a permanent priority', () {
    final result = extractor.extractFromUserMessage(
      'Tell me how an emergency fund works.',
    );

    expect(result, isEmpty);
  });
}
