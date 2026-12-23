import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/saved_plan_content.dart';

void main() {
  const html = '<html><head><title>Plan</title></head>'
      '<body><p>Save 4167 monthly</p></body></html>';
  ChatMessage plan(Object? content) => ChatMessage(
          text: 'Your plan',
          isBot: true,
          type: MessageType.htmlPreview,
          resultData: {
            'htmlId': 'plan-id',
            'htmlContent': content,
            'saathiRequestId': 'original-request'
          });

  test('saved message survives JSON storage without a process cache', () {
    final original = plan(html);
    final restored = ChatMessage.fromMap(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(original.toMap()))));
    expect(SavedPlanContent.read(restored), contains('Save 4167 monthly'));
    expect(restored.storageId, original.storageId);
    expect(restored.resultData?['saathiRequestId'], 'original-request');
  });
  test('stored HTML must still pass the passive content boundary', () {
    for (final value in [
      null,
      42,
      '<p>Fragment</p>',
      '<html><head></head><body><script>alert(1)</script></body></html>',
      '<html><head></head><body><img src="https://example.test/x"></body></html>'
    ]) {
      expect(SavedPlanContent.read(plan(value)), isNull);
    }
  });
  test('user messages and ordinary text cannot become saved plans', () {
    expect(SavedPlanContent.read(plan(html).copyWith(isBot: false)), isNull);
    expect(SavedPlanContent.read(plan(html).copyWith(type: MessageType.text)),
        isNull);
  });
  test('legacy preview stays identifiable without invented HTML', () {
    final legacy = ChatMessage(
        text: 'Plan',
        isBot: true,
        type: MessageType.htmlPreview,
        resultData: {'htmlId': 'old', 'saathiRequestId': 'retained-request'});
    expect(SavedPlanContent.read(legacy), isNull);
    expect(legacy.resultData?['saathiRequestId'], 'retained-request');
  });
}
