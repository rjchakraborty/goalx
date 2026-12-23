@TestOn('browser')
library;

import 'dart:js_interop';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/callable_stream_result_web.dart';

void main() {
  test('actual JS terminal stream value converts to the validated Dart shape',
      () {
    final result = {
      'requestId': 'request-1',
      'usage': {'promptTokens': 10, 'outputTokens': 4},
      'creditsSpent': 1,
    };
    final converted = callableStreamResult(result.jsify());
    expect(converted, result);
    expect((converted as Map)['usage'], isA<Map>());
    expect(callableStreamResult(result), same(result));
    expect(callableStreamResult(null), isNull);
  });
}
