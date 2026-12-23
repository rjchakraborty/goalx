import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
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
  Future<void> write(String key, dynamic value) async => values[key] = value;
  @override
  Future<void> remove(String key) async => values.remove(key);
}

String hash(
        {String feature = 'chat',
        String prompt = 'Hello',
        String? tier,
        int? version}) =>
    SaathiCallableClient.requestHashForTesting(
        feature: feature,
        prompt: prompt,
        tier: tier,
        toolContractVersion: version);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  setUpAll(() async {
    storage = await Directory.systemTemp.createTemp('goalx_tool_negotiation_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => storage.path);
    GetStorage('GetStorage', storage.path);
    await GoalXKeyValueStore.initialize();
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), null);
    await storage.delete(recursive: true);
  });

  test(
      'invalid versions fail at generate before Firebase or eligibility exists',
      () async {
    expect(Firebase.apps, isEmpty);
    for (final version in [-1, 0, 2, 999]) {
      await expectLater(
          SaathiCallableClient.instance.generate(
              feature: 'chat',
              prompt: 'Hello',
              sourceKey: 'message',
              toolContractVersion: version),
          throwsArgumentError);
    }
    expect(Firebase.apps, isEmpty);
  });

  test('negotiation is chat-only before any Firebase access', () async {
    expect(Firebase.apps, isEmpty);
    for (final feature in [
      'final_plan',
      'suggestions',
      'conversation_summary',
      'unknown'
    ]) {
      await expectLater(
          SaathiCallableClient.instance.generate(
              feature: feature,
              prompt: 'Hello',
              sourceKey: 'message',
              toolContractVersion: 1),
          throwsArgumentError);
    }
    expect(Firebase.apps, isEmpty);
  });

  test('absent version preserves historical SHA256 vectors byte for byte', () {
    expect(hash(),
        'cb2eb56c9d637da50e5a4e0c6e64f3972608ffcac77e57ff4a653f1e1b157a02');
    expect(hash(tier: 'advanced', prompt: 'My monthly amount is 2750'),
        '55cb38454ab411732fae05bff3cb60aa2dc1cb2107e1d44db82df31032892f2a');
    expect(
        hash(feature: 'suggestions', tier: 'basic', prompt: '₹500\u0000save'),
        'b81a99ca670a2871055e4aee80427a60f0a7ae8a1100f920fa4ac6ab762bb7c9');
    expect(hash(feature: 'final_plan', prompt: ''),
        '9ec9c99e329d784dbac97c7ce7376c7ce7e137cbe202130aedb8e430579aa67e');
  });

  test(
      'version1 is deterministic separated from legacy and all request variants',
      () {
    final versioned = hash(version: 1);
    expect(versioned,
        'f2fd44cf19a9bc25e29beafd6f6df0b4eb69e4d4ec3bf7d225da81fe30e32a1e');
    expect(hash(version: 1), versioned);
    expect(versioned, isNot(hash()));
    expect({
      hash(version: 1),
      hash(version: 1, tier: 'basic'),
      hash(version: 1, tier: 'advanced'),
      hash(version: 1, prompt: 'Hello\u0000'),
      hash(version: 1, prompt: 'Hello"}'),
      hash(version: 1, prompt: '₹500')
    }, hasLength(6));
  });

  test('negotiation cannot bypass unresolved legacy request with a new ID',
      () async {
    final store = SaathiPendingRequestStore(storage: _MemoryStore());
    final legacy = await store.getOrCreate(
        uid: 'owner',
        feature: 'chat',
        sourceKey: 'same-message',
        requestHash: hash());
    await expectLater(
        store.getOrCreate(
            uid: 'owner',
            feature: 'chat',
            sourceKey: 'same-message',
            requestHash: hash(version: 1)),
        throwsA(isA<SaathiRequestPending>().having((e) => e.requestId,
            'original request ID', legacy.request.requestId)));
    final retry = await store.getOrCreate(
        uid: 'owner',
        feature: 'chat',
        sourceKey: 'same-message',
        requestHash: hash());
    expect(retry.created, false);
    expect(retry.request.requestId, legacy.request.requestId);
    expect(store.forUser('owner'), hasLength(1));
  });

  test('versioned retry reuses ID and legacy cannot replace it', () async {
    final storage = _MemoryStore();
    final store = SaathiPendingRequestStore(storage: storage);
    final first = await store.getOrCreate(
        uid: 'owner',
        feature: 'chat',
        sourceKey: 'same-message',
        requestHash: hash(version: 1));
    final restarted = SaathiPendingRequestStore(storage: storage);
    final retry = await restarted.getOrCreate(
        uid: 'owner',
        feature: 'chat',
        sourceKey: 'same-message',
        requestHash: hash(version: 1));
    expect(retry.created, false);
    expect(retry.request.requestId, first.request.requestId);
    await expectLater(
        restarted.getOrCreate(
            uid: 'owner',
            feature: 'chat',
            sourceKey: 'same-message',
            requestHash: hash()),
        throwsA(isA<SaathiRequestPending>().having((e) => e.requestId,
            'versioned request ID', first.request.requestId)));
    expect(restarted.forUser('owner'), hasLength(1));
    final other = await restarted.getOrCreate(
        uid: 'other-owner',
        feature: 'chat',
        sourceKey: 'same-message',
        requestHash: hash(version: 1));
    expect(other.created, true);
    expect(other.request.requestId, isNot(first.request.requestId));
  });
}
