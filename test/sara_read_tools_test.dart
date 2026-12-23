import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_read_tools.dart';

final asOf = DateTime(2026, 10, 20, 12);
SavingsGoal goal(String id,
        {String? title,
        bool archived = false,
        bool completed = false,
        DateTime? deletedAt}) =>
    SavingsGoal(
        uuid: id,
        title: title ?? 'Same title',
        type: 'custom',
        priority: 'medium',
        targetAmount: 100,
        targetDate: DateTime(2027),
        archived: archived,
        completed: completed,
        deletedAt: deletedAt,
        created_at: DateTime(2026),
        updated_at: DateTime(2026));
Account account(String id, {bool archived = false, DateTime? deletedAt}) =>
    Account(
        uuid: id,
        name: 'Account',
        accountType: 'bankSavings',
        currentBalance: 500,
        note: 'PRIVATE NOTE',
        archived: archived,
        deletedAt: deletedAt,
        created_at: DateTime(2026),
        updated_at: DateTime(2026));
AccountTransaction transaction(String id,
        {String goalId = 'goal-private',
        String accountId = 'account-private',
        double amount = 0.1,
        String type = 'credit',
        DateTime? date,
        DateTime? deletedAt}) =>
    AccountTransaction(
        uuid: id,
        accountId: 989,
        accountUuid: accountId,
        goalUuid: goalId,
        amount: amount,
        type: type,
        date: date ?? DateTime(2026, 10, 20, 11),
        note: 'PRIVATE NOTE',
        created_at: DateTime(2026),
        updated_at: DateTime(2026),
        deletedAt: deletedAt);
SaraFinanceSnapshot snapshot(
        {List<SavingsGoal>? goals,
        List<Account>? accounts,
        List<AccountTransaction>? transactions,
        List<GoalOccurrence>? occurrences,
        String owner = 'owner-private',
        String conversation = 'conversation-private',
        int epoch = 1}) =>
    SaraFinanceSnapshot.fromRecords(
        ownerUid: owner,
        conversationId: conversation,
        sessionEpoch: epoch,
        asOf: asOf,
        goals: goals ?? [goal('goal-private')],
        accounts: accounts ?? [account('account-private')],
        transactions: transactions ?? [],
        occurrences: occurrences ?? [],
        preferences: {
          'currency': null,
          'currencyConfigured': false,
          'notifications': {
            'enabled': true,
            'goalReminders': false,
            'milestones': true,
            'permission': 'notQueried',
            'private': 'SECRET'
          },
          'smartSuggestions': true,
          'ownerUid': 'DO NOT EXPOSE'
        });
SaraToolResult run(SaraReadTools tools, SaraToolName name,
        [Map<String, dynamic> args = const {}]) =>
    tools.dispatch(SaraToolRequest(
        requestId: 'test_request_01', tool: name, arguments: args));
List<dynamic> items(SaraToolResult result) => result.data!['items'] as List;
String goalRef(SaraReadTools tools) =>
    items(run(tools, SaraToolName.listGoals, {'scope': 'all'})).first['goalRef']
        as String;
String accountRef(SaraReadTools tools) =>
    items(run(tools, SaraToolName.listAccounts, {'scope': 'all'}))
        .first['accountRef'] as String;

void main() {
  test('account balance summary covers the full filter beyond page five', () {
    final records = [
      for (var i = 0; i < 14; i++)
        account('active-$i')..name = 'A$i'..currentBalance = 0.1,
      account('leader')..name = 'Z leader'..currentBalance = 1234.56,
      account('archived', archived: true)..currentBalance = 9000,
      account('deleted', deletedAt: asOf)..currentBalance = 10000,
    ];
    final before = jsonEncode(records.map((a) => a.toJson()).toList());
    final tools = SaraReadTools.forSnapshot(snapshot(accounts: records),
        isCurrent: (_) => true);
    final result = run(tools, SaraToolName.listAccounts,
        {'scope': 'active', 'pageSize': 5});
    expect(items(result), hasLength(5));
    expect(result.data!['nextCursor'], isNotNull);
    final summary = result.data!['balanceSummary'];
    expect(summary['totalBalance'], '1235.96');
    expect(summary['highestBalance'], '1234.56');
    expect(summary['highestBalanceCount'], 1);
    final leaders = summary['highestBalanceAccounts'] as List;
    expect(leaders.single['name'], 'Z leader');
    expect(tools.resolveReference(leaders.single['accountRef'], kind: 'account')!.uuid,
        'leader');
    final filtered = run(tools, SaraToolName.listAccounts,
        {'scope': 'archived', 'query': 'Account'}).data!['balanceSummary'];
    expect(filtered['totalBalance'], '9000');
    expect(filtered['highestBalanceCount'], 1);
    expect(jsonEncode(records.map((a) => a.toJson()).toList()), before);
  });

  test('account summary handles empty, negative, zero totals and bounded ties', () {
    for (final values in [<double>[], [-5.0, -2.0], [-2.0, 2.0],
      List<double>.filled(12, 0.2)]) {
      final tools = SaraReadTools.forSnapshot(snapshot(accounts: [
        for (var i = 0; i < values.length; i++)
          account('row-$i')..currentBalance = values[i],
      ]), isCurrent: (_) => true);
      final summary = run(tools, SaraToolName.listAccounts,
          {'scope': 'active', 'pageSize': 1}).data!['balanceSummary'];
      expect(summary['coversFullFilter'], isTrue);
      expect(summary['totalBalance'], values.isEmpty ? '0' :
          values.length == 12 ? '2.4' : values.first == -5 ? '-7' : '0');
      expect(summary['highestBalanceCount'], values.isEmpty ? 0 :
          values.length == 12 ? 12 : 1);
      expect((summary['highestBalanceAccounts'] as List).length,
          values.isEmpty ? 0 : values.length == 12 ? 5 : 1);
      if (values.isEmpty) expect(summary['highestBalance'], isNull);
    }
  });

  test(
      'all read results declare manual records and unknown currency explicitly',
      () {
    final tools = SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final selectedGoal = goalRef(tools);
    final selectedAccount = accountRef(tools);
    final requests = <SaraToolName, Map<String, dynamic>>{
      SaraToolName.listGoals: {'scope': 'all'},
      SaraToolName.getGoal: {'goalRef': selectedGoal},
      SaraToolName.getGoalSchedule: {'goalRef': selectedGoal},
      SaraToolName.listGoalActivity: {'goalRef': selectedGoal},
      SaraToolName.listAccounts: {'scope': 'all'},
      SaraToolName.getAccount: {'accountRef': selectedAccount},
      SaraToolName.listAccountActivity: {'accountRef': selectedAccount},
      SaraToolName.getGoalPreferences: {},
    };
    for (final entry in requests.entries) {
      final result = run(tools, entry.key, entry.value);
      expect(result.outcome, SaraToolOutcome.success, reason: entry.key.name);
      expect(result.data!['source'], 'goalx_local_records');
      expect(result.data!['bankConnected'], false);
      expect(result.data!['movesMoney'], false);
      expect(result.data!.containsKey('currency'), true);
      expect(result.data!['currency'], isNull);
    }
  });

  test('all goal scopes are disjoint and tombstones never leak', () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(goals: [
          goal('active'),
          goal('completed', completed: true),
          goal('archived', archived: true, completed: true),
          goal('deleted', deletedAt: asOf),
        ]),
        isCurrent: (_) => true);
    for (final scope in ['active', 'completed', 'archived']) {
      expect(items(run(tools, SaraToolName.listGoals, {'scope': scope})),
          hasLength(1));
    }
    expect(items(run(tools, SaraToolName.listGoals, {'scope': 'all'})),
        hasLength(3));
  });

  test(
      '121 duplicate titles paginate stably without omissions or UUID exposure',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(goals: [
          for (var i = 120; i >= 0; i--)
            goal('private-${i.toString().padLeft(3, '0')}'),
        ]),
        isCurrent: (_) => true);
    final refs = <String>[];
    String? cursor;
    do {
      final result = run(tools, SaraToolName.listGoals, {
        'scope': 'all',
        'pageSize': 50,
        if (cursor != null) 'cursor': cursor
      });
      expect(result.outcome, SaraToolOutcome.success);
      refs.addAll(items(result).map((r) => r['goalRef'] as String));
      cursor = result.data!['nextCursor'] as String?;
    } while (cursor != null);
    expect(refs.toSet(), hasLength(121));
    expect(refs.map((r) => tools.resolveReference(r, kind: 'goal')!.uuid), [
      for (var i = 0; i < 121; i++) 'private-${i.toString().padLeft(3, '0')}'
    ]);
    expect(refs.any((r) => r.contains('private-')), false);
  });

  test('cursor cannot cross query scope tool or registry', () {
    final data = snapshot(goals: [for (var i = 0; i < 60; i++) goal('g$i')]);
    final tools = SaraReadTools.forSnapshot(data, isCurrent: (_) => true);
    final cursor =
        run(tools, SaraToolName.listGoals, {'scope': 'all', 'pageSize': 20})
            .data!['nextCursor'];
    expect(
        run(tools, SaraToolName.listGoals, {
          'scope': 'all',
          'pageSize': 20,
          'query': 'changed',
          'cursor': cursor
        }).outcome,
        SaraToolOutcome.needsInput);
    expect(
        run(tools, SaraToolName.listAccounts,
            {'scope': 'all', 'pageSize': 20, 'cursor': cursor}).outcome,
        SaraToolOutcome.needsInput);
    final peer = SaraReadTools.forSnapshot(data, isCurrent: (_) => true);
    expect(
        run(peer, SaraToolName.listGoals,
            {'scope': 'all', 'pageSize': 20, 'cursor': cursor}).outcome,
        SaraToolOutcome.needsInput);
  });

  test('search trims and folds case without changing reference identity', () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(goals: [goal('g', title: 'Holiday')]),
        isCurrent: (_) => true);
    final original = goalRef(tools);
    final result =
        run(tools, SaraToolName.listGoals, {'scope': 'all', 'query': ' HOLI '});
    expect(items(result).single['goalRef'], original);
  });

  test('bootstrap cursor cannot be attached to a fresh named-goal search', () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(goals: [
          for (var i = 0; i < 3; i++) goal('g$i', title: 'First $i'),
          goal('target', title: 'Step-up'),
        ]), isCurrent: (_) => true);
    final bootstrap = run(tools, SaraToolName.listGoals,
        {'scope': 'all', 'pageSize': 3});
    final cursor = bootstrap.data!['nextCursor'];
    expect(cursor, isNotNull);
    final changed = {'scope': 'all', 'pageSize': 5, 'query': 'Step-up'};
    expect(run(tools, SaraToolName.listGoals, {...changed, 'cursor': cursor}).outcome,
        SaraToolOutcome.needsInput);
    final fresh = run(tools, SaraToolName.listGoals, changed);
    expect(fresh.outcome, SaraToolOutcome.success);
    expect(fresh.data!['total'], 1);
    expect(items(fresh).single['title'], 'Step-up');
  });

  test('raw UUID forged cross-kind and cross-owner references are rejected',
      () {
    final tools = SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final reference = goalRef(tools);
    expect(
        run(tools, SaraToolName.getGoal, {'goalRef': 'goal-private'}).outcome,
        SaraToolOutcome.needsInput);
    expect(
        run(tools, SaraToolName.getAccount, {'accountRef': reference}).outcome,
        SaraToolOutcome.needsInput);
    final peer = SaraReadTools.forSnapshot(snapshot(owner: 'other-owner'),
        isCurrent: (_) => true);
    expect(run(peer, SaraToolName.getGoal, {'goalRef': reference}).outcome,
        SaraToolOutcome.needsInput);
    expect(peer.resolveReference(reference, kind: 'goal'), isNull);
  });

  test('revision conversation and epoch changes invalidate old registry', () {
    final original = snapshot();
    var current = original;
    final tools = SaraReadTools.forSnapshot(original,
        isCurrent: (s) =>
            s.ownerUid == current.ownerUid &&
            s.conversationId == current.conversationId &&
            s.sessionEpoch == current.sessionEpoch &&
            s.revision == current.revision);
    final reference = goalRef(tools);
    for (final replacement in [
      snapshot(goals: [goal('different')]),
      snapshot(conversation: 'other'),
      snapshot(epoch: 2),
      snapshot(owner: 'other')
    ]) {
      current = replacement;
      expect(run(tools, SaraToolName.getGoal, {'goalRef': reference}).outcome,
          SaraToolOutcome.stale);
      expect(tools.resolveReference(reference, kind: 'goal'), isNull);
    }
  });

  test('owner invalidation during execution publishes no data', () {
    var calls = 0;
    final tools =
        SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => ++calls == 1);
    final result = run(tools, SaraToolName.listGoals, {'scope': 'all'});
    expect(result.outcome, SaraToolOutcome.stale);
    expect(result.data, isNull);
  });

  test(
      'goal progress uses exact credits minus debits and excludes deleted/future',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(transactions: [
          transaction('a'),
          transaction('b', amount: 0.2),
          transaction('c', amount: 0.1, type: 'debit'),
          transaction('deleted', amount: 100, deletedAt: asOf),
          transaction('future', amount: 500, date: DateTime(2027)),
        ]),
        isCurrent: (_) => true);
    expect(
        run(tools, SaraToolName.getGoal, {'goalRef': goalRef(tools)})
            .data!['goal']['recordedNet'],
        '0.2');
  });

  test(
      'activity civil dates are inclusive with deterministic UUID ties and type filter',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(transactions: [
          transaction('b', date: DateTime(2026, 10, 20, 23, 59)),
          transaction('a', date: DateTime(2026, 10, 20, 23, 59)),
          transaction('before', date: DateTime(2026, 10, 19, 23, 59)),
          transaction('after', date: DateTime(2026, 10, 21)),
          transaction('debit', type: 'debit'),
        ]),
        isCurrent: (_) => true);
    final args = {
      'goalRef': goalRef(tools),
      'fromDate': '2026-10-20',
      'toDate': '2026-10-20',
      'type': 'credit'
    };
    final rows = items(run(tools, SaraToolName.listGoalActivity, args));
    expect(rows, hasLength(2));
    expect(
        rows.map((r) =>
            tools.resolveReference(r['activityRef'], kind: 'activity')!.uuid),
        ['a', 'b']);
    final accountRows = items(run(tools, SaraToolName.listAccountActivity, {
      'accountRef': accountRef(tools),
      'fromDate': '2026-10-20',
      'toDate': '2026-10-20',
      'type': 'debit'
    }));
    expect(accountRows, hasLength(1));
  });

  test(
      'schedule projects step-up without materializing or changing input records',
      () {
    final recurring = goal('recurring')
      ..goalMode = 'recurringContribution'
      ..cycleTargetAmount = 100
      ..recurrenceFrequency = 'monthly'
      ..recurrenceAnchorDate = DateTime(2026, 11, 1)
      ..recurrenceEndType = 'occurrenceCount'
      ..recurrenceCount = 3
      ..stepUpPercent = 10
      ..stepUpIntervalMonths = 1;
    final original = jsonEncode(recurring.toJson());
    final data = snapshot(goals: [recurring]);
    final tools = SaraReadTools.forSnapshot(data, isCurrent: (_) => true);
    final result = run(tools, SaraToolName.getGoalSchedule,
        {'goalRef': goalRef(tools), 'projectionCount': 60});
    expect(result.outcome, SaraToolOutcome.success);
    expect((result.data!['upcoming'] as List).map((r) => r['targetAmount']),
        ['100', '110', '121']);
    expect(data.occurrences, isEmpty);
    expect(jsonEncode(recurring.toJson()), original);
  });

  test('account scopes and preferences expose only supported display settings',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(accounts: [
          account('active'),
          account('archived', archived: true),
          account('deleted', deletedAt: asOf),
        ]),
        isCurrent: (_) => true);
    expect(items(run(tools, SaraToolName.listAccounts, {'scope': 'active'})),
        hasLength(1));
    expect(items(run(tools, SaraToolName.listAccounts, {'scope': 'archived'})),
        hasLength(1));
    expect(items(run(tools, SaraToolName.listAccounts, {'scope': 'all'})),
        hasLength(2));
    final result = run(tools, SaraToolName.getGoalPreferences);
    expect(result.data?['scope'], 'thisDevice');
    expect(result.data!['preferences']['currency'],
        {'value': null, 'configured': false, 'conversionSupported': false});
    final raw = jsonEncode(result.toJson());
    expect(raw, isNot(contains('SECRET')));
    expect(raw, isNot(contains('DO NOT EXPOSE')));
    expect(
        run(tools, SaraToolName.getGoalPreferences, {'category': 'currency'})
            .data!['preferences']
            .keys,
        ['currency']);
  });

  test(
      'read results and navigation bridge never expose models notes or database IDs',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(transactions: [transaction('tx-private')]),
        isCurrent: (_) => true);
    final g = goalRef(tools);
    final a = accountRef(tools);
    final results = [
      run(tools, SaraToolName.getGoal, {'goalRef': g}),
      run(tools, SaraToolName.getAccount, {'accountRef': a}),
      run(tools, SaraToolName.listAccountActivity, {'accountRef': a})
    ];
    final encoded = jsonEncode(results.map((r) => r.toJson()).toList());
    for (final private in [
      'goal-private',
      'account-private',
      'tx-private',
      'PRIVATE NOTE',
      'owner-private',
      'conversation-private',
    ]) {
      expect(encoded, isNot(contains(private)));
    }
    expect(
        run(tools, SaraToolName.openAppDestination,
            {'destination': 'goalActivity', 'goalRef': g}).outcome,
        SaraToolOutcome.unsupported);
    final result = results.first;
    expect(() => result.data!['goal']['title'] = 'mutated',
        throwsUnsupportedError);
    expect(
        run(tools, SaraToolName.getGoal, {'goalRef': g}).data!['goal']['title'],
        'Same title');
  });

  test(
      'activity totals distinguish full filter page and legacy balance effects',
      () {
    final old = transaction('a')..schemaVersion = 3;
    final tools = SaraReadTools.forSnapshot(
        snapshot(transactions: [
          old,
          transaction('b', amount: 0.2),
          transaction('c', amount: 0.1, type: 'debit'),
          transaction('d', amount: 0.4, date: DateTime(2026, 11, 1)),
        ]),
        isCurrent: (_) => true);
    final result = run(tools, SaraToolName.listAccountActivity,
        {'accountRef': accountRef(tools), 'pageSize': 1});
    expect(result.data!['filteredTotals'], {
      'credit': '0.7',
      'debit': '0.1',
      'goalNet': '0.6',
      'accountBalanceEffect': '0.4',
      'recordCount': 4,
      'futureRecordedCount': 1,
    });
    expect(result.data!['pageTotals'], {
      'credit': '0.4',
      'debit': '0',
      'goalNet': '0.4',
      'accountBalanceEffect': '0.4',
      'recordCount': 1,
      'futureRecordedCount': 1,
    });
    expect(items(result).single['futureRecorded'], true);
    expect(result.data!['basis'], 'recordedTransactions');
    expect(
        run(tools, SaraToolName.listAccounts, {'scope': 'active'})
            .data!['requestedScope'],
        'active');
  });

  test('unknown recorded type fails even when a date or type filter hides it',
      () {
    final tools = SaraReadTools.forSnapshot(
        snapshot(transactions: [
          transaction('bad', type: 'unknown', date: DateTime(2027)),
        ]),
        isCurrent: (_) => true);
    final result = run(tools, SaraToolName.listAccountActivity, {
      'accountRef': accountRef(tools),
      'toDate': '2026-10-20',
      'type': 'credit',
    });
    expect(result.outcome, SaraToolOutcome.failed);
    expect(result.data, isNull);
  });

  test('bounded labels report truncation while opaque identity stays distinct',
      () {
    final title = List.filled(251, '😀').join();
    final tools = SaraReadTools.forSnapshot(
        snapshot(goals: [
          goal('a', title: title),
          goal('b', title: title),
        ]),
        isCurrent: (_) => true);
    final rows = items(run(tools, SaraToolName.listGoals, {'scope': 'all'}));
    expect(rows.first['title'].runes.length, 250);
    expect(rows.first['titleTruncated'], true);
    expect(rows.first['goalRef'], isNot(rows.last['goalRef']));
    expect(
        run(tools, SaraToolName.getGoal, {'goalRef': rows.last['goalRef']})
            .outcome,
        SaraToolOutcome.success);
  });

  test('unavailable live ownership guard fails closed', () {
    final tools = SaraReadTools.forSnapshot(snapshot(),
        isCurrent: (_) => throw StateError('storage closed'));
    expect(run(tools, SaraToolName.listGoals, {'scope': 'all'}).outcome,
        SaraToolOutcome.stale);
    expect(tools.resolveReference('anything', kind: 'goal'), isNull);
  });
}
