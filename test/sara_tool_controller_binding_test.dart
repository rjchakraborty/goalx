import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/data/local/hive/adapters/conversation_context_adapter.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/ai_chatbot_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:hive/hive.dart';

const first = '10000000-0000-4000-8000-000000000001';
const second = '10000000-0000-4000-8000-000000000002';
const last = '10000000-0000-4000-8000-000000000003';

SaraToolTurn turn() => SaraToolTurn.start(
    ownerUid: 'owner-a',
    conversationId: 'conversation-a',
    sourceKey: 'source-a',
    snapshotRevision: 'a' * 64,
    asOf: DateTime(2026, 10, 21),
    initialPrompt: 'A bounded private lookup prompt');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('saved retry stays unavailable while pending status is being checked', () {
    final controller = AIChatbotController();
    controller.isRecoveringRequests.value = true;
    // The busy gate must not consult an unbound owner or start another recovery.
    expect(controller.canRetrySavedRequest, false);
    controller.isRecoveringRequests.value = false;
    controller.isHydratingConversation.value = true;
    expect(controller.canRetrySavedRequest, false);
  });

  test('saved request retry requires exact identity and an unanswered round',
      () {
    bool eligible(SaraToolTurn value,
            {String owner = 'owner-a',
            String conversation = 'conversation-a',
            String source = 'source-a'}) =>
        AIChatbotController.toolTurnCanRetry(value,
            ownerUid: owner, conversationId: conversation, sourceKey: source);
    final pending = turn().appendRound('Original prompt');
    expect(eligible(pending), true);
    expect(eligible(turn()), false);
    expect(eligible(pending, owner: 'owner-b'), false);
    expect(eligible(pending, conversation: 'conversation-b'), false);
    expect(eligible(pending, source: 'source-b'), false);
    final completed = pending.captureResponse(0,
        requestId: 'request-a',
        rawResponse: '{"message":"Done"}',
        model: 'model');
    expect(eligible(completed), false);
    expect(pending.rounds.single.prompt, 'Original prompt');
  });

  test(
      'completed reads can resume an unbuilt continuation without replaying navigation',
      () {
    bool eligible(SaraToolTurn value) => AIChatbotController.toolTurnCanRetry(
        value, ownerUid: 'owner-a', conversationId: 'conversation-a',
        sourceKey: 'source-a');
    final request = SaraToolRequest(requestId: 'lookup_0001',
        tool: SaraToolName.listAccounts, arguments: {'scope': 'active'});
    final response = jsonEncode({'mode': 'chat', 'message': '',
      'toolRequests': [request.toJson()], 'clarification': null});
    final captured = turn().appendRound('Original prompt').captureResponse(0,
        requestId: 'paid-request', rawResponse: response, model: 'model');
    SaraToolTurn withResult(SaraToolOutcome outcome,
        {SaraToolName tool = SaraToolName.listAccounts}) =>
        captured.captureToolResults(0, results: [SaraToolResult(
          requestId: request.requestId, tool: tool, outcome: outcome,
          data: outcome == SaraToolOutcome.success ? {'items': []} : null,
        ).toJson()], readerRegistry: {});
    expect(eligible(captured), false);
    expect(eligible(withResult(SaraToolOutcome.success)), true);
    expect(eligible(withResult(SaraToolOutcome.stale)), false);
    expect(eligible(withResult(SaraToolOutcome.success,
        tool: SaraToolName.openAppDestination)), false);
    final finalAnswer = turn().appendRound('Original prompt').captureResponse(0,
        requestId: 'paid-final', rawResponse: '{"mode":"chat","message":"Done"}',
        model: 'model').captureToolResults(0, results: [], readerRegistry: {});
    expect(eligible(finalAnswer), false);
  });

  test(
      'orphan retirement classification rejects financial or ambiguous payloads',
      () {
    final tool = SaraToolRequest(
        requestId: 'lookup_0001',
        tool: SaraToolName.listGoals,
        arguments: {'scope': 'active'}).toJson();
    final base = <String, dynamic>{
      'mode': 'chat',
      'message': 'Checking records',
      'toolRequests': [tool],
      'clarification': null
    };
    bool eligible(Object? raw) =>
        AIChatbotController.isStrictNonfinancialToolResponse(jsonEncode(raw));
    expect(eligible(base), true);
    expect(eligible({...base, 'actions': []}), true);
    for (final raw in [
      {
        ...base,
        'actions': [
          {'type': 'create_goal'}
        ]
      },
      {...base, 'actions': null},
      {...base, 'mode': 'final_plan'},
      {...base, 'html': '<html>Plan</html>'},
      {
        ...base,
        'clarification': {'question': 'Choose'}
      },
      {...base, 'unknownAuthority': true},
      {...base, 'toolRequests': []},
      {
        ...base,
        'toolRequests': [tool, tool]
      },
      {
        ...base,
        'toolRequests': [
          {...tool, 'tool': 'transfer_money'}
        ]
      },
      {
        ...base,
        'toolRequests': [
          {
            ...tool,
            'arguments': {'goalUuid': 'untrusted'}
          }
        ]
      },
      [],
      null
    ]) {
      expect(eligible(raw), false);
    }
    expect(AIChatbotController.isStrictNonfinancialToolResponse('invalid JSON'),
        false);
  });

  test(
      'terminal navigation checkpoint requires exact accepted goal route proof',
      () {
    final request = SaraToolRequest(
        requestId: 'navigate_001',
        tool: SaraToolName.openAppDestination,
        arguments: {'destination': 'goalDetails', 'goalRef': 'opaque-goal'});
    final result = SaraToolResult(
        requestId: request.requestId,
        tool: request.tool,
        outcome: SaraToolOutcome.success,
        data: {
          'destination': 'goalDetails',
          'navigationStatus': 'accepted',
          'mayMaterializeOccurrences': true
        });
    SaraToolTurn checkpoint(List<Map<String, dynamic>> requests,
            List<Map<String, dynamic>> results) =>
        turn()
            .appendRound('open selected goal')
            .captureResponse(0,
                requestId: first,
                rawResponse: jsonEncode({'toolRequests': requests}),
                model: 'test-model')
            .captureToolResults(0, results: results, readerRegistry: {});
    expect(
        AIChatbotController.terminalNavigationCheckpointMatches(
            checkpoint([request.toJson()], [result.toJson()]), request, result),
        true);
    final read = SaraToolRequest(
        requestId: 'list_goals_01',
        tool: SaraToolName.listGoals,
        arguments: {'scope': 'active'});
    for (final requests in <List<Map<String, dynamic>>>[
      [],
      [read.toJson()],
      [request.toJson(), read.toJson()],
      [
        {...request.toJson(), 'requestId': 'different_01'}
      ]
    ]) {
      expect(
          AIChatbotController.terminalNavigationCheckpointMatches(
              checkpoint(requests, [result.toJson()]), request, result),
          false);
    }
    expect(
        AIChatbotController.terminalNavigationCheckpointMatches(
            turn().appendRound('not yet executed'), request, result),
        false);
    final failed = SaraToolResult(
        requestId: request.requestId,
        tool: request.tool,
        outcome: SaraToolOutcome.stale,
        data: result.data);
    expect(
        AIChatbotController.terminalNavigationCheckpointMatches(
            checkpoint([request.toJson()], [failed.toJson()]), request, failed),
        false);
    expect(
        AIChatbotController.terminalNavigationCheckpointMatches(
            checkpoint([request.toJson()], [failed.toJson()]), request, result),
        false);
  });

  test('resume binding requires exact owner conversation and latest source',
      () {
    final saved = turn();
    bool matches(String owner, String conversation, String source) =>
        AIChatbotController.toolTurnMatchesSource(saved,
            ownerUid: owner, conversationId: conversation, sourceKey: source);
    expect(matches('owner-a', 'conversation-a', 'source-a'), true);
    expect(matches('owner-b', 'conversation-a', 'source-a'), false);
    expect(matches('owner-a', 'conversation-b', 'source-a'), false);
    expect(matches('owner-a', 'conversation-a', 'latest-correction'), false);
    expect(matches('owner-a', 'conversation-a', 'source-a:tool:1'), false);
  });

  test('only exact paid-stage keys qualify, never broad prefixes', () {
    for (final key in ['source-a', 'source-a:tool:1', 'source-a:tool:2']) {
      expect(
          AIChatbotController.toolPendingSourceMatches('source-a', key), true);
    }
    for (final key in [
      'source-ab',
      'source-a:tool:0',
      'source-a:tool:01',
      'source-a:tool:3',
      'source-a:tool:1:extra',
      'source-b:tool:1'
    ]) {
      expect(
          AIChatbotController.toolPendingSourceMatches('source-a', key), false);
    }
  });

  test(
      'latest follow-up may reuse matching registry but never the old prompt source',
      () {
    final previous = turn();
    expect(
        AIChatbotController.toolTurnCanRestoreRegistry(previous,
            ownerUid: 'owner-a',
            conversationId: 'conversation-a',
            revision: 'a' * 64),
        true);
    expect(
        AIChatbotController.toolTurnMatchesSource(previous,
            ownerUid: 'owner-a',
            conversationId: 'conversation-a',
            sourceKey: 'new-follow-up'),
        false);
    for (final binding in [
      ('owner-b', 'conversation-a', 'a' * 64),
      ('owner-a', 'conversation-b', 'a' * 64),
      ('owner-a', 'conversation-a', 'b' * 64),
    ]) {
      expect(
          AIChatbotController.toolTurnCanRestoreRegistry(previous,
              ownerUid: binding.$1,
              conversationId: binding.$2,
              revision: binding.$3),
          false);
    }
  });

  test('final bot provenance covers all stages and legacy singular IDs', () {
    final bot = ChatMessage(text: 'Final answer', isBot: true, resultData: {
      'saathiRequestId': last,
      'saathiRequestIds': [first, second, last, first],
    });
    expect(
        AIChatbotController.requestIdsForMessage(bot), {first, second, last});
    expect(
        AIChatbotController.requestIdsForMessage(ChatMessage(
            text: 'Legacy',
            isBot: true,
            resultData: {'saathiRequestId': first})),
        {first});
    expect(AIChatbotController.requestIdsForMessage(bot.copyWith(isBot: false)),
        isEmpty);
    expect(
        AIChatbotController.requestIdsForMessage(
            ChatMessage(text: 'Invalid', isBot: true, resultData: {
          'saathiRequestIds': [null, 1, 'not-a-provider-id']
        })),
        isEmpty);
  });

  test(
      'actual role transcript and historical message map both preserve paid IDs',
      () {
    final roleTranscript = jsonEncode([
      {
        'role': 'user',
        'resultData': {
          'saathiRequestIds': [last]
        }
      },
      {
        'role': 'bot',
        'resultData': {
          'saathiRequestId': last,
          'saathiRequestIds': [first, second, last]
        }
      },
    ]);
    expect(AIChatbotController.requestIdsInTranscript(roleTranscript),
        {first, second, last});
    final legacy = ChatMessage(
        text: 'Persisted', isBot: true, resultData: {'saathiRequestId': first});
    expect(
        AIChatbotController.requestIdsInTranscript(
            jsonEncode([legacy.toMap()])),
        {first});
    expect(
        AIChatbotController.requestIdsInTranscript(jsonEncode([
          {
            'role': 'user',
            'isBot': true,
            'resultData': {'saathiRequestId': first}
          },
        ])),
        isEmpty);
    expect(AIChatbotController.requestIdsInTranscript('{invalid'), isEmpty);
    expect(AIChatbotController.requestIdsInTranscript('{}'), isEmpty);
  });

  test(
      'intermediate or malformed tool payload is never a final recovered answer',
      () {
    expect(
        AIChatbotController.isIntermediateToolResponse(
            '{"mode":"chat","toolRequests":[{"tool":"list_goals"}]}'),
        true);
    expect(
        AIChatbotController.isIntermediateToolResponse(
            '{"mode":"chat","toolRequests":"invalid"}'),
        true);
    expect(
        AIChatbotController.isIntermediateToolResponse(
            '{"mode":"chat","message":"Answer","toolRequests":[]}'),
        false);
    expect(
        AIChatbotController.isIntermediateToolResponse(
            '{"mode":"chat","message":"Legacy answer"}'),
        false);
  });

  test(
      'paid response proof survives actual Hive close reopen without model defaults',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('sara_controller_binding_');
    try {
      Hive.init(directory.path);
      if (!Hive.isAdapterRegistered(ConversationContextAdapter.typeIdValue)) {
        Hive.registerAdapter(ConversationContextAdapter());
      }
      var box = await Hive.openBox<ConversationContext>('controller_binding');
      final transcript = jsonEncode([
        {
          'role': 'bot',
          'text': 'Final answer',
          'resultData': {
            'saathiRequestId': last,
            'saathiRequestIds': [first, second, last],
          }
        },
      ]);
      final context = ConversationContext(
          userId: 'owner-a',
          uuid: 'context-a',
          transcript: transcript,
          collectedData: jsonEncode({'_saraToolTurn': turn().toJson()}))
        ..id = 7;
      await box.put(7, context);
      await box.flush();
      await box.close();
      box = await Hive.openBox<ConversationContext>('controller_binding');
      final durable = box.get(7)!;
      expect(durable.id, 7);
      expect(durable.userId, 'owner-a');
      expect(durable.uuid, 'context-a');
      expect(durable.transcript, transcript);
      expect(AIChatbotController.requestIdsInTranscript(durable.transcript),
          {first, second, last});
      expect(
          SaraToolTurn.fromJson(durable.collectedDataMap['_saraToolTurn'])
              .sourceKey,
          'source-a');
      await box.close();
    } finally {
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });

  test(
      'unpersisted cached proof cannot authorize acknowledgement from actual Hive',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('sara_durable_readback_');
    try {
      Hive.init(directory.path);
      if (!Hive.isAdapterRegistered(ConversationContextAdapter.typeIdValue)) {
        Hive.registerAdapter(ConversationContextAdapter());
      }
      final box = await Hive.openBox<ConversationContext>('durable_readback');
      final stored = ConversationContext(userId: 'owner-a', uuid: 'context-a')
        ..id = 7;
      await box.put(7, stored);
      await box.flush();
      final cached = ConversationContext.fromJson(stored.toJson())
        ..id = 7
        ..transcript = jsonEncode([
          {
            'role': 'bot',
            'resultData': {'saathiRequestId': first}
          }
        ]);
      expect(AIChatbotController.requestIdsInTranscript(cached.transcript),
          {first});
      ConversationContext? read(
              {String owner = 'owner-a',
              String uuid = 'context-a',
              int id = 7}) =>
          AIChatbotController.readToolContextFromBox(box,
              ownerUid: owner, contextUuid: uuid, contextId: id);
      expect(AIChatbotController.requestIdsInTranscript(read()!.transcript),
          isEmpty);
      expect(read(owner: 'owner-b'), isNull);
      expect(read(uuid: 'other-context'), isNull);
      expect(read(id: 0), isNull);
      read()!.transcript = cached.transcript;
      expect(AIChatbotController.requestIdsInTranscript(read()!.transcript),
          isEmpty);
      await box.put(7, cached);
      await box.flush();
      expect(AIChatbotController.requestIdsInTranscript(read()!.transcript),
          {first});
      expect(read()!.id, 7);
      await box.close();
      expect(read(), isNull);
    } finally {
      await Hive.close();
      await directory.delete(recursive: true);
    }
  });
}
