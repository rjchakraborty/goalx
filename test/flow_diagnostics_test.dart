import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/flow_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('release breadcrumbs exclude provider messages and user payloads', () {
    final lines = <String>[];
    runZoned(() {
      FlowDiagnostics('auth.googleSignIn').event('failed',
          error: FirebaseException(
            plugin: 'firebase_auth',
            code: 'invalid-credential',
            message: 'private@example.com token=secret-provider-token',
          ));
    }, zoneSpecification: ZoneSpecification(print: (_, __, ___, line) {
      lines.add(line);
    }));
    expect(lines, hasLength(2));
    final event = jsonDecode(lines.last.substring('GoalXFlow '.length)) as Map;
    expect(event['stage'], 'failed');
    expect(event['code'], 'invalid-credential');
    expect(event['elapsedMs'], isA<int>());
    expect(event['trace'], isNotEmpty);
    expect(lines.join(), isNot(contains('private@example.com')));
    expect(lines.join(), isNot(contains('secret-provider-token')));
  });

  test('only approved boolean token checks enter diagnostic events', () {
    final lines = <String>[];
    runZoned(() {
      FlowDiagnostics('auth.apple.provider').event('token_checked', checks: {
        'apple_nonce_matches': false,
        'private@example.com': true,
      });
    }, zoneSpecification: ZoneSpecification(print: (_, __, ___, line) {
      lines.add(line);
    }));
    final event = jsonDecode(lines.last.substring('GoalXFlow '.length)) as Map;
    expect(event['apple_nonce_matches'], isFalse);
    expect(lines.join(), isNot(contains('private@example.com')));
  });

  test('failure snapshots retain safe checks and bounded recent context', () {
    final diagnostic = FlowDiagnostics('auth.apple.provider');
    diagnostic.event('token_checked', checks: {
      'apple_nonce_matches': true,
      'private@example.com': true,
    });
    for (var index = 0; index < 25; index++) {
      diagnostic.event('stage_$index');
    }
    final snapshot = diagnostic.failureSnapshot(jsonEncode({
      'flow': diagnostic.flow,
      'trace': diagnostic.id,
      'stage': 'failed',
      'code': 'invalid-credential',
    }));
    final decoded = jsonDecode(snapshot) as Map;
    expect(decoded['checks'], {'apple_nonce_matches': true});
    expect(decoded['stages'], hasLength(12));
    expect((decoded['stages'] as List).last, 'stage_24');
    expect(decoded['trace'], diagnostic.id);
    expect(utf8.encode(snapshot).length, lessThanOrEqualTo(1000));
    expect(snapshot, isNot(contains('private@example.com')));
  });

  test('oversized diagnostic context remains valid bounded JSON', () {
    final diagnostic = FlowDiagnostics('auth.apple.provider');
    final snapshot = diagnostic.failureSnapshot(jsonEncode({
      'stage': List.filled(2000, 'x').join(),
    }));
    expect(jsonDecode(snapshot),
        {'trace': diagnostic.id, 'context_oversized': true});
    expect(utf8.encode(snapshot).length, lessThanOrEqualTo(1000));
  });
}
