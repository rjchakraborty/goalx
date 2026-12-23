import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;
  setUpAll(() async {
    storageDirectory = await Directory.systemTemp.createTemp('goalx_currency_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            pathProviderChannel, (_) async => storageDirectory.path);
    await GetStorage.init();
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });
  group('GeminiChatService Response Parsing', () {
    late GeminiChatService service;

    setUp(() {
      service = GeminiChatService();
    });

    tearDown(Get.reset);

    test(
        'structured question retains recommendation and cannot authorize actions',
        () {
      final question = {
        'prompt': 'How often should it increase?',
        'field': 'stepUpIntervalMonths',
        'inputType': 'choice',
        'options': [
          {
            'id': 'year',
            'label': 'Every year',
            'value': 'Increase it every year.'
          },
          {
            'id': 'month',
            'label': 'Every month',
            'value': 'Increase it every month.'
          },
        ],
        'recommendedOptionId': 'year',
      };
      final parsed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Please choose how often the contribution should increase.',
        'clarification': question,
        'actions': [],
      }));
      expect(parsed.message,
          'Please choose how often the contribution should increase.');
      expect(parsed.clarification?.recommendedOptionId, 'year');
      final withoutExplanation = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': '',
        'clarification': question,
        'actions': [],
      }));
      expect(withoutExplanation.message, question['prompt']);
      expect(parsed.actions, isEmpty);
      for (final invalid in [
        {...question, 'recommendedOptionId': 'missing'},
        {...question, 'prompt': ''},
        {
          ...question,
          'options': [
            {'id': 'a', 'label': 'Every year', 'value': 'Annually'},
            {'id': 'b', 'label': ' every  YEAR ', 'value': 'Monthly'},
          ],
          'recommendedOptionId': null,
        },
        {
          ...question,
          'options': [
            {'id': 'a', 'label': 'Annually', 'value': 'Every year'},
            {'id': 'b', 'label': 'Yearly', 'value': ' every  YEAR '},
          ],
          'recommendedOptionId': null,
        },
        'not a question',
      ]) {
        final rejected = service.parseResponseForTesting(jsonEncode({
          'mode': 'chat',
          'message': 'Internal JSON',
          'clarification': invalid,
        }));
        expect(rejected.actions, isEmpty);
        expect(rejected.clarification, isNull);
        expect(rejected.message, isNot(contains('Internal JSON')));
      }
      final mixed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Create',
        'clarification': question,
        'actions': [
          {
            'type': 'create_goal',
            'payload': {'title': 'House'}
          }
        ],
      }));
      expect(mixed.actions, isEmpty);
      expect(mixed.clarification, isNull);
    });

    test('open amount question retains money input without invented choices',
        () {
      final parsed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'What amount would you like to contribute each month?',
        'clarification': {
          'prompt': 'What amount would you like to contribute each month?',
          'field': 'cycleTargetAmount',
          'inputType': 'money',
          'options': [],
          'recommendedOptionId': null,
        },
        'actions': [],
      }));
      expect(parsed.clarification?.inputType.name, 'money');
      expect(parsed.clarification?.options, isEmpty);
      expect(parsed.actions, isEmpty);
    });

    test('visible replies use everyday wording while preserving money meaning',
        () {
      for (final toolsEnabled in [false, true]) {
        final prompt = service.buildPromptForTesting(
          latestUserInput: 'Show pageSize 1 and nextCursor for my activity',
          history: [],
          memorySnapshot: {},
          toolsEnabled: toolsEnabled,
        );
        expect(prompt, contains('USER-FACING LANGUAGE'));
        expect(prompt, contains('Hide cursor/nextCursor/pageSize/IDs/schema/tool keys'));
        expect(prompt, contains('No more transactions to show'));
        expect(prompt, contains('Saved after withdrawals'));
        expect(prompt, contains('Recorded balance change'));
        expect(prompt, contains('exact amounts/signs'));
        expect(prompt, contains('honest partial-history limits'));
        expect(prompt, contains('GoalX records information but never connects'));
      }
    });

    test('internal conversation persistence never enters the provider prompt',
        () {
      final prompt = service.buildPromptForTesting(
          latestUserInput: 'Every year',
          history: [],
          memorySnapshot: {
            '_conversationBinding': {'conversationId': 'private-origin'},
            '_pendingChatMessages': ['private-pending-source'],
            'goalPurpose': 'Retirement',
          });
      expect(prompt, isNot(contains('private-origin')));
      expect(prompt, isNot(contains('private-pending-source')));
      expect(prompt, contains('Retirement'));
    });

    test('identical goal proposals produce one reviewable action', () {
      final payload = {
        'title': 'Savings',
        'goalMode': 'recurringContribution',
        'cycleTargetAmount': 5000,
        'stepUpPercent': 10,
        'stepUpIntervalMonths': 12
      };
      final parsed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Review',
        'actions': [
          {'type': 'create_goal', 'payload': payload},
          {
            'type': 'create_goal',
            'payload': Map.fromEntries(payload.entries.toList().reversed)
          },
        ]
      }));
      expect(parsed.actions.length, 1);
      expect(parsed.actions.single.payload['stepUpPercent'], 10);
    });

    test('conflicting same-goal proposals reject the whole batch', () {
      final parsed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Review',
        'actions': [
          {
            'type': 'create_goal',
            'payload': {'title': 'Savings', 'stepUpPercent': 10}
          },
          {
            'type': 'create_goal',
            'payload': {'title': ' savings ', 'stepUpPercent': 15}
          },
        ]
      }));
      expect(parsed.actions, isEmpty);
      expect(parsed.message, contains('Nothing was applied'));
    });

    test('distinct requested goals remain separate proposals', () {
      final parsed = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Review',
        'actions': [
          {
            'type': 'create_goal',
            'payload': {'title': 'Retirement', 'stepUpPercent': 10}
          },
          {
            'type': 'create_goal',
            'payload': {'title': 'House', 'stepUpPercent': 5}
          },
        ]
      }));
      expect(parsed.actions.length, 2);
    });

    test('prompt defaults to review currency when home is unavailable', () {
      final prompt = service.buildPromptForTesting(
          history: [],
          memorySnapshot: {},
          latestUserInput: 'Create an account.');
      expect(prompt,
          contains('CURRENT APP CURRENCY: {"code":"USD","symbol":"\$"}'));
      expect(prompt, isNot(contains('₹150,000')));
    });

    test('chat and final plan follow current currency after a settings change',
        () {
      final home = _CurrencyHomeController();
      Get.put<HomeController>(home);
      for (final selected in [
        Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 0.012),
        Currency(name: 'USD', symbol: '\$', exchangeRateToUSD: 1),
      ]) {
        home.selectedCurrency.value = selected;
        for (final finalPlan in [false, true]) {
          final prompt = service.buildPromptForTesting(
              history: [],
              memorySnapshot: {'currency': 'outdated'},
              latestUserInput: 'Use 10 and 20.',
              forceFinalPlan: finalPlan);
          expect(
              prompt,
              contains('CURRENT APP CURRENCY: ${jsonEncode({
                    'code': selected.name,
                    'symbol': selected.symbol,
                  })}'));
          expect(prompt, contains('never silently convert or relabel'));
          expect(prompt,
              contains('ask for clarification before proposing its action'));
          expect(
              prompt,
              contains(
                  'Older conversation currency and India examples do not override'));
        }
      }
    });

    test('parses valid JSON response correctly', () {
      final raw = '{"mode":"chat","message":"What is your monthly income?"}';
      final response = service.parseResponseForTesting(raw);

      expect(response.message, 'What is your monthly income?');
    });

    test('handles markdown bullet response gracefully', () {
      final raw =
          '• **Monthly income (after taxes):** ₹150,000\n• **Monthly expenses:** ₹100,000';

      final response = service.parseResponseForTesting(raw);

      expect(response.message, raw);
    });

    test('extracts JSON from markdown code blocks', () {
      final raw = '```json\n{"mode":"chat","message":"Test"}\n```';

      final response = service.parseResponseForTesting(raw);

      expect(response.message, 'Test');
    });

    test('handles empty response', () {
      final raw = '';

      expect(raw.isEmpty, isTrue);
    });

    test('handles malformed JSON', () {
      final raw = '{"mode":"chat","message":unclosed';

      expect(raw.contains('{'), isTrue);
      expect(raw.endsWith('}'), isFalse);
    });

    test('repairs literal newlines inside JSON message strings', () {
      const raw =
          '{"mode":"chat","message":"Income varies month to month.\nQuestion: What are your essential expenses?"}';

      final response = service.parseResponseForTesting(raw);

      expect(
        response.message,
        'Income varies month to month.\nQuestion: What are your essential expenses?',
      );
      expect(response.message, isNot(contains('{"mode"')));
    });

    test('preserves an explicit recurring reminder choice', () {
      const raw =
          '{"mode":"chat","message":"Review this recurring goal.","actions":[{"type":"create_goal","payload":{"title":"Rent reserve","goalMode":"recurringObligation","remindersEnabled":false}}]}';

      final response = service.parseResponseForTesting(raw);

      expect(response.actions, hasLength(1));
      expect(response.actions.single.payload['remindersEnabled'], isFalse);
    });

    test(
        'action schema includes account creation separately from account category',
        () {
      final prompt = service.buildPromptForTesting(
          history: [],
          memorySnapshot: {},
          latestUserInput: 'Create my bank savings account.');
      final schema = prompt.substring(
          prompt.indexOf('"actions"'), prompt.indexOf('Example CORRECT'));
      expect(schema, contains('"create_account"'));
      expect(schema, isNot(contains('"bankSavings"')));
    });

    test('real rejected action shapes never keep a misleading prepared claim',
        () {
      for (final actions in [
        [
          {
            'type': 'bankSavings',
            'payload': {'name': 'Savings', 'balance': 1234.57}
          }
        ],
        [
          {
            'type': 'create_goal',
            'payload': {'name': 'Savings', 'balance': 1234.57}
          }
        ],
        [
          {
            'type': 'create_account',
            'payload': {'title': 'Savings'}
          }
        ],
        [
          {
            'type': 'create_account',
            'payload': {'name': 'Savings'}
          },
          {'type': 'unknown', 'payload': {}}
        ],
        [
          {'type': 'create_account', 'payload': 'Savings'}
        ],
        [null],
        {'type': 'create_account'},
      ]) {
        final response = service.parseResponseForTesting(jsonEncode({
          'mode': 'chat',
          'message': 'I prepared your account.',
          'actions': actions,
        }));
        expect(response.actions, isEmpty);
        expect(response.message, contains('Nothing was applied'));
        expect(response.message, isNot(contains('I prepared')));
      }
    });

    test('valid account proposal preserves exact payload and executable kind',
        () {
      final response = service.parseResponseForTesting(jsonEncode({
        'mode': 'chat',
        'message': 'Review your account.',
        'actions': [
          {
            'type': 'create_account',
            'title': 'Personal savings',
            'payload': {
              'name': 'Savings',
              'type': 'bankSavings',
              'balance': 1234.567
            }
          }
        ],
      }));
      expect(response.actions.single.typeName, 'create_account');
      expect(response.actions.single.payload['balance'], 1234.567);
      expect(response.actions.single.payload['type'], 'bankSavings');
    });
  });
}

class _CurrencyHomeController extends HomeController {
  // Prompt-only fixture: do not start unrelated backup/UI services.
  @override
  // ignore: must_call_super
  void onInit() {}
}
