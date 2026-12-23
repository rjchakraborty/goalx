import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/models/chat_message.dart';

void main() {
  final service = GeminiChatService();
  Map<String, dynamic> tool(String name, Map<String, dynamic> arguments,
          {String id = 'tool_request_001'}) =>
      {
        'version': 1,
        'requestId': id,
        'tool': name,
        'arguments': arguments,
      };
  Map<String, dynamic> response(Object? tools) => {
        'mode': 'chat',
        'message': 'Checking your records',
        'clarification': null,
        'toolRequests': tools,
      };

  test(
      'negotiated valid tools parse without gaining financial action authority',
      () {
    final parsed = service.parseResponseForTesting(
        jsonEncode(response([
          tool('list_goals', {'scope': 'all'}),
          tool('get_goal_preferences', {}, id: 'tool_request_002'),
        ])),
        toolContractEnabled: true);
    expect(parsed.toolRequests, hasLength(2));
    expect(parsed.hasActions, false);
    expect(parsed.clarification, isNull);
  });

  test('legacy clients reject tool fields including empty arrays and null', () {
    for (final value in [
      null,
      [],
      [
        tool('list_goals', {'scope': 'active'})
      ]
    ]) {
      final parsed =
          service.parseResponseForTesting(jsonEncode(response(value)));
      expect(parsed.toolRequests, isEmpty);
      expect(parsed.hasActions, false);
      expect(parsed.message, contains('Nothing was applied'));
    }
  });

  test('invalid tool requests reject the entire batch', () {
    for (final invalid in [
      tool('transfer_money', {'amount': 100}),
      tool('get_goal', {'goalUuid': 'invented'}),
      tool('open_app_destination', {'destination': '/arbitrary'}),
      tool('list_goals', {'scope': 'all', 'ownerUid': 'other'}),
      tool(
          'get_goal_schedule', {'goalRef': 'issued', 'asOfDate': '2026-02-30'}),
      tool('list_accounts', {'scope': 'all', 'pageSize': 100}),
    ]) {
      final parsed = service.parseResponseForTesting(
          jsonEncode(response([
            tool('list_goals', {'scope': 'all'}),
            invalid,
          ])),
          toolContractEnabled: true);
      expect(parsed.toolRequests, isEmpty);
      expect(parsed.hasActions, false);
      expect(parsed.message, contains('Nothing was applied'));
    }
  });

  test('tool duplicates and navigation mixed with another request are rejected',
      () {
    for (final values in [
      [
        tool('list_goals', {'scope': 'all'}),
        tool('list_accounts', {'scope': 'all'})
      ],
      [
        tool('open_app_destination', {'destination': 'settings'}),
        tool('list_goals', {'scope': 'all'}, id: 'tool_request_002')
      ],
    ]) {
      expect(
          service
              .parseResponseForTesting(jsonEncode(response(values)),
                  toolContractEnabled: true)
              .toolRequests,
          isEmpty);
    }
  });

  test('tools cannot mix with clarification actions HTML or a final plan', () {
    final base = response([tool('get_goal_preferences', {})]);
    for (final mixed in [
      {...base, 'mode': 'final_plan'},
      {...base, 'html': '<html>not a tool result</html>'},
      {
        ...base,
        'actions': [
          {
            'type': 'create_account',
            'payload': {'name': 'New', 'balance': 100}
          }
        ]
      },
      {
        ...base,
        'clarification': {
          'prompt': 'Which goal?',
          'field': 'goal',
          'inputType': 'text',
          'options': [],
          'recommendedOptionId': null
        }
      },
    ]) {
      final parsed = service.parseResponseForTesting(jsonEncode(mixed),
          toolContractEnabled: true);
      expect(parsed.toolRequests, isEmpty);
      expect(parsed.hasActions, false);
      expect(parsed.clarification, isNull);
    }
  });

  test('negotiated chat rejects final plans even without a tool request', () {
    for (final value in [
      {'mode': 'final_plan', 'message': 'Plan', 'html': '<html>Plan</html>'},
      {'mode': 'final_plan', 'message': 'Plan', 'toolRequests': []},
      {'mode': 'chat', 'message': 'Plan', 'html': '<html>Plan</html>'},
    ]) {
      final parsed = service.parseResponseForTesting(jsonEncode(value),
          toolContractEnabled: true);
      expect(parsed.mode.name, 'chat');
      expect(parsed.html, isNull);
      expect(parsed.message, contains('Nothing was applied'));
    }
  });

  test(
      'tool prompts omit private journal and registry while preserving latest answer',
      () {
    final prompt = service.buildPromptForTesting(
        history: [],
        memorySnapshot: {
          '_saraToolTurns': {'secret': 'PRIVATE-ARCHIVED-PROMPT'},
          '_saraLookupRetirements': {'secret': 'PRIVATE-RETIREMENT'},
          '_saraToolTurn': {
            'ownerUid': 'PRIVATE-OWNER',
            'readerRegistry': {'uuid': 'PRIVATE-UUID'}
          },
          'monthly_income': 50000
        },
        latestUserInput: 'Use 2750, not the earlier 2500.',
        toolsEnabled: true,
        toolExchanges: [
          {
            'round': 1,
            'results': [
              {'source': 'goalx_local_records', 'balance': '2750'}
            ]
          }
        ]);
    expect(prompt, contains('toolRequests'));
    expect(prompt, contains('goalDetails'));
    expect(prompt, contains('accountDetails'));
    expect(prompt, contains('goalRef'));
    expect(prompt, contains('accountRef'));
    expect(prompt, contains('Use 2750, not the earlier 2500.'));
    expect(prompt, contains('goalx_local_records'));
    expect(prompt, isNot(contains('PRIVATE-OWNER')));
    expect(prompt, isNot(contains('PRIVATE-UUID')));
    expect(prompt, isNot(contains('PRIVATE-ARCHIVED-PROMPT')));
    expect(prompt, isNot(contains('PRIVATE-RETIREMENT')));
    expect(utf8.encode(prompt).length, lessThanOrEqualTo(20000));
  });

  test(
      'follow-up context preserves the exact offered choices and latest answer',
      () {
    final prompt = service.buildPromptForTesting(
        history: [
          ChatMessage(text: 'Which account?', isBot: true, resultData: {
            'clarification': {
              'prompt': 'Which account?',
              'field': 'accountRef',
              'inputType': 'choice',
              'recommendedOptionId': null,
              'options': [
                {
                  'id': 'salary',
                  'label': 'Salary account',
                  'value': 'Use account reference issued-account-1'
                },
                {
                  'id': 'reserve',
                  'label': 'Reserve account',
                  'value': 'Use account reference issued-account-2'
                }
              ]
            }
          })
        ],
        memorySnapshot: {},
        latestUserInput: 'The second one, not salary.',
        toolsEnabled: true);
    expect(prompt, contains('issued-account-2'));
    expect(prompt, contains('Reserve account'));
    expect(prompt, contains('The second one, not salary.'));
  });
}
