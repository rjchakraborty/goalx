import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/callable_stream_protocol.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

// Wire-decoder component tests. These do not claim Firebase or provider success.
void main() {
  test('credential preflight returns the token without retrying', () async {
    var calls = 0;
    expect(
        await loadCallableCredential(() async {
          calls++;
          return 'test-credential';
        }),
        'test-credential');
    expect(calls, 1);
  });

  test('missing or rejected credentials identify only a pre-send failure',
      () async {
    for (final value in <String?>[null, '']) {
      await expectLater(loadCallableCredential(() async => value),
          throwsA(isA<CallableRequestNotSent>()));
    }
    var calls = 0;
    await expectLater(loadCallableCredential(() async {
      calls++;
      throw StateError('private provider detail');
    }), throwsA(isA<CallableRequestNotSent>()));
    expect(calls, 1);
  });

  test('pre-handler callable SSE rejection retains unauthenticated status', () {
    final error = callableRejectedResponse(
        200,
        utf8.encode(
            'data: {"error":{"message":"Unauthenticated","status":"UNAUTHENTICATED"}}\n\n'));
    expect(error.code, 'unauthenticated');
    expect(error.message, 'Sara could not complete this request.');
  });

  test('unexpected content type never authorizes success or renders HTML', () {
    for (final body in [
      '<html><script>unsafe()</script></html>',
      'data: {"result":{"text":"success"}}\n\n',
      'data: {"message":{"stage":"generating"}}\n\n',
      'data: {"error":{"status":"NOT_A_CODE"}}\n\n',
      'data: {"error":{"status":"UNAUTHENTICATED"},"result":{}}',
      'data: {"error":{"status":"UNAUTHENTICATED"}}\ndata: {"result":{}}',
      ' ' * callableStreamFrameLimit,
    ]) {
      expect(() => callableRejectedResponse(200, utf8.encode(body)),
          throwsFormatException);
    }
    expect(
        callableRejectedResponse(503, utf8.encode('<html>private</html>')).code,
        'unavailable');
    expect(() => callableRejectedResponse(200, [0xff]), throwsFormatException);
  });

  Stream<List<int>> chunks(String text, int size) async* {
    final bytes = utf8.encode(text);
    for (var i = 0; i < bytes.length; i += size) {
      yield bytes.sublist(i, (i + size).clamp(0, bytes.length));
    }
  }

  for (final size in [1, 2, 3, 64]) {
    test(
        'UTF-8, CRLF, comments and final unterminated line at chunk size $size',
        () async {
      final progress = {'stage': 'generating', 'message': 'नमस्ते 😀'};
      final result = {
        'requestId': 'wire-only-id',
        'text': 'Finished',
        'creditsSpent': 2
      };
      final wire =
          ': heartbeat\r\ndata: ${jsonEncode({'message': progress})}\r\n\r\n'
          'data: ${jsonEncode({'result': result})}';
      expect(await decodeCallableStream(chunks(wire, size)).toList(), [
        {'message': progress},
        {'result': result}
      ]);
    });
  }

  test('progress arrives before the response source has completed', () async {
    final source = Stream<List<int>>.fromIterable([
      utf8.encode('data: {"message":{"stage":"preparing"}}\n\n'),
      utf8.encode('data: {"result":{"requestId":"wire-only"}}\n\n'),
    ]);
    final iterator = StreamIterator(decodeCallableStream(source));
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, {
      'message': {'stage': 'preparing'}
    });
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current.containsKey('result'), isTrue);
    expect(await iterator.moveNext(), isFalse);
  });

  for (final wire in [
    '',
    ': heartbeat\n',
    'data: {"message":{"stage":"preparing"}}\n',
    '{"error":{"status":"RESOURCE_EXHAUSTED"}}',
    'data: {}\n',
    'data: {"message":{},"result":{}}\n',
    'data: {"unexpected":{}}\n',
    'data: {bad json}\n',
    'data: {"result":{}}\ndata: {"result":{}}\n',
  ]) {
    test(
        'invalid or incomplete stream fails instead of waiting for a result: $wire',
        () async {
      await expectLater(decodeCallableStream(chunks(wire, 3)).toList(),
          throwsFormatException);
    });
  }

  test('unbounded data without newline is rejected', () async {
    await expectLater(
        decodeCallableStream(chunks('x' * (callableStreamFrameLimit + 1), 1024))
            .toList(),
        throwsFormatException);
  });

  test('invalid UTF-8 is rejected without emitting a terminal result',
      () async {
    await expectLater(decodeCallableStream(Stream.value([0xff])).toList(),
        throwsFormatException);
  });

  test('JSON 429 preserves the quota reason; HTML 429 retains unknown capacity',
      () {
    final known = callableStreamError(429, {
      'error': {
        'status': 'RESOURCE_EXHAUSTED',
        'details': {'reason': 'allowance-exhausted'}
      }
    });
    expect(known.code, 'resource-exhausted');
    expect(known.details, {'reason': 'allowance-exhausted'});
    final unknown =
        callableStreamError(429, '<html><script>private-body</script></html>');
    expect(unknown.code, 'resource-exhausted');
    expect(unknown.details, isNull);
    expect(unknown.message, isNot(contains('private-body')));
  });

  test('canonical response errors preserve identity and expiry details', () {
    for (final entry in {
      'UNAUTHENTICATED': 'unauthenticated',
      'PERMISSION_DENIED': 'permission-denied',
      'FAILED_PRECONDITION': 'failed-precondition',
      'UNAVAILABLE': 'unavailable',
    }.entries) {
      final error = callableStreamError(500, {
        'error': {
          'status': entry.key,
          'message': 'untrusted message',
          'details': {'reason': 'wire-only'}
        }
      });
      expect(error.code, entry.value);
      expect(error.details, {'reason': 'wire-only'});
      expect(error.message, isNot(contains('untrusted message')));
    }
  });

  test('SSE errors reject the stream with the server quota classification',
      () async {
    final wire =
        'data: {"error":{"status":"RESOURCE_EXHAUSTED","details":{"reason":"attempt-limit"}}}\n';
    await expectLater(
        decodeCallableStream(chunks(wire, 1)).toList(),
        throwsA(isA<FirebaseFunctionsException>()
            .having((e) => e.code, 'code', 'resource-exhausted')
            .having((e) => e.details, 'details', {'reason': 'attempt-limit'})));
  });

  test('a decoded frame does not authorize unexpected progress fields',
      () async {
    final frames = await decodeCallableStream(chunks(
            'data: {"message":{"stage":"generating","actions":[{"type":"create_account"}]}}\n'
            'data: {"result":{"requestId":"wire-only"}}\n',
            2))
        .toList();
    expect(SaathiCallableClient.parseProgress(frames.first['message']), isNull);
    expect(frames.last.keys, ['result']);
  });
}
