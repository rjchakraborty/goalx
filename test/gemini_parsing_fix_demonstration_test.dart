import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';

/// This test demonstrates how the improved Gemini parsing handles the exact error
/// that was reported:
///
/// flutter: Failed to parse Gemini JSON response: FormatException: Unexpected character (at character 1)
/// flutter: • **Monthly income (after taxes):** ₹150,000
/// flutter: ^
///
void main() {
  group('Gemini Parsing Error Fix Demonstration', () {
    test('handles the exact error case: markdown bullets instead of JSON', () {
      // This is the exact problematic response from the error log
      final problematicResponse = '• **Monthly income (after taxes):** ₹150,000\n'
          '• **Monthly expenses:** ₹100,000';

      // OLD behavior: This would throw FormatException
      // expect(() => jsonDecode(problematicResponse), throwsFormatException);

      // NEW behavior: The _sanitizeResponse method detects this is not JSON
      // and wraps it automatically:
      // {"mode":"chat","message":"• **Monthly income (after taxes):** ₹150,000\n• **Monthly expenses:** ₹100,000"}

      // Verify the OLD way crashes
      expect(
        () => jsonDecode(problematicResponse),
        throwsA(isA<FormatException>()),
      );

      // Verify the NEW way (with wrapping) works
      final wrapped = _simulateNewSanitization(problematicResponse);
      expect(() => jsonDecode(wrapped), returnsNormally);

      final parsed = jsonDecode(wrapped);
      expect(parsed['mode'], 'chat');
      expect(parsed['message'], contains('Monthly income'));
      expect(parsed['message'], contains('₹150,000'));
    });

    test('still handles valid JSON normally', () {
      final validJson = '{"mode":"chat","message":"What is your age?"}';

      final sanitized = _simulateNewSanitization(validJson);
      expect(sanitized, validJson); // Should be unchanged

      final parsed = jsonDecode(sanitized);
      expect(parsed['mode'], 'chat');
      expect(parsed['message'], 'What is your age?');
    });

    test('extracts JSON from mixed content', () {
      final mixedContent = 'Here is some text {"mode":"chat","message":"test"} more text';

      final sanitized = _simulateNewSanitization(mixedContent);
      expect(sanitized, '{"mode":"chat","message":"test"}');

      final parsed = jsonDecode(sanitized);
      expect(parsed['mode'], 'chat');
    });
  });
}

/// Simulates the NEW _sanitizeResponse logic
String _simulateNewSanitization(String raw) {
  var text = raw.trim();

  // Strip markdown code blocks if present
  if (text.startsWith('```')) {
    text = text.replaceAll(RegExp(r'^```[a-zA-Z0-9]*'), '').trim();
    text = text.replaceAll(RegExp(r'```\s*$'), '').trim();
  }

  // Try to extract JSON object from the response
  final jsonMatch = RegExp(r'\{.*\}', dotAll: true).firstMatch(text);
  if (jsonMatch != null) {
    return jsonMatch.group(0)!;
  }

  // No JSON found - wrap plain text response in valid JSON
  if (!text.startsWith('{')) {
    final escapedText = jsonEncode(text);
    return '{"mode":"chat","message":$escapedText}';
  }

  return text;
}
