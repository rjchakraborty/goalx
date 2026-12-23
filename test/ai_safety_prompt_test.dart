import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Saathi prompt keeps core financial safety boundaries', () {
    final source = File(
      'lib/modules/ai_chatbot/services/gemini_chat_service.dart',
    ).readAsStringSync();

    expect(source, contains('Never promise or imply guaranteed returns'));
    expect(source, contains('SEBI-registered investment adviser'));
    expect(source, contains('Income Tax Department'));
    expect(source, contains('GoalX records information but never connects'));
    expect(source, contains('Never ask for or repeat PAN'));
    expect(source, contains('calm, experienced friend'));
    expect(source, contains('do not lecture, perform, use slogans'));
    expect(source, contains('preferences the user explicitly stated'));
    expect(source, contains('never infer personality, risk tolerance'));
    expect(source, contains('language` preference is authoritative'));
    expect(source, contains('FINAL LANGUAGE CHECK'));
    expect(source, contains('"remindersEnabled":boolean'));
    expect(
      source,
      contains('Never silently opt a user into notifications'),
    );
  });
}
