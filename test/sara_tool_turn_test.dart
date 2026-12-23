import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_transaction_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/goal_occurrence_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_read_tools.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/services/finance_owner_guard.dart';

SaraFinanceSnapshot snapshot(
        {String owner = 'owner',
        String conversation = 'chat',
        int epoch = 1,
        bool changed = false,
        bool duplicate = false}) =>
    SaraFinanceSnapshot.fromRecords(
        ownerUid: owner,
        conversationId: conversation,
        sessionEpoch: epoch,
        asOf: DateTime(2026),
        goals: [
          for (var i = 0; i < 3; i++)
            SavingsGoal(
                uuid: duplicate ? 'same' : 'goal-$i',
                title: 'Goal $i',
                type: 'custom',
                priority: 'medium',
                targetAmount: changed ? 200 : 100,
                targetDate: DateTime(2027),
                created_at: DateTime(2026),
                updated_at: DateTime(2026))
        ],
        accounts: [
          Account(
              uuid: 'account',
              name: 'Account',
              accountType: 'bankSavings',
              currentBalance: 100,
              created_at: DateTime(2026),
              updated_at: DateTime(2026))
        ],
        transactions: [],
        occurrences: [],
        preferences: {});
SaraToolTurn turn() => SaraToolTurn.start(
    ownerUid: 'owner',
    conversationId: 'chat',
    sourceKey: 'source',
    snapshotRevision: snapshot().revision,
    asOf: DateTime(2026),
    initialPrompt: 'Initial exact prompt');
Map<String, dynamic> result([String id = 'result_request_01']) =>
    SaraToolResult(
        requestId: id,
        tool: SaraToolName.listGoals,
        outcome: SaraToolOutcome.success,
        data: {'items': []}).toJson();
SaraToolTurn response(SaraToolTurn value, int index) =>
    value.captureResponse(index,
        requestId: 'provider_request_01',
        rawResponse: '{"answer":"Exact response"}',
        model: 'provider-model',
        usage: {'tokens': 5});
SaraToolRequest request({String? cursor, String scope = 'all'}) =>
    SaraToolRequest(
        requestId: 'listing_request_01',
        tool: SaraToolName.listGoals,
        arguments: {
          'scope': scope,
          'pageSize': 1,
          if (cursor != null) 'cursor': cursor
        });
Map<String, dynamic> detached(Map<String, dynamic> map) =>
    jsonDecode(jsonEncode(map)) as Map<String, dynamic>;

void main() {
  setUpAll(() {
    Hive.registerAdapter(SavingsGoalAdapter());
    Hive.registerAdapter(AccountAdapter());
    Hive.registerAdapter(AccountTransactionAdapter());
    Hive.registerAdapter(GoalOccurrenceAdapter());
  });
  test('record-read protocol freezes its initial registry before a paid round', () {
    final reader = SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final registry = reader.exportState();
    final started = SaraToolTurn.start(ownerUid: 'owner', conversationId: 'chat',
        sourceKey: 'source', snapshotRevision: snapshot().revision,
        asOf: DateTime(2026), initialPrompt: 'exact prompt',
        reviewedActionContractVersion: 2, requiresGoalRecordRead: true,
        initialRegistry: registry);
    registry.clear();
    final pending = SaraToolTurn.fromJson(started.appendRound('exact prompt').toJson());
    expect(pending.requiresGoalRecordRead, true);
    expect(pending.initialRegistry, reader.exportState());
    final captured = response(pending, 0).captureToolResults(0,
        results: [], readerRegistry: reader.exportState());
    expect(captured.initialRegistry, isNull);
    expect(captured.requiresGoalRecordRead, true);
    expect(turn().requiresGoalRecordRead, false);
    expect(turn().initialRegistry, isNull);
    expect(() => SaraToolTurn.fromJson({...pending.toJson()}..remove('initialRegistry')),
        throwsFormatException);
    expect(() => SaraToolTurn.fromJson({...pending.toJson(),
      'reviewedActionContractVersion': null}), throwsFormatException);
  });

  test('bootstrap lookup is bounded, typed and requires the record-read protocol', () {
    final reader = SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final result = reader.dispatch(SaraToolRequest(requestId: 'bootstrap_goals_01',
        tool: SaraToolName.listGoals, arguments: {'scope': 'all', 'pageSize': 3}));
    final pending = SaraToolTurn.start(ownerUid: 'owner', conversationId: 'chat',
        sourceKey: 'source', snapshotRevision: snapshot().revision,
        asOf: DateTime(2026), initialPrompt: 'exact prompt',
        reviewedActionContractVersion: 2, requiresGoalRecordRead: true,
        initialRegistry: reader.exportState(), bootstrapGoalRead: result.toJson());
    expect(pending.bootstrapGoalRead!.toJson(), result.toJson());
    for (final altered in [
      {...result.toJson(), 'tool': 'list_accounts'},
      {...result.toJson(), 'requestId': 'invented_lookup'},
      {...result.toJson(), 'outcome': 'failed'},
      {...result.toJson(), 'data': {'items': List.filled(4, {})}},
    ]) {
      expect(() => SaraToolTurn.fromJson({...pending.toJson(),
        'bootstrapGoalRead': altered}), throwsFormatException);
    }
    expect(() => SaraToolTurn.fromJson({...turn().toJson(),
      'bootstrapGoalRead': result.toJson()}), throwsFormatException);
  });

  test('turn phases preserve exact response and detached immutable data', () {
    final pending = turn().appendRound(' exact prompt\n');
    expect(pending.rounds.single.rawResponse, null);
    expect(pending.rounds.single.toolResults, null);
    final captured = response(pending, 0);
    expect(captured.rounds.single.toolResults, null);
    final registry = {
      'private': {'token': 'original'}
    };
    final results = [result()];
    final saved = captured.captureToolResults(0,
        results: results, readerRegistry: registry);
    registry['private']!['token'] = 'changed';
    results.clear();
    saved.rounds.single.readerRegistry!['private']['token'] = 'getter changed';
    saved.rounds.single.toolResults!.clear();
    final exported = saved.toJson();
    (exported['rounds'] as List).clear();
    expect(saved.rounds.single.prompt, ' exact prompt\n');
    expect(saved.rounds.single.toolResults, hasLength(1));
    expect(saved.rounds.single.readerRegistry!['private']['token'], 'original');
    expect(pending.rounds.single.rawResponse, null);
    expect(SaraToolTurn.fromJson(saved.toJson()).toJson(), saved.toJson());
    expect(() => saved.rounds.clear(), throwsUnsupportedError);
  });

  test('unfinished response/results cannot be skipped or replaced', () {
    final pending = turn().appendRound('prompt');
    expect(() => pending.appendRound('next'), throwsStateError);
    expect(() => pending.captureToolResults(0, results: [], readerRegistry: {}),
        throwsStateError);
    final captured = response(pending, 0);
    expect(() => captured.appendRound('next'), throwsStateError);
    expect(
        () => captured.captureResponse(0,
            requestId: 'other', rawResponse: 'changed', model: 'other'),
        throwsStateError);
    final finished =
        captured.captureToolResults(0, results: [], readerRegistry: {});
    expect(finished.rounds.single.toolResults, isEmpty);
    expect(
        () => finished
            .captureToolResults(0, results: [result()], readerRegistry: {}),
        throwsStateError);
    final next = finished.appendRound('next');
    expect(
        () => next.captureResponse(0,
            requestId: 'other', rawResponse: 'x', model: 'm'),
        throwsStateError);
  });

  test('three provider rounds maximum, two distinct tool results maximum', () {
    var value = turn();
    for (var i = 0; i < 3; i++) {
      value = response(value.appendRound('prompt$i'), i).captureToolResults(i,
          results: [result('result_request_0$i')], readerRegistry: {});
    }
    expect(value.rounds, hasLength(3));
    expect(() => value.appendRound('fourth'), throwsStateError);
    final first = response(turn().appendRound('prompt'), 0);
    expect(
        () => first.captureToolResults(0,
            results: [result(), result()], readerRegistry: {}),
        throwsFormatException);
    expect(
        () => first.captureToolResults(0, results: [
              result('result_request_01'),
              result('result_request_02'),
              result('result_request_03')
            ], readerRegistry: {}),
        throwsFormatException);
  });

  test('strict fields/version/phase/timestamp and UTF8 byte limits fail closed',
      () {
    for (final mutation in <void Function(Map<String, dynamic>)>[
      (m) => m['version'] = 2,
      (m) => m['extra'] = true,
      (m) => m['ownerUid'] = '',
      (m) => m['snapshotRevision'] = 'unknown',
      (m) => m['asOf'] = 'not a date',
      (m) => m['rounds'] = [
            {'prompt': 'x', 'toolResults': []}
          ],
      (m) => m['rounds'] = [
            {'prompt': 'x', 'rawResponse': 'x', 'model': 'm'}
          ],
    ]) {
      final data = turn().toJson();
      mutation(data);
      expect(() => SaraToolTurn.fromJson(data), throwsFormatException);
    }
    final data = turn().toJson()..['initialPrompt'] = '₹' * 8192;
    expect(SaraToolTurn.fromJson(data).initialPrompt.length, 8192);
    data['initialPrompt'] = '₹' * 8193;
    expect(() => SaraToolTurn.fromJson(data), throwsFormatException);
    expect(() => turn().appendRound('x' * (SaraToolTurn.maxTextBytes + 1)),
        throwsFormatException);
    expect(
        () => turn().appendRound('x').captureResponse(0,
            requestId: 'request_01', rawResponse: '₹' * 8193, model: 'm'),
        throwsFormatException);
  });

  test('total bounded journal rejects large cumulative private state', () {
    expect(() {
      var value = turn();
      for (var i = 0; i < 3; i++) {
        value = value
            .appendRound('p' * 24576)
            .captureResponse(i,
                requestId: 'request_0$i', rawResponse: 'r' * 24576, model: 'm')
            .captureToolResults(i,
                results: [], readerRegistry: {'padding': 'x' * 60000});
      }
    }, throwsFormatException);
  });

  test('actual Hive close/reopen preserves private journal phases exactly',
      () async {
    final directory = await Directory.systemTemp.createTemp('sara-turn-');
    try {
      Hive.init(directory.path);
      var box = await Hive.openBox<Map>('private-turn');
      final saved = response(turn().appendRound('prompt'), 0);
      await box.put('context',
          {'_saraToolTurn': saved.toJson(), 'transcript': 'unchanged'});
      await box.flush();
      await box.close();
      box = await Hive.openBox<Map>('private-turn');
      final restored =
          SaraToolTurn.fromJson(box.get('context')!['_saraToolTurn']);
      expect(restored.toJson(), saved.toJson());
      expect(restored.rounds.single.toolResults, null);
      expect(box.get('context')!['transcript'], 'unchanged');
      await box.close();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('registry restart restores exact refs and next cursor under new epoch',
      () {
    final original =
        SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final first = original.dispatch(request());
    final ref = (first.data!['items'] as List).single['goalRef'] as String;
    final cursor = first.data!['nextCursor'] as String;
    final state = original.exportState();
    final restored =
        SaraReadTools.forSnapshot(snapshot(epoch: 8), isCurrent: (_) => true);
    expect(restored.restoreState(state), true);
    expect(restored.resolveReference(ref, kind: 'goal')!.uuid, 'goal-0');
    final next = restored.dispatch(request(cursor: cursor));
    expect(next.outcome, SaraToolOutcome.success);
    final nextRef = (next.data!['items'] as List).single['goalRef'] as String;
    expect(restored.resolveReference(nextRef, kind: 'goal')!.uuid, 'goal-1');
    (state['references'] as Map).clear();
    expect(restored.resolveReference(ref, kind: 'goal')!.uuid, 'goal-0');
  });

  test(
      'registry mismatches and malformed entries reject without partial replacement',
      () {
    final reader =
        SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => true);
    final first = reader.dispatch(request());
    final ref = (first.data!['items'] as List).single['goalRef'] as String;
    final state = reader.exportState();
    final old = detached(state);
    for (final mutation in <void Function(Map<String, dynamic>)>[
      (m) => m['ownerUid'] = 'other',
      (m) => m['conversationId'] = 'other',
      (m) => m['revision'] = 'other',
      (m) => m['version'] = 2,
      (m) => m['extra'] = true,
      (m) => (m['references'] as Map)[ref]['uuid'] = 'missing',
      (m) => (m['references'] as Map)[ref]['kind'] = 'account',
      (m) => (m['references'] as Map)['sr_fake'] = {
            'kind': 'goal',
            'uuid': 'goal-0'
          },
      (m) => (m['pages'] as Map).values.first['offset'] = 1000,
      (m) => (m['pages'] as Map).values.first['query'] = '{}',
    ]) {
      final bad = detached(state);
      mutation(bad);
      expect(reader.restoreState(bad), false);
      expect(reader.exportState(), old);
    }
    expect(
        SaraReadTools.forSnapshot(snapshot(changed: true),
            isCurrent: (_) => true).restoreState(state),
        false);
    expect(
        SaraReadTools.forSnapshot(snapshot(owner: 'other'),
            isCurrent: (_) => true).restoreState(state),
        false);
  });

  test('stale registry guard refuses export/restore and keeps raw IDs private',
      () {
    var current = true;
    final reader =
        SaraReadTools.forSnapshot(snapshot(), isCurrent: (_) => current);
    final result = reader.dispatch(request());
    expect(jsonEncode(result.toJson()), isNot(contains('goal-0')));
    final state = reader.exportState();
    expect(jsonEncode(state), contains('goal-0'));
    current = false;
    expect(() => reader.exportState(), throwsStateError);
    expect(reader.restoreState(state), false);
  });

  test('real Hive session validation has no effects or operation cost',
      () async {
    final fixture = await _SessionFixture.open();
    try {
      final session = await fixture.session();
      final before = await fixture.bytes();
      for (var index = 0; index <= SaraToolSession.maxOperations; index++) {
        expect(await session.validateCurrentSnapshot(), true);
      }
      expect(
          (await session.execute(request())).outcome, SaraToolOutcome.success);
      expect(await fixture.bytes(), before);
      final registry = session.exportRegistry();
      session.close();
      final restarted = await fixture.session();
      expect(restarted.restoreRegistry(registry), true);
      expect(restarted.exportRegistry(), registry);
    } finally {
      await fixture.close();
    }
  });

  test('real Hive dataset change closes validation without repairing records',
      () async {
    final fixture = await _SessionFixture.open();
    try {
      final session = await fixture.session();
      final changed = fixture.accounts.get(1)!..currentBalance = 777;
      await fixture.accounts.put(1, changed);
      await fixture.accounts.flush();
      final before = await fixture.bytes();
      expect(await session.validateCurrentSnapshot(), false);
      expect(session.isCurrent, false);
      expect(() => session.exportRegistry(), throwsStateError);
      expect(await fixture.bytes(), before);
    } finally {
      await fixture.close();
    }
  });
}

class _SessionFixture {
  _SessionFixture(this.directory, this.accounts, this.store);
  final Directory directory;
  final Box<Account> accounts;
  final SaraFinanceSnapshotStore store;

  static Future<_SessionFixture> open() async {
    final directory =
        await Directory.systemTemp.createTemp('sara-turn-session-');
    Hive.init(directory.path);
    final goals = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
    final accounts = await Hive.openBox<Account>(HiveBoxNames.accounts);
    final transactions =
        await Hive.openBox<AccountTransaction>(HiveBoxNames.transactions);
    final occurrences =
        await Hive.openBox<GoalOccurrence>(HiveBoxNames.goalOccurrences);
    final ledger = await Hive.openBox<Map>(HiveBoxNames.ledgerMutations);
    final outbox = await Hive.openBox<Map>(HiveBoxNames.syncOutbox);
    final state = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    final archive = await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
    final guard = FinanceOwnerGuard.forTesting(
        currentAuthUid: () => 'owner',
        store:
            FinanceOwnerStore(stateBox: state, archiveBox: archive, dataBoxes: [
          FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, goals),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.accounts, accounts),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.transactions, transactions),
          FinanceOwnerDataBox.fromBox(
              HiveBoxNames.goalOccurrences, occurrences),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.ledgerMutations, ledger),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.syncOutbox, outbox),
        ]));
    await guard.initializeWithResolvedAuth('owner');
    await accounts.put(
        1,
        Account(
            uuid: 'account',
            name: 'Recorded account',
            accountType: 'bankSavings',
            currentBalance: 100,
            created_at: DateTime(2026),
            updated_at: DateTime(2026))
          ..id = 1);
    for (final box in [
      goals,
      accounts,
      transactions,
      occurrences,
      ledger,
      outbox,
      state,
      archive
    ]) {
      await box.flush();
    }
    return _SessionFixture(
        directory,
        accounts,
        SaraFinanceSnapshotStore(
            guard: guard,
            goals: goals,
            accounts: accounts,
            transactions: transactions,
            occurrences: occurrences,
            ledger: ledger,
            outbox: outbox,
            ownerState: state,
            readPreferences: () => {},
            clock: () => DateTime(2026)));
  }

  Future<SaraToolSession> session() => SaraToolSession.open(
      store: store,
      ownerUid: 'owner',
      conversationId: 'chat',
      isContextCurrent: () => true);
  Future<Map<String, List<int>>> bytes() async => {
        for (final file in directory.listSync().whereType<File>())
          if (file.path.endsWith('.hive')) file.path: await file.readAsBytes(),
      };
  Future<void> close() async {
    await Hive.close();
    await directory.delete(recursive: true);
  }
}
