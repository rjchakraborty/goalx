import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/activity_totals.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/models/search_result.dart';
import 'package:goal_x/utils/compact_amount_parser.dart';

void main() {
  test('empty activity reports zero components and recorded change', () {
    final totals = ActivityTotals.fromTransactions(const []);
    expect(totals.saved, 0);
    expect(totals.tookOut, 0);
    expect(totals.netRecordedChange, 0);
    expect(totals.savedExact.decimal, '0');
    expect(totals.tookOutExact.decimal, '0');
    expect(totals.netRecordedChangeExact.decimal, '0');
  });

  test('mixed activity preserves decimal components rather than only net', () {
    final totals = ActivityTotals.fromTransactions([
      _record('saved1', amount: 1.25),
      _record('saved2', amount: 2.345),
      _record('out', amount: 0.125, type: 'debit'),
    ]);
    expect(totals.saved, 3.595);
    expect(totals.tookOut, 0.125);
    expect(totals.netRecordedChange, 3.47);
  });

  test('withdrawals exceeding selected-period savings produce a negative net',
      () {
    final totals = ActivityTotals.fromTransactions([
      _record('saved', amount: 0.10),
      _record('out', amount: 0.25, type: 'debit'),
    ]);
    expect(totals.saved, 0.10);
    expect(totals.tookOut, 0.25);
    expect(totals.netRecordedChange, -0.15);
  });

  test('0.30 less 0.10 and 0.20 is exactly zero without negative zero', () {
    final totals = ActivityTotals.fromTransactions([
      _record('saved', amount: 0.30),
      _record('out1', amount: 0.10, type: 'debit'),
      _record('out2', amount: 0.20, type: 'debit'),
    ]);
    expect(totals.saved, 0.30);
    expect(totals.tookOut, 0.30);
    expect(totals.netRecordedChange, 0);
    expect(totals.netRecordedChange.isNegative, isFalse);
    expect(totals.netRecordedChangeExact.decimal, '0');
    expect(totals.netRecordedChangeExact.isNegative, isFalse);
  });

  test('stored tiny amounts are retained rather than rounded to zero', () {
    final totals = ActivityTotals.fromTransactions([
      _record('tiny1', amount: 1e-13),
      _record('tiny2', amount: 2e-13),
      _record('out', amount: 1e-13, type: 'debit'),
    ]);
    expect(totals.saved, 3e-13);
    expect(totals.tookOut, 1e-13);
    expect(totals.netRecordedChange, 2e-13);
  });

  test('mixed magnitudes retain a tiny net after a full withdrawal', () {
    final large = CompactAmountParser.parse('999999999999')!;
    final tiny = CompactAmountParser.parse('0.000001')!;
    for (final amount in [large, tiny]) {
      expect(amount, greaterThan(0));
      expect(amount, lessThanOrEqualTo(CompactAmountParser.maximumAmount));
    }
    final totals = ActivityTotals.fromTransactions([
      _record('large-saved', amount: large),
      _record('large-out', amount: large, type: 'debit'),
      _record('tiny-saved', amount: tiny),
    ]);
    expect(totals.netRecordedChange, tiny);
    expect(totals.savedExact.decimal, '999999999999.000001');
    expect(totals.tookOutExact.decimal, '999999999999');
    expect(totals.netRecordedChangeExact.decimal, '0.000001');
  });

  for (final tinyType in ['credit', 'debit']) {
    test('exact $tinyType remainder is independent of input order', () {
      final records = [
        _record('large-saved', amount: 999999999999),
        _record('large-out', amount: 999999999999, type: 'debit'),
        _record('tiny', amount: 1e-13, type: tinyType),
      ];
      for (final order in [
        [0, 1, 2],
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
      ]) {
        final totals = ActivityTotals.fromTransactions(
            order.map((index) => records[index]));
        expect(
            totals.savedExact.decimal,
            tinyType == 'credit'
                ? '999999999999.0000000000001'
                : '999999999999');
        expect(
            totals.tookOutExact.decimal,
            tinyType == 'debit'
                ? '999999999999.0000000000001'
                : '999999999999');
        expect(totals.netRecordedChangeExact.decimal,
            tinyType == 'credit' ? '0.0000000000001' : '-0.0000000000001');
        expect(totals.netRecordedChange, tinyType == 'credit' ? 1e-13 : -1e-13);
      }
    });
  }

  test('exact mixed-magnitude components cancel without negative zero', () {
    final totals = ActivityTotals.fromTransactions([
      _record('large-saved', amount: 999999999999),
      _record('tiny-saved', amount: 1e-13),
      _record('tiny-out', amount: 1e-13, type: 'debit'),
      _record('large-out', amount: 999999999999, type: 'debit'),
    ]);
    expect(totals.savedExact.decimal, '999999999999.0000000000001');
    expect(totals.tookOutExact.decimal, totals.savedExact.decimal);
    expect(totals.netRecordedChangeExact.decimal, '0');
    expect(totals.netRecordedChange.isNegative, isFalse);
  });

  test('existing const constructor retains its numeric and exact values', () {
    const totals = ActivityTotals(saved: 1.25, tookOut: 0.125);
    expect(totals.saved, 1.25);
    expect(totals.tookOut, 0.125);
    expect(totals.savedExact.decimal, '1.25');
    expect(totals.tookOutExact.decimal, '0.125');
    expect(totals.netRecordedChangeExact.decimal, '1.125');
  });

  for (final schema in [1, 2, 3, 4]) {
    test('schema $schema keeps credit/debit goal meaning unchanged', () {
      final totals = ActivityTotals.fromTransactions([
        _record('saved', amount: 12.345, schema: schema),
        _record('out', amount: 2.1, type: 'debit', schema: schema),
      ]);
      expect(totals.saved, 12.345);
      expect(totals.tookOut, 2.1);
      expect(totals.netRecordedChange, 10.245);
      expect(totals.savedExact.decimal, '12.345');
      expect(totals.tookOutExact.decimal, '2.1');
      expect(totals.netRecordedChangeExact.decimal, '10.245');
    });
  }

  test('tombstones and non-activity types do not contribute', () {
    final totals = ActivityTotals.fromTransactions([
      _record('saved', amount: 1),
      _record('out', amount: 0.5, type: 'debit'),
      _record('deleted-credit', amount: 1000)..deletedAt = DateTime(2026, 1, 2),
      _record('deleted-debit', amount: 2000, type: 'debit')
        ..deletedAt = DateTime(2026, 1, 2),
      _record('not-goal-activity', amount: 3000, type: 'other'),
    ]);
    expect(totals.saved, 1);
    expect(totals.tookOut, 0.5);
    expect(totals.netRecordedChange, 0.5);
    expect(totals.savedExact.decimal, '1');
    expect(totals.tookOutExact.decimal, '0.5');
    expect(totals.netRecordedChangeExact.decimal, '0.5');
  });

  test('totals use all 64 filtered records rather than the first page of 50',
      () {
    final records = [
      for (var index = 0; index < 60; index++)
        _record('saved-$index',
            amount: 1.01,
            date: DateTime(2026, 1, 2 + index ~/ 2, 10, index % 2)),
      _record('precise1', amount: 2.345, date: DateTime(2026, 1, 1)),
      _record('precise2', amount: 2.345, date: DateTime(2026, 1, 1)),
      _record('out1',
          amount: 0.125,
          type: 'debit',
          date: DateTime(2026, 1, 31, 23, 59, 59, 999, 999)),
      _record('out2',
          amount: 0.125,
          type: 'debit',
          date: DateTime(2026, 1, 31, 23, 59, 59, 999, 999)),
      _record('before', amount: 9, date: DateTime(2025, 12, 31)),
      _record('after', amount: 0.5, type: 'debit', date: DateTime(2026, 2, 1)),
      _record('another-goal', amount: 100, goalUuid: 'another'),
    ];
    final results = records
        .where((record) => record.goalUuid == 'goal')
        .map((record) => SearchResult(
            type: SearchResultType.transaction,
            title: '',
            subtitle: '',
            icon: Icons.savings,
            data: record))
        .toList();
    final filtered = FilterConfig(
            dateRange: DateTimeRange(
                start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 31)))
        .apply(results)
        .map((result) => result.data as AccountTransaction);
    expect(filtered, hasLength(64));

    final totals = ActivityTotals.fromTransactions(filtered);
    expect(totals.saved, 65.29);
    expect(totals.tookOut, 0.25);
    expect(totals.netRecordedChange, 65.04);
    expect(totals.savedExact.decimal, '65.29');
    expect(totals.tookOutExact.decimal, '0.25');
    expect(totals.netRecordedChangeExact.decimal, '65.04');
    final firstPage = ActivityTotals.fromTransactions(filtered.take(50));
    expect(firstPage.saved, 50.5);
    expect(firstPage.tookOut, 0);
    expect(firstPage.netRecordedChange, isNot(totals.netRecordedChange));
  });

  test('computing totals leaves full input financial model JSON unchanged', () {
    final records = [
      _record('saved', amount: 2.345, schema: 1)..note = 'Original saved note',
      _record('out', amount: 0.125, type: 'debit', schema: 3),
      _record('tiny', amount: 1e-13),
      _record('deleted', amount: 99)..deletedAt = DateTime(2026, 1, 19),
    ];
    String snapshot() =>
        jsonEncode(records.map((record) => record.toJson()).toList());
    final before = snapshot();
    final totals = ActivityTotals.fromTransactions(records.where((_) => true));
    expect(totals.saved, 2.3450000000001);
    expect(totals.tookOut, 0.125);
    expect(totals.netRecordedChange, 2.2200000000001);
    expect(snapshot(), before);
  });
}

AccountTransaction _record(String uuid,
        {required double amount,
        String type = 'credit',
        int schema = 4,
        DateTime? date,
        String goalUuid = 'goal'}) =>
    AccountTransaction(
        uuid: uuid,
        accountId: 1,
        accountUuid: 'account',
        accountName: 'Recorded account',
        goalUuid: goalUuid,
        amount: amount,
        type: type,
        date: date ?? DateTime(2026, 1, 18),
        schemaVersion: schema);
