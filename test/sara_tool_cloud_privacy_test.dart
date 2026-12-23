import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_memory_service.dart';

void main() {
  Map<String, dynamic> local() => {
        'guide_profile': {'language': 'Hinglish'},
        '_conversationBinding': {
          'ownerUid': 'owner',
          'conversationId': 'conversation'
        },
        '_saraToolTurn': {
          'initialPrompt': 'PRIVATE-PAID-PROMPT',
          'bootstrapGoalRead': {'goalRef': 'PRIVATE-BOOTSTRAP-REFERENCE'},
          'rounds': [
            {
              'readerRegistry': {'uuid': 'PRIVATE-RECORD-UUID'}
            }
          ]
        },
        '_saraToolTurns': {'saved': 'PRIVATE-ARCHIVED-PROMPT'},
        '_saraLookupRetirements': {
          'requestHash': 'PRIVATE-RETIREMENT-METADATA'
        },
      };

  test('conversation cloud memory excludes only the private recovery journal',
      () {
    final memory = local();
    final original = jsonEncode(memory);
    final cloud = ConversationMemoryService.cloudCollectedData(memory);
    expect(cloud.containsKey('_saraToolTurn'), false);
    expect(cloud.containsKey('_saraToolTurns'), false);
    expect(cloud.containsKey('_saraLookupRetirements'), false);
    expect(cloud['guide_profile'], memory['guide_profile']);
    expect(cloud['_conversationBinding'], memory['_conversationBinding']);
    expect(jsonEncode(memory), original);
    expect(memory.containsKey('_saraToolTurn'), true);
  });

  test(
      'actual context cloud payload cannot leak registry or saved paid prompts',
      () {
    final context = ConversationContext(
        userId: 'owner',
        uuid: 'conversation',
        collectedData: jsonEncode(local()),
        transcript: '[]');
    final before = context.collectedData;
    final payload = ConversationMemoryService.cloudContextPayload(context);
    final encoded = jsonEncode(payload);
    expect(encoded, isNot(contains('_saraToolTurn')));
    expect(encoded, isNot(contains('PRIVATE-PAID-PROMPT')));
    expect(encoded, isNot(contains('PRIVATE-BOOTSTRAP-REFERENCE')));
    expect(encoded, isNot(contains('PRIVATE-RECORD-UUID')));
    expect(encoded, isNot(contains('PRIVATE-ARCHIVED-PROMPT')));
    expect(encoded, isNot(contains('PRIVATE-RETIREMENT-METADATA')));
    expect(payload['userId'], 'owner');
    expect(payload['uuid'], 'conversation');
    expect(payload['transcript'], '[]');
    expect(jsonDecode(payload['collectedData'] as String)['guide_profile'],
        {'language': 'Hinglish'});
    expect(context.collectedData, before);
  });
}
