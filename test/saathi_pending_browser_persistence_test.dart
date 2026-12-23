@TestOn('browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/saathi_callable_client.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:web/web.dart' as web;

void main() {
  String? original;
  final filled = <String>[];
  setUp(() {
    original = web.window.localStorage.getItem('GetStorage');
    web.window.localStorage.setItem(
        'GetStorage', jsonEncode({'unrelated_amount': 2500}));
  });
  tearDown(() {
    for (final key in filled) {
      web.window.localStorage.removeItem(key);
    }
    filled.clear();
    if (original == null) {
      web.window.localStorage.removeItem('GetStorage');
    } else {
      web.window.localStorage.setItem('GetStorage', original!);
    }
  });

  Future<({SaathiPendingRequest request, bool created})> create(
          SaathiPendingRequestStore store, String source) =>
      store.getOrCreate(
          uid: 'browser-qa-owner',
          feature: 'chat',
          sourceKey: source,
          requestHash: 'a' * 64);

  test('new request identity survives an independently reopened browser store',
      () async {
    final pending = SaathiPendingRequestStore();
    final first = await create(pending, 'first');
    final reopened = SaathiPendingRequestStore();
    final retry = await create(reopened, 'first');
    expect(first.created, true);
    expect(retry.created, false);
    expect(retry.request.requestId, first.request.requestId);
    expect(GoalXKeyValueStore().read('unrelated_amount'), 2500);
  });

  test('real quota failure preserves old identities without a phantom new ID',
      () async {
    final pending = SaathiPendingRequestStore();
    final first = await create(pending, 'first');
    var chunk = 1024 * 1024;
    var serial = 0;
    var quotaReached = false;
    while (chunk > 0) {
      final key = 'sara-pending-fill-${serial++}';
      try {
        web.window.localStorage.setItem(key, 'x' * chunk);
        filled.add(key);
      } catch (_) {
        quotaReached = true;
        chunk ~/= 2;
      }
    }
    expect(quotaReached, true);
    await expectLater(create(pending, 'second'),
        throwsA(isA<SaathiRequestStorageUnavailable>()));
    for (final store in [pending, SaathiPendingRequestStore()]) {
      final saved = store.forUser('browser-qa-owner');
      expect(saved, hasLength(1));
      expect(saved.single.requestId, first.request.requestId);
    }
    expect(GoalXKeyValueStore().read('unrelated_amount'), 2500);
  });

  for (final operation in ['write', 'batch', 'remove']) {
    test('a separate $operation writer preserves recovery IDs and preferences',
        () async {
      final pending = SaathiPendingRequestStore();
      final settings = GoalXKeyValueStore();
      final first = await create(pending, 'first');
      if (operation == 'write') {
        await settings.write('currency', 'INR');
      } else if (operation == 'batch') {
        await settings.writeDurableBatch({'currency': 'INR'});
      } else {
        await settings.remove('absent_setting');
      }
      final reopened = SaathiPendingRequestStore().forUser('browser-qa-owner');
      expect(reopened, hasLength(1));
      expect(reopened.single.requestId, first.request.requestId);
      if (operation != 'remove') {
        await pending.remove('browser-qa-owner', first.request.requestId);
        expect(GoalXKeyValueStore().read('currency'), 'INR');
      }
      expect(GoalXKeyValueStore().read('unrelated_amount'), 2500);
    });
  }

  test('unreadable browser state is preserved instead of becoming a new request',
      () async {
    web.window.localStorage.setItem('GetStorage', '{unreadable');
    final pending = SaathiPendingRequestStore();
    await expectLater(create(pending, 'first'),
        throwsA(isA<SaathiRequestStorageUnavailable>()));
    expect(web.window.localStorage.getItem('GetStorage'), '{unreadable');
    final settings = GoalXKeyValueStore();
    await settings.write('theme', 'light');
    expect(settings.read('theme'), 'light');
    expect(web.window.localStorage.getItem('GetStorage'), '{unreadable');
  });
}
