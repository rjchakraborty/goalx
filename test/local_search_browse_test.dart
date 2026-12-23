import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/search_filter.dart';
import 'package:goal_x/models/search_result.dart';
import 'package:goal_x/services/local_search_service.dart';

void main() {
  test('status filters include matching accounts without mutating them', () {
    final active = Account(name: 'Active', accountType: 'bankSavings', currentBalance: 12);
    final archived = Account(name: 'Archived', accountType: 'bankSavings',
        currentBalance: 34, archived: true);
    final rows = [for (final account in [active, archived])
      SearchResult(type: SearchResultType.account, title: account.name,
          subtitle: '', icon: Icons.account_balance, data: account)];
    final before = [active.toJson(), archived.toJson()];
    expect(const FilterConfig(goalStatus: 'active').apply(rows).single.data, active);
    expect(const FilterConfig(goalStatus: 'archived').apply(rows).single.data, archived);
    expect(const FilterConfig(goalStatus: 'completed').apply(rows), isEmpty);
    expect([active.toJson(), archived.toJson()], before);
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('goalx_search_filter_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  setUp(() {
    Get.testMode = true;
    Get.put<HomeController>(_SearchHome());
    Get.put<AccountController>(_SearchAccounts());
    Get.put<GoalController>(_SearchGoals());
    Get.put<ArchivedController>(_SearchArchived());
    Get.put<TransactionController>(_SearchTransactions());
  });
  tearDown(Get.reset);

  test('empty queries remain empty by default for every search scope', () {
    _populateContext();
    TransactionController.to.transactions.add(_record('saved'));
    for (final scope in SearchScope.values) {
      expect(LocalSearchService.search('   ', scope), isEmpty);
      expect(LocalSearchService.search('', scope, goalUuid: 'goal'), isEmpty);
    }
    final results =
        LocalSearchService.search('', SearchScope.all, allowEmptyQuery: true);
    expect(results.map((result) => result.type), [
      SearchResultType.goal,
      SearchResultType.account,
      SearchResultType.transaction,
    ]);
  });

  test('opt-in browsing returns all scoped live rows without a 50-row cap', () {
    _populateContext();
    final controller = TransactionController.to;
    controller.transactions.assignAll([
      for (var index = 0; index < 61; index++)
        _record('row-${index.toString().padLeft(2, '0')}',
            date: DateTime(2026, 1, 1, 10, index)),
      _record('another-goal', goalUuid: 'another'),
      _record('deleted')..deletedAt = DateTime(2026, 1, 2),
    ]);
    final before = jsonEncode(controller.transactions
        .map((transaction) => transaction.toJson())
        .toList());
    final results = LocalSearchService.search(' ', SearchScope.transactionsOnly,
        allowEmptyQuery: true, goalUuid: 'goal');

    expect(results, hasLength(61));
    expect(_ids(results).first, 'row-60');
    expect(_ids(results).last, 'row-00');
    expect(
        _ids(LocalSearchService.search('', SearchScope.transactionsOnly,
            allowEmptyQuery: true)),
        contains('another-goal'));
    expect(
        LocalSearchService.search('', SearchScope.transactionsOnly,
            allowEmptyQuery: true, goalUuid: 'missing'),
        isEmpty);
    expect(
        jsonEncode(controller.transactions
            .map((transaction) => transaction.toJson())
            .toList()),
        before);
  });

  test('query matches cannot escape goal scope and ties use stable UUID order',
      () {
    _populateContext();
    TransactionController.to.transactions.assignAll([
      _record('b')..note = 'same',
      _record('another', goalUuid: 'another')..note = 'same',
      _record('a')..note = 'same',
    ]);
    expect(
        _ids(LocalSearchService.search('same', SearchScope.transactionsOnly,
            goalUuid: 'goal')),
        ['a', 'b']);
  });

  test('search preserves exact decimal and expanded tiny amount presentation',
      () {
    _populateContext();
    TransactionController.to.transactions.assignAll([
      _record('precise', amount: 2.345),
      _record('grouped', amount: 12345.6789),
      _record('tiny', amount: 0.0000001),
    ]);
    for (final query in ['2.345', '12,345.6789', '12345.6789', '0.0000001']) {
      final results = LocalSearchService.search(
          query, SearchScope.transactionsOnly,
          allowEmptyQuery: true);
      expect(results, hasLength(1));
      expect(
          results.single.title,
          contains(query.contains(',')
              ? query
              : query == '12345.6789'
                  ? '12,345.6789'
                  : query));
    }
    final compatibility =
        LocalSearchService.search('2.35', SearchScope.transactionsOnly);
    expect(_ids(compatibility), ['precise']);
    expect(compatibility.single.title, '+₹2.35');
    expect(
        LocalSearchService.search('2.345', SearchScope.transactionsOnly,
                goalUuid: 'goal')
            .single
            .title,
        '+₹2.345');
  });

  test(
      'current and historical account names both match without changing records',
      () {
    _populateContext();
    final transaction = _record('saved')..accountName = 'Previous name';
    TransactionController.to.transactions.add(transaction);
    final before = jsonEncode(transaction.toJson());
    AccountController.to.accounts.single.name = 'Renamed everyday account';

    for (final query in ['RENAMED EVERYDAY', 'previous name']) {
      final results =
          LocalSearchService.search(query, SearchScope.transactionsOnly);
      expect(_ids(results), ['saved']);
      expect(results.single.subtitle, startsWith('Renamed everyday account ·'));
    }
    expect(jsonEncode(transaction.toJson()), before);
  });

  test('archived account and goal titles provide live context for activity',
      () {
    final account = _account()..archived = true;
    account.name = 'Archived reserve';
    final goal = _goal()..archived = true;
    goal.title = 'Archived emergency goal';
    AccountController.to.archivedAccounts.add(account);
    ArchivedController.to.archivedGoals.add(goal);
    TransactionController.to.transactions.add(_record('saved'));

    for (final query in ['archived reserve', 'archived emergency']) {
      final results = LocalSearchService.search(
          query, SearchScope.transactionsOnly,
          goalUuid: 'goal');
      expect(_ids(results), ['saved']);
      expect(results.single.subtitle,
          contains('Archived reserve · Archived emergency goal'));
    }
  });

  test(
      'tombstoned entities and context are excluded; archived UUIDs deduplicate',
      () {
    _populateContext();
    GoalController.to.goals.add(_goal(uuid: 'deleted-goal')
      ..title = 'Deleted goal'
      ..deletedAt = DateTime(2026, 1, 2));
    AccountController.to.accounts.add(_account(uuid: 'deleted-account')
      ..name = 'Deleted account'
      ..deletedAt = DateTime(2026, 1, 2));
    ArchivedController.to.archivedGoals.add(_goal()..archived = true);
    TransactionController.to.transactions.assignAll([
      _record('live'),
      _record('deleted')..deletedAt = DateTime(2026, 1, 2),
      _record('orphan', goalUuid: 'deleted-goal')
        ..accountUuid = 'deleted-account'
        ..accountName = null,
    ]);
    final results =
        LocalSearchService.search('', SearchScope.all, allowEmptyQuery: true);
    expect(results.where((result) => result.type == SearchResultType.goal),
        hasLength(1));
    expect(results.where((result) => result.type == SearchResultType.account),
        hasLength(1));
    expect(_ids(results), ['live', 'orphan']);
    expect(LocalSearchService.search('deleted', SearchScope.all), isEmpty);
    expect(
        results
            .singleWhere((result) =>
                result.type == SearchResultType.transaction &&
                (result.data as AccountTransaction).uuid == 'orphan')
            .subtitle,
        contains('Unknown account · Unknown goal'));
  });

  test(
      'goal result progress excludes deleted rows and avoids fractional residue',
      () {
    _populateContext();
    TransactionController.to.transactions.assignAll([
      _record('saved', amount: 0.30),
      _record('out1', amount: 0.10, type: 'debit'),
      _record('out2', amount: 0.20, type: 'debit'),
      _record('deleted', amount: 500)..deletedAt = DateTime(2026, 1, 2),
    ]);
    final result =
        LocalSearchService.search('Emergency', SearchScope.goalsOnly).single;
    expect(result.subtitle, startsWith('₹0.00 /'));
  });

  test('search and filters leave every financial model JSON unchanged', () {
    _populateContext();
    AccountController.to.archivedAccounts
        .add(_account(uuid: 'archived-account')..archived = true);
    ArchivedController.to.archivedGoals
        .add(_goal(uuid: 'archived-goal')..archived = true);
    TransactionController.to.transactions.assignAll([
      _record('saved', amount: 2.345)..note = 'Original note',
      _record('withdrawn', amount: 0.125, type: 'debit'),
      _record('deleted')..deletedAt = DateTime(2026, 1, 2),
    ]);
    String snapshot() => jsonEncode({
          'accounts': AccountController.to.accounts
              .map((account) => account.toJson())
              .toList(),
          'archivedAccounts': AccountController.to.archivedAccounts
              .map((account) => account.toJson())
              .toList(),
          'goals':
              GoalController.to.goals.map((goal) => goal.toJson()).toList(),
          'archivedGoals': ArchivedController.to.archivedGoals
              .map((goal) => goal.toJson())
              .toList(),
          'transactions': TransactionController.to.transactions
              .map((transaction) => transaction.toJson())
              .toList(),
        });
    final before = snapshot();
    for (final scope in SearchScope.values) {
      LocalSearchService.search('Emergency', scope);
      final results = LocalSearchService.search('', scope,
          allowEmptyQuery: true, goalUuid: 'goal');
      FilterConfig(
              dateRange: DateTimeRange(
                  start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 31)),
              transactionType: 'credit')
          .apply(results);
    }
    expect(snapshot(), before);
  });

  test(
      'date and direction filtering applies to the complete eligible result set',
      () {
    _populateContext();
    TransactionController.to.transactions.assignAll([
      for (var index = 0; index < 60; index++)
        _record('new-$index', date: DateTime(2026, 2, 1, 10, index)),
      _record('older-match',
          date: DateTime(2026, 1, 31, 23, 59, 59, 999, 999), type: 'debit'),
    ]);
    final all = LocalSearchService.search('', SearchScope.transactionsOnly,
        allowEmptyQuery: true, goalUuid: 'goal');
    final filtered = FilterConfig(
            dateRange: DateTimeRange(
                start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 31)),
            transactionType: 'debit')
        .apply(all);
    expect(_ids(filtered), ['older-match']);
  });

  test('custom dates include both full local days and exclude next midnight',
      () {
    final start = DateTime(2026, 1, 30);
    final end = DateTime(2026, 1, 31);
    final results = _results([
      _record('before', date: DateTime(2026, 1, 29, 23, 59, 59)),
      _record('start', date: start.toUtc()),
      _record('end', date: DateTime(2026, 1, 31, 23, 59, 59, 999, 999).toUtc()),
      _record('next-midnight', date: DateTime(2026, 2, 1).toUtc()),
    ]);
    expect(
        _ids(FilterConfig(dateRange: DateTimeRange(start: start, end: end))
            .apply(results)),
        ['start', 'end']);
    expect(
        _ids(FilterConfig(
                dateRange: DateTimeRange(
                    start: DateTime(2026, 1, 30, 12),
                    end: DateTime(2026, 1, 31, 12)))
            .apply(results)),
        ['start', 'end']);
  });

  test('goal target dates use the same inclusive calendar boundary', () {
    final goal = _goal()
      ..targetDate = DateTime(2026, 1, 31, 23, 59, 59, 999, 999).toUtc();
    final result = SearchResult(
        type: SearchResultType.goal,
        title: 'Goal',
        subtitle: '',
        icon: Icons.flag,
        data: goal);
    final filter = FilterConfig(
        dateRange: DateTimeRange(
            start: DateTime(2026, 1, 31), end: DateTime(2026, 1, 31)));
    expect(filter.apply([result]), [result]);
  });

  test('last seven days means today and six preceding calendar dates', () {
    final range =
        DateRangePreset.lastWeek.toDateRange(now: DateTime(2026, 3, 13, 18));
    expect(range.start, DateTime(2026, 3, 7));
    expect(range.end, DateTime(2026, 3, 13));
    final filtered = FilterConfig(dateRange: range).apply(_results([
      for (var day = 6; day <= 14; day++)
        _record('day-$day', date: DateTime(2026, 3, day, 23, 59)),
    ]));
    expect(_ids(filtered), [for (var day = 7; day <= 13; day++) 'day-$day']);
  });

  test('this year includes all of December 31 and excludes next year', () {
    final range =
        DateRangePreset.thisYear.toDateRange(now: DateTime(2026, 6, 1));
    expect(range.start, DateTime(2026, 1, 1));
    expect(range.end, DateTime(2026, 12, 31));
    expect(
        _ids(FilterConfig(dateRange: range).apply(_results([
          _record('first', date: DateTime(2026)),
          _record('last', date: DateTime(2026, 12, 31, 23, 59, 59, 999, 999)),
          _record('next', date: DateTime(2027)),
        ]))),
        ['first', 'last']);
  });

  test('rolling month windows clamp month-end instead of overflowing', () {
    final month =
        DateRangePreset.lastMonth.toDateRange(now: DateTime(2026, 3, 31));
    expect(month.start, DateTime(2026, 2, 28));
    expect(month.end, DateTime(2026, 3, 31));
    expect(
        DateRangePreset.lastMonth.toDateRange(now: DateTime(2024, 3, 31)).start,
        DateTime(2024, 2, 29));
    expect(
        DateRangePreset.last3Months
            .toDateRange(now: DateTime(2026, 5, 31))
            .start,
        DateTime(2026, 2, 28));
    expect(
        DateRangePreset.next3Months.toDateRange(now: DateTime(2026, 1, 31)).end,
        DateTime(2026, 4, 30));
    expect(
        DateRangePreset.next6Months.toDateRange(now: DateTime(2026, 8, 31)).end,
        DateTime(2027, 2, 28));
  });
}

void _populateContext() {
  AccountController.to.accounts.add(_account());
  GoalController.to.goals.add(_goal());
}

Account _account({String uuid = 'account'}) => Account(
    uuid: uuid,
    name: 'Savings account',
    accountType: AccountType.bankSavings.name,
    currentBalance: 1000);

SavingsGoal _goal({String uuid = 'goal'}) => SavingsGoal(
    uuid: uuid,
    title: 'Emergency cushion',
    type: 'other',
    targetAmount: 1000,
    targetDate: null,
    priority: 'medium');

AccountTransaction _record(String uuid,
        {String goalUuid = 'goal',
        double amount = 1,
        String type = 'credit',
        DateTime? date}) =>
    AccountTransaction(
        uuid: uuid,
        accountId: 1,
        accountUuid: 'account',
        accountName: 'Savings account',
        amount: amount,
        date: date ?? DateTime(2026, 1, 18),
        type: type,
        goalUuid: goalUuid);

List<String> _ids(List<SearchResult> results) => results
    .where((result) => result.type == SearchResultType.transaction)
    .map((result) => (result.data as AccountTransaction).uuid)
    .toList();

List<SearchResult> _results(List<AccountTransaction> records) => records
    .map((record) => SearchResult(
        type: SearchResultType.transaction,
        title: '',
        subtitle: '',
        icon: Icons.savings,
        data: record))
    .toList();

// These fixtures isolate pure search/filter behavior from controller startup I/O.
// Persistence, owner transitions and native acceptance are separate gates.
class _SearchHome extends HomeController {
  @override
  // ignore: must_call_super
  void onInit() {
    selectedCurrency.value =
        Currency(name: 'INR', symbol: '₹', exchangeRateToUSD: 1);
  }

  @override
  void onClose() {}
}

class _SearchAccounts extends AccountController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _SearchGoals extends GoalController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _SearchArchived extends ArchivedController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _SearchTransactions extends TransactionController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}
