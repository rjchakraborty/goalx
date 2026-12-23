import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/gemini_chat_service.dart';
import 'package:goal_x/modules/ai_chatbot/services/html_response_validator.dart';
import 'package:goal_x/theme/goalx_palette.dart';
import 'package:html/parser.dart' as html_parser;

void main() {
  final service = GeminiChatService();

  test('production final-plan example passes the shared HTML contract', () {
    final prompt = service.buildPromptForTesting(
      history: [],
      memorySnapshot: {},
      latestUserInput: 'Prepare a final plan now.',
      forceFinalPlan: true,
    );
    final match = RegExp(
      r'FINAL PLAN HTML EXAMPLE:\n([\s\S]+?)\nEND FINAL PLAN HTML EXAMPLE',
    ).firstMatch(prompt);
    expect(match, isNotNull,
        reason: 'The actual request needs an HTML example.');
    final example = match!.group(1)!.trim();
    final fixture =
        File('test/fixtures/passive_plan.html')
            .readAsStringSync()
            .trim();
    // The backend policy test validates these same bytes before settlement.
    expect(example, fixture);
    final result = HtmlResponseValidator().validate(example);
    expect(result.isValid, isTrue, reason: result.errorCode);
    expect(
        HtmlResponseValidator().validate(result.sanitizedHtml).isValid, isTrue);

    final document = html_parser.parse(result.sanitizedHtml);
    expect(document.querySelector('main h1')?.text, isNotEmpty);
    expect(document.querySelector('section h2')?.text, isNotEmpty);
    expect(document.querySelectorAll('table th[scope="col"]'), hasLength(2));
    expect(document.querySelectorAll('table tbody td'), hasLength(2));
    expect(document.querySelectorAll('.chart .bar'), hasLength(2));
    expect(
        document.querySelector('.chart')?.attributes['aria-label'], isNotEmpty);
    expect(
        document.querySelectorAll('.bar').every((bar) => bar.text.isNotEmpty),
        isTrue);
    final css = document.querySelector('style')!.text;
    expect(css, contains('font-family: Montserrat, sans-serif'));
    for (final color in [
      GoalXPalette.lightCanvas,
      GoalXPalette.lightSurface,
      GoalXPalette.lightTextPrimary,
      GoalXPalette.lightAccent,
    ]) {
      expect(
          css, contains('#${color.toARGB32().toRadixString(16).substring(2)}'));
    }
  });

  test('ordinary chat does not carry the final-plan example', () {
    final prompt = service.buildPromptForTesting(
      history: [],
      memorySnapshot: {},
      latestUserInput: 'Explain a savings goal.',
    );
    expect(prompt, isNot(contains('FINAL PLAN HTML EXAMPLE:')));
  });
}
