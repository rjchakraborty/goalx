import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

void main() {
  final cases = jsonDecode(
      File('test/fixtures/sara_app_actions.v3.json')
          .readAsStringSync()) as List;
  final service = GeminiChatService(reviewedPreferencesEnabled: true);
  for (final row in cases) {
    test('app-action v3 corpus: ${row['name']}', () {
      final output = jsonEncode({
        'mode': 'chat',
        'message': 'Review this change.',
        'clarification': null,
        'actions': [
          {'type': row['type'], 'payload': row['payload']}
        ]
      });
      final parsed = service.parseResponseForTesting(output,
          toolContractEnabled: true, reviewedActionContractVersion: 3);
      expect(parsed.actions.length, row['valid'] == true ? 1 : 0);
      final legacy = service.parseResponseForTesting(output,
          toolContractEnabled: true, reviewedActionContractVersion: 2);
      expect(legacy.actions, isEmpty);
    });
  }
  test('v3 pending identity is distinct while old v2 identity remains stable',
      () {
    String hash(int? version) => SaathiCallableClient.requestHashForTesting(
        feature: 'chat',
        prompt: 'Exact pending prompt',
        tier: 'basic',
        toolContractVersion: 1,
        reviewedActionContractVersion: version);
    expect(hash(3), isNot(hash(2)));
    expect(hash(2), '4f8517534cdb6aa916e9c131f5f63d23c65cb32ec73c1b627959902f8933d61e');
    expect(hash(null), isNot(hash(3)));
  });
}
