import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/storage/key_value_store.dart';

class _MemoryStore extends GoalXKeyValueStore {
  final Map<String, dynamic> values = {};

  @override
  dynamic read(String key) => values[key];

  @override
  Future<void> write(String key, dynamic value) async {
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native callable routing retains its existing US endpoint', () {
    expect(SaathiCallableClient.region, 'us-central1');
  });

  test(
      'stream progress is bounded preview data, never a terminal result or action',
      () {
    expect(SaathiCallableClient.parseProgress({'stage': 'preparing'}),
        (stage: 'preparing', draft: null));
    expect(
        SaathiCallableClient.parseProgress(
            {'stage': 'generating', 'message': ''}),
        (stage: 'generating', draft: ''));
    expect(
        SaathiCallableClient.parseProgress(
            {'stage': 'generating', 'message': 'Hello 😀'}),
        (stage: 'generating', draft: 'Hello 😀'));
    for (final value in [
      null,
      [],
      {'stage': 'completed'},
      {'stage': 'generating', 'message': 42},
      {'stage': 'generating', 'message': 'a' * 8001},
      {'stage': 'generating', 'actions': []},
      {'stage': 'validating', 'requestId': 'other'},
    ]) {
      expect(SaathiCallableClient.parseProgress(value), isNull);
    }
  });

  late Directory tempStorage;
  setUpAll(() async {
    tempStorage = await Directory.systemTemp.createTemp('goalx_saathi_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => tempStorage.path);
    GetStorage('GetStorage', tempStorage.path);
    await GoalXKeyValueStore.initialize();
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    await tempStorage.delete(recursive: true);
  });

  test('versioned allowance separates durable credits and validates both buckets', () {
    final value = <String, dynamic>{
      'dayKey': '2026-10-25', 'limit': 200050, 'remaining': 199037,
      'reserved': 10, 'spent': 1003, 'resetAt': '2026-10-26T00:00:00.000Z',
      'creditContractVersion': 2,
      'daily': {'limit': 50, 'remaining': 47, 'reserved': 0, 'spent': 3},
      'durable': {'granted': 200000, 'remaining': 198990, 'reserved': 10, 'spent': 1000},
    };
    final parsed = SaathiAllowanceSnapshot.fromJson(value);
    expect(parsed.remaining, 199037);
    expect(parsed.dailyRemaining, 47);
    expect(parsed.durableRemaining, 198990);
    for (final invalid in [
      {...value, 'creditContractVersion': 3},
      {...value, 'daily': null},
      {...value, 'durable': {'granted': 200000, 'remaining': 199000, 'reserved': 10, 'spent': 1000}},
      {...value, 'durable': {'granted': 200000, 'remaining': 198990.5, 'reserved': 10, 'spent': 999.5}},
      {...value, 'remaining': 199038},
      {...value, 'creditContractVersion': null},
    ]) {
      expect(() => SaathiAllowanceSnapshot.fromJson(invalid), throwsFormatException);
    }
  });

  test('allowance validates server totals and bounded testing grants', () {
    final valid = {
      'dayKey': '2026-10-06',
      'limit': 50,
      'remaining': 39,
      'reserved': 4,
      'spent': 7,
      'resetAt': '2026-10-07T00:00:00.000Z',
    };
    expect(SaathiAllowanceSnapshot.fromJson(valid).remaining, 39);
    expect(
      SaathiAllowanceSnapshot.fromJson({
        ...valid,
        'limit': 2000,
        'remaining': 1989,
      }).remaining,
      1989,
    );
    expect(
      () => SaathiAllowanceSnapshot.fromJson({...valid, 'limit': 2000}),
      throwsFormatException,
    );
    for (final limit in [49, 100001, 2000.5, '2000']) {
      expect(
        () => SaathiAllowanceSnapshot.fromJson({...valid, 'limit': limit}),
        throwsFormatException,
      );
    }
    expect(
      () => SaathiAllowanceSnapshot.fromJson(
          {...valid, 'resetAt': '2026-10-07T00:00:00'}),
      throwsFormatException,
    );
  });

  test('generation and recovery reject inconsistent server responses', () {
    const requestId = '58b404e1-b718-400c-87ed-fc81a42a22ee';
    final result = {
      'requestId': requestId,
      'dayKey': '2026-10-06',
      'text': '{"mode":"chat","message":"Hello"}',
      'model': 'server-model',
      'creditsSpent': 1,
      'remaining': 49,
      'usage': {
        'promptTokens': 5,
        'outputTokens': 3,
        'thinkingTokens': 0,
        'totalTokens': 8,
      },
    };
    expect(
        SaathiRecovery.fromJson({'status': 'completed', 'result': result})
            .result
            ?.requestId,
        requestId);
    expect(
      SaathiGenerationResult.fromJson({...result, 'remaining': 1999}).remaining,
      1999,
    );
    expect(SaathiGenerationResult.fromJson({
      ...result, 'remaining': 200000, 'creditContractVersion': 2,
    }).remaining, 200000);
    for (final version in [null, 3]) {
      expect(() => SaathiGenerationResult.fromJson({
        ...result, 'remaining': 200000, 'creditContractVersion': version,
      }), throwsFormatException);
    }
    expect(
      () => SaathiRecovery.fromJson({
        'status': 'completed',
        'result': {...result, 'creditsSpent': 0},
      }),
      throwsFormatException,
    );
    expect(
      () => SaathiRecovery.fromJson({'status': 'unknown'}),
      throwsFormatException,
    );
    final expired = SaathiRecovery.fromJson({
      'status': 'expired',
      'dayKey': '2026-10-06',
      'creditsSpent': 2,
    });
    expect(expired.status, 'expired');
    expect(expired.result, isNull);
    expect(expired.creditsSpent, 2);
    final failed = SaathiRecovery.fromJson({
      'status': 'failed',
      'dayKey': '2026-10-06',
      'creditsSpent': 3,
    });
    expect(failed.status, 'failed');
    expect(failed.result, isNull);
    expect(failed.creditsSpent, 3);
    expect(
      () => SaathiRecovery.fromJson({
        'status': 'expired',
        'dayKey': '2026-10-06',
        'creditsSpent': 0,
      }),
      throwsFormatException,
    );
  });

  test('same source creates one durable ID and keeps account stores separate',
      () async {
    final storage = _MemoryStore();
    final pending = SaathiPendingRequestStore(storage: storage);
    final pair = await Future.wait([
      pending.getOrCreate(
          uid: 'account-a',
          feature: 'chat',
          sourceKey: 'message-1',
          requestHash: 'a' * 64),
      pending.getOrCreate(
          uid: 'account-a',
          feature: 'chat',
          sourceKey: 'message-1',
          requestHash: 'a' * 64),
    ]);
    expect(pair.where((item) => item.created), hasLength(1));
    expect(pair[0].request.requestId, pair[1].request.requestId);

    final other = await pending.getOrCreate(
        uid: 'account-b',
        feature: 'chat',
        sourceKey: 'message-1',
        requestHash: 'a' * 64);
    await pending.remove('account-b', other.request.requestId);
    expect(pending.forUser('account-a').single.requestId,
        pair[0].request.requestId);
    expect(pending.forUser('account-b'), isEmpty);

    expect(
      () => pending.getOrCreate(
          uid: 'account-a',
          feature: 'chat',
          sourceKey: 'message-1',
          requestHash: 'b' * 64),
      throwsA(isA<SaathiRequestPending>()),
    );
  });
}
