import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';

void main() {
  final cases = jsonDecode(
      File('test/fixtures/reviewed_goal_update_cases.v2.json')
          .readAsStringSync()) as List;
  for (final item in cases) {
    test('shared v2 patch: ${item['name']}', () {
      final payload = item['payload'];
      void parse() {
        if (payload is! Map) throw const FormatException('Expected a payload');
        ReviewedGoalPatch(Map<String, dynamic>.from(payload));
      }

      if (item['valid'] == true) {
        expect(parse, returnsNormally);
      } else {
        expect(parse, throwsA(anything));
      }
    });
  }

  const wire =
      '{"mode":"chat","message":"Review the changed goal.","actions":[{"type":"update_goal","payload":{"goalRef":"sr_12345678-1234-4234-8234-123456789012","patch":{"stepUpPercent":null}}}]}';
  test('parser refuses writes absent independent negotiation and accepts v2',
      () {
    final service = GeminiChatService();
    expect(service.reviewedGoalEditsEnabled, isFalse);
    expect(service.parseResponseForTesting(wire).actions, isEmpty);
    expect(
        service
            .parseResponseForTesting(wire, toolContractEnabled: true)
            .actions,
        isEmpty);
    final parsed = service.parseResponseForTesting(wire,
        toolContractEnabled: true, reviewedActionContractVersion: 2);
    expect(parsed.actions.single.type, ChatbotActionType.updateGoal);
    expect(parsed.reviewedActionContractVersion, 2);
    expect(
        parsed.withToolHistory(
            requestIds: ['paid'], results: []).reviewedActionContractVersion,
        2);
  });

  test(
      'prompt advertises writes only behind explicit rollout gate and read tools',
      () {
    String prompt(GeminiChatService service, bool tools) =>
        service.buildPromptForTesting(
            history: [],
            memorySnapshot: {},
            latestUserInput: 'Change my goal',
            toolsEnabled: tools);
    expect(prompt(GeminiChatService(), true),
        isNot(contains('REVIEWED EXISTING GOAL EDITS (contract 2)')));
    expect(prompt(GeminiChatService(reviewedGoalEditsEnabled: true), false),
        isNot(contains('REVIEWED EXISTING GOAL EDITS (contract 2)')));
    expect(prompt(GeminiChatService(reviewedGoalEditsEnabled: true), true),
        contains('REVIEWED EXISTING GOAL EDITS (contract 2)'));
  });

  test(
      'private paid journal retains negotiated version without changing legacy JSON',
      () {
    SaraToolTurn start({int? version}) => SaraToolTurn.start(
        ownerUid: 'owner',
        conversationId: 'conversation',
        sourceKey: 'source',
        snapshotRevision: List.filled(64, 'a').join(),
        asOf: DateTime(2026),
        initialPrompt: 'Prompt',
        reviewedActionContractVersion: version);
    expect(
        start().toJson().containsKey('reviewedActionContractVersion'), isFalse);
    expect(
        SaraToolTurn.fromJson(
                jsonDecode(jsonEncode(start(version: 2).toJson())))
            .reviewedActionContractVersion,
        2);
    expect(() => start(version: 1), throwsFormatException);
  });
}
