@TestOn('browser')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/storage/key_value_store_web.dart';
import 'package:web/web.dart' as web;

void main() {
  String? original;
  final filled = <String>[];
  setUp(() {
    original = web.window.localStorage.getItem('GetStorage');
    web.window.localStorage.setItem('GetStorage', jsonEncode({
      'unrelated_amount': 2500, 'note': 'Keep this value',
    }));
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

  test('strict browser preference batch is persisted and independently read back', () async {
    final store = GoalXKeyValueStore();
    await store.writeDurableBatch({'currency': 'INR', 'enabled': false});
    expect(jsonDecode(web.window.localStorage.getItem('GetStorage')!), {
      'unrelated_amount': 2500, 'note': 'Keep this value',
      'currency': 'INR', 'enabled': false,
    });
    final reopened = GoalXKeyValueStore();
    expect(reopened.read('currency'), 'INR');
    expect(reopened.read('enabled'), false);
    await reopened.writeDurableBatch({'enabled': true}, removeKeys: ['currency']);
    expect(jsonDecode(web.window.localStorage.getItem('GetStorage')!), {
      'unrelated_amount': 2500, 'note': 'Keep this value', 'enabled': true,
    });
  });

  test('real browser quota failure cannot be reported as a saved preference', () async {
    final store = GoalXKeyValueStore();
    var quotaReached = false;
    for (var i = 0; i < 16; i++) {
      final key = 'goalx_preference_test_fill_$i';
      filled.add(key);
      try {
        web.window.localStorage.setItem(key, 'x' * (1024 * 1024));
      } catch (_) {
        quotaReached = true;
        break;
      }
    }
    expect(quotaReached, true, reason: 'The isolated test browser must enforce its actual storage quota.');
    await expectLater(store.writeDurableBatch({'oversized': 'x' * (4 * 1024 * 1024)}),
        throwsA(anything));
    expect(store.read('oversized'), isNull);
    expect(store.read('unrelated_amount'), 2500);
    expect(jsonDecode(web.window.localStorage.getItem('GetStorage')!),
        {'unrelated_amount': 2500, 'note': 'Keep this value'});
  });
}
