import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('AI services do not log prompts or raw model responses', () {
    final gemini = File(
      'lib/modules/ai_chatbot/services/gemini_chat_service.dart',
    ).readAsStringSync();
    final suggestions = File(
      'lib/modules/ai_chatbot/services/answer_suggestion_service.dart',
    ).readAsStringSync();

    expect(gemini, isNot(contains('response: \$text')));
    expect(gemini, isNot(contains('Raw response was: \$rawResponse')));
    expect(suggestions, isNot(contains('prompt: \$prompt')));
    expect(suggestions, isNot(contains('Failed to parse: "\$preview"')));
  });
}
