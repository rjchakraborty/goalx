import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_insights_service.dart';

void main() {
  test('accepts a complete summary object and bounds tags', () {
    final parsed = ConversationInsightsService.parseSummaryResponse(
      '{"title":"Debt plan","description":"Review essential costs first.",'
      '"tags":["Debt","Budget","Savings","Income","Rent","Extra"]}',
    );
    expect(parsed.title, 'Debt plan');
    expect(parsed.description, 'Review essential costs first.');
    expect(parsed.tags, ['debt', 'budget', 'savings', 'income', 'rent']);
  });

  test('rejects malformed or incomplete paid output without fabricating it',
      () {
    for (final raw in [
      'No JSON summary here',
      '{"tags":["finance"]}',
      '{"title":"","description":"Text"}',
      '{"title":"Title","description":""}',
    ]) {
      expect(
        () => ConversationInsightsService.parseSummaryResponse(raw),
        throwsFormatException,
      );
    }
  });
}
