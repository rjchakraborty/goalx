import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'contracts/saathi_released_prompt_digests.dart';

// Captured from the previously released builder. Only its wall-clock date is
// normalized; every other prompt byte, including safety and tool context, counts.

void main() {
  test('record matching preserves complete released prompt bytes and inputs', () {
    final digests = <String, String>{};
    for (final count in [0, 3, 8, 40]) {
      final labels = [
        'Travel (2027)', 'घर', '東京_2', 'A+B', 'Shared', 'Shared', '', 'Résumé',
      ];
      final memory = <String, dynamic>{
        '_private': {'ignored': true},
        'guide_profile': {'language': 'English'},
        'goalxApp': {
          for (final section in ['accounts', 'goals'])
            section: {
              'activeCount': count + 4,
              'omittedItemCount': 4,
              'totalRecordedBalance': '12345.67',
              'items': [
                for (var i = 0; i < count; i++)
                  if (i == 6)
                    null
                  else if (i == 7)
                    'untrusted scalar'
                  else
                    {
                      section == 'accounts' ? 'name' : 'title':
                          i < labels.length ? labels[i] : 'Record $i',
                      'recordedBalance': '123.45',
                      'note': count == 40 ? 'Quoted details. ' * 30 : '',
                    },
              ],
            },
        },
      };
      final frozen = jsonEncode(memory);
      final questions = <String, String>{
        'none': 'Explain compounding without changing anything.',
        'named': 'Compare Travel (2027), A+B, Shared and Record 39.',
        'boundary': 'Travel (2027)x xA+B Shared_extra Record 390.',
        'unicode': 'घर, 東京_2 and résumé. Do not change anything.',
      };
      for (final question in questions.entries) {
        for (final mode in ['legacy', 'tools', 'reviewed', 'final']) {
          final prompt = GeminiChatService(
            reviewedGoalEditsEnabled: mode == 'reviewed',
            reviewedPreferencesEnabled: mode == 'reviewed',
          ).buildPromptForTesting(
            history: [
              ChatMessage(text: 'Keep all recorded amounts unchanged.', isBot: false),
              ChatMessage(text: 'Understood.', isBot: true),
              ChatMessage(text: question.value, isBot: false),
            ],
            memorySnapshot: memory,
            latestUserInput: question.value,
            toolsEnabled: mode == 'tools' || mode == 'reviewed',
            forceFinalPlan: mode == 'final',
            toolExchanges: const [
              {'round': 1, 'requests': [], 'results': [
                {'outcome': 'success', 'data': {'amount': '123.45'}},
              ]},
            ],
          );
          final date = RegExp(r"Today's date is \d{4}-\d{2}-\d{2}\.");
          expect(date.allMatches(prompt), hasLength(1));
          final normalized = prompt.replaceFirst(
            date, "Today's date is <local-date>.");
          digests['$count/${question.key}/$mode'] =
              sha256.convert(utf8.encode(normalized)).toString();
          expect(jsonEncode(memory), frozen);
        }
      }
    }
    expect(digests, releasedPromptDigests);
  });
}
