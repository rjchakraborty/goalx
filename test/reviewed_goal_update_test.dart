import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/savings_goal_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_adapter.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/data/local/hive/adapters/goal_occurrence_adapter.dart';
import 'package:goal_x/data/local/hive/adapters/account_transaction_adapter.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';
import 'package:goal_x/services/reviewed_goal_update.dart';
import 'package:goal_x/services/reviewed_goal_update_journal.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

const ref = 'sr_12345678-1234-4234-8234-123456789012';
const origin = ReviewedActionOrigin(
    ownerUid: 'owner',
    conversationId: 'conversation',
    messageStorageId: 'message');

class _ProposalFaultStore extends ReviewedActionReceiptStore {
  _ProposalFaultStore(
      {required super.box,
      required super.ownerGuard,
      this.fault,
      this.afterStep});
  String? fault;
  final void Function(String)? afterStep;
  void hit(String step) {
    afterStep?.call(step);
    if (fault == step) {
      fault = null;
      throw StateError('Interrupted private proposal at $step');
    }
  }

  @override
  Future<ReviewedActionReceipt> prepare(
      {required ReviewedActionOrigin origin,
      required int rawActionIndex,
      required ChatbotAction action,
      ReviewedGoalUpdate? goalUpdate}) async {
    final receipt = await super.prepare(
        origin: origin,
        rawActionIndex: rawActionIndex,
        action: action,
        goalUpdate: goalUpdate);
    hit('afterPrepare');
    return receipt;
  }

  @override
  Future<ReviewedActionReceipt> savePlan(
      {required ReviewedActionOrigin origin,
      required int rawActionIndex,
      required String payloadHash,
      required Map<String, dynamic> mutationPlan}) async {
    hit('beforePlan');
    final receipt = await super.savePlan(
        origin: origin,
        rawActionIndex: rawActionIndex,
        payloadHash: payloadHash,
        mutationPlan: mutationPlan);
    hit('afterPlan');
    return receipt;
  }
}

void main() {
  late Directory directory;
  late Box<SavingsGoal> goals;
  late Box<Account> accounts;
  late Box<GoalOccurrence> occurrences;
  late Box<AccountTransaction> transactions;
  late Box<Map> receipts, outbox, state, archives, ledger;
  late FinanceOwnerGuard guard;
  late ReviewedActionReceiptStore store;
  String? uid;
  final now = DateTime(2026, 1, 1, 0, 0, 0, 0, 296);

  Future<void> open() async {
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(0)) {
      Hive.registerAdapter(SavingsGoalAdapter());
    }
    if (!Hive.isAdapterRegistered(5)) {
      Hive.registerAdapter(GoalOccurrenceAdapter());
    }
    if (!Hive.isAdapterRegistered(2)) {
      Hive.registerAdapter(AccountTransactionAdapter());
    }
    goals = await Hive.openBox<SavingsGoal>('goals');
    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(AccountAdapter());
    accounts = await Hive.openBox<Account>('accounts');
    occurrences = await Hive.openBox<GoalOccurrence>('occurrences');
    transactions = await Hive.openBox<AccountTransaction>('transactions');
    receipts = await Hive.openBox<Map>('receipts');
    outbox = await Hive.openBox<Map>('outbox');
    state = await Hive.openBox<Map>('state');
    archives = await Hive.openBox<Map>('archives');
    ledger = await Hive.openBox<Map>('ledger');
    guard = FinanceOwnerGuard.forTesting(
        currentAuthUid: () => uid,
        store: FinanceOwnerStore(
            stateBox: state,
            archiveBox: archives,
            dataBoxes: [
              FinanceOwnerDataBox.fromBox('goals', goals),
              FinanceOwnerDataBox.fromBox('occurrences', occurrences),
              FinanceOwnerDataBox.fromBox('transactions', transactions),
              FinanceOwnerDataBox.fromBox('receipts', receipts),
              FinanceOwnerDataBox.fromBox('outbox', outbox)
            ]));
    await guard.initializeWithResolvedAuth(uid);
    store = ReviewedActionReceiptStore(box: receipts, ownerGuard: guard);
  }

  ReviewedGoalUpdateJournal journal({Future<void> Function(String)? fault}) =>
      ReviewedGoalUpdateJournal(
          goals: goals,
          occurrences: occurrences,
          transactions: transactions,
          receipts: receipts,
          outbox: outbox,
          guard: guard,
          afterDurableStep: fault);

  SaraFinanceSnapshot snapshot() => SaraFinanceSnapshot.fromRecords(
      ownerUid: 'owner',
      conversationId: 'conversation',
      sessionEpoch: guard.sessionEpoch,
      asOf: now,
      goals: goals.values.toList(),
      accounts: const [],
      transactions: transactions.values.toList(),
      occurrences: occurrences.values.toList(),
      preferences: const {});

  ChatbotAction action(Map<String, dynamic> patch) => ChatbotAction(
      type: ChatbotActionType.updateGoal,
      payload: {'goalRef': ref, 'patch': patch});

  SaraFinanceSnapshotStore readStore() => SaraFinanceSnapshotStore(
      guard: guard,
      goals: goals,
      accounts: accounts,
      transactions: transactions,
      occurrences: occurrences,
      ledger: ledger,
      outbox: outbox,
      ownerState: state,
      reviewedReceipts: receipts,
      readPreferences: () => {},
      clock: () => now);

  Future<(ReviewedGoalUpdate, ReviewedActionReceipt)> prepare(
      Map<String, dynamic> patch) async {
    final proposal = action(patch);
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: proposal);
    var receipt = await store.prepare(
        origin: origin,
        rawActionIndex: 0,
        action: proposal,
        goalUpdate: update);
    receipt = await store.savePlan(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: receipt.payloadHash,
        mutationPlan: update.freezeForOperation(receipt.operationId));
    await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: receipt.payloadHash);
    return (update, receipt);
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goalx-reviewed-goal-');
    uid = 'owner';
    await open();
    final goal = SavingsGoal(
        uuid: 'goal',
        title: 'Retirement',
        type: 'investment',
        priority: 'medium',
        targetAmount: 5000,
        targetDate: null,
        goalMode: 'recurringContribution',
        cycleTargetAmount: 5000,
        recurrenceFrequency: 'monthly',
        recurrenceAnchorDate: DateTime(2025, 1, 5),
        recurrenceEndType: 'occurrenceCount',
        recurrenceCount: 36,
        stepUpPercent: 10,
        stepUpAnchorDate: DateTime(2025, 1, 5),
        created_at: DateTime(2024, 12, 1, 0, 0, 0, 0, 296),
        updated_at: DateTime(2025))
      ..id = 11;
    await goals.put(11, goal);
    final current = GoalScheduleService.currentWindow(goal, now)!;
    final closed = GoalScheduleService.occurrenceForWindow(goal, current)
      ..id = 21
      ..status = 'skipped'
      ..fulfilledAt = now;
    final future = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.windowForIndex(goal, current.index + 1)!)
      ..id = 22;
    await occurrences.put(21, closed);
    await occurrences.put(22, future);
    await goals.flush();
    await occurrences.flush();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('portable goal proposal rebuilds destination keys without execution state', () async {
    await transactions.put(31, AccountTransaction(id: 31, uuid: 'transaction',
        accountId: 12, accountUuid: 'account', amount: 10, date: now,
        type: 'credit', goalUuid: 'goal', created_at: now, updated_at: now));
    final command = action({'title': 'Retirement updated'});
    final source = snapshot();
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: source, goalUuid: 'goal', action: command);
    final portable = update.portableProposal(origin, 2);
    final destination = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'owner', conversationId: 'conversation', sessionEpoch: 99,
        asOf: now.add(const Duration(seconds: 1)),
        goals: source.goals.map((g) => g..id += 100).toList(),
        accounts: const [], transactions: source.transactions
            .map((t) => t..id += 100..accountId += 100).toList(),
        occurrences: source.occurrences.reversed.map((o) => o..id += 200).toList(),
        preferences: const {});
    final rebuilt = ReviewedGoalUpdate.fromPortableProposal(
        proposal: portable, origin: origin, rawActionIndex: 2,
        snapshot: destination, action: command);
    expect(rebuilt.plan['goalKey'], 111);
    expect(rebuilt.binding['ownerEpoch'], 99);
    expect(rebuilt.after.title, 'Retirement updated');
    expect(rebuilt.portableProposal(origin, 2), portable);
    expect(portable.keys.toSet(), {
      'version', 'ownerUid', 'conversationId', 'messageStorageId',
      'rawActionIndex', 'targetUuid', 'actionHash', 'asOf',
      'contextRevision', 'stateHash',
    });
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
    expect(goals.get(11)!.title, 'Retirement');
  });

  test('portable goal preparation retries without starting or overwriting execution', () async {
    final command = action({'title': 'Retirement updated'});
    var update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: command);
    final interrupted = _ProposalFaultStore(box: receipts, ownerGuard: guard,
        fault: 'afterPrepare');
    await expectLater(interrupted.preparePortableGoalProposal(origin: origin,
        rawActionIndex: 2, action: command, update: update, isCurrent: () => true),
        throwsStateError);
    final partial = await store.read(origin, 2);
    expect(partial!.mutationPlan, isNull);
    expect(partial.attemptStarted, isFalse);
    final portable = update.portableProposal(origin, 2);
    final oldEpoch = guard.sessionEpoch;
    await guard.beginTransition();
    await guard.reconcileAfterAuth(uid);
    expect(guard.sessionEpoch, greaterThan(oldEpoch));
    update = ReviewedGoalUpdate.fromPortableProposal(proposal: portable,
        origin: origin, rawActionIndex: 2, snapshot: snapshot(), action: command);
    final saved = await store.preparePortableGoalProposal(origin: origin,
        rawActionIndex: 2, action: command, update: update, isCurrent: () => true);
    final again = await store.preparePortableGoalProposal(origin: origin,
        rawActionIndex: 2, action: command, update: update, isCurrent: () => true);
    expect(again.toMap(), saved.toMap());
    expect(saved.state, ReviewedActionState.prepared);
    expect(saved.attemptStarted, isFalse);
    expect(saved.toMap()['goalBinding'], saved.mutationPlan!['binding']);
    expect(receipts.length, 1);
    expect(outbox.isEmpty, isTrue);
    await store.beginAttempt(origin: origin, rawActionIndex: 2,
        payloadHash: saved.payloadHash);
    await expectLater(store.preparePortableGoalProposal(origin: origin,
        rawActionIndex: 2, action: command, update: update, isCurrent: () => true),
        throwsStateError);
    expect((await store.read(origin, 2))!.attemptStarted, isTrue);
    expect(goals.get(11)!.title, 'Retirement');
  });

  test('portable goal proposal rejects changed state and bound identity', () {
    final command = action({'title': 'Retirement updated'});
    final source = snapshot();
    final portable = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: source, goalUuid: 'goal', action: command)
        .portableProposal(origin, 0);
    for (final change in <String, dynamic>{
      'ownerUid': 'other', 'conversationId': 'other',
      'messageStorageId': 'other', 'rawActionIndex': 1,
      'targetUuid': 'missing', 'actionHash': '0' * 64,
      'contextRevision': '0' * 64, 'stateHash': '0' * 64,
      'asOf': now.add(const Duration(days: 1)).toIso8601String(),
      'attemptStarted': true,
    }.entries) {
      expect(() => ReviewedGoalUpdate.fromPortableProposal(
          proposal: {...portable, change.key: change.value}, origin: origin,
          rawActionIndex: 0, snapshot: source, action: command), throwsStateError,
          reason: change.key);
    }
    final changed = SaraFinanceSnapshot.fromRecords(
        ownerUid: 'owner', conversationId: 'conversation', sessionEpoch: 99,
        asOf: now, goals: source.goals.map((g) => g..title = 'Changed').toList(),
        accounts: const [], transactions: source.transactions,
        occurrences: source.occurrences, preferences: const {});
    expect(() => ReviewedGoalUpdate.fromPortableProposal(
        proposal: portable, origin: origin, rawActionIndex: 0,
        snapshot: changed, action: command), throwsStateError);
    for (final kind in ['dataset', 'preferences', 'cycle', 'deleted']) {
      final currentGoals = source.goals;
      final currentCycles = source.occurrences;
      if (kind == 'deleted') currentGoals.single.deletedAt = now;
      if (kind == 'cycle') currentCycles.first.fulfilledAmount += 1;
      final changed = SaraFinanceSnapshot.fromRecords(
          ownerUid: 'owner', conversationId: 'conversation', sessionEpoch: 99,
          asOf: now, goals: currentGoals, accounts: const [],
          transactions: source.transactions, occurrences: currentCycles,
          preferences: kind == 'preferences' ? {'currency': 'INR'} : {},
          datasetState: kind == 'dataset' ? {'revision': 'replacement'} : {});
      expect(() => ReviewedGoalUpdate.fromPortableProposal(
          proposal: portable, origin: origin, rawActionIndex: 0,
          snapshot: changed, action: command), throwsStateError, reason: kind);
    }
  });

  test('portable recurring proposal cannot use an expired next contribution', () {
    final command = action({'cycleTargetAmount': 7000});
    final source = snapshot();
    final portable = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: source, goalUuid: 'goal', action: command)
        .portableProposal(origin, 0);
    expect(() => ReviewedGoalUpdate.fromPortableProposal(
        proposal: portable, origin: origin, rawActionIndex: 0,
        snapshot: source.withAsOf(now.add(const Duration(days: 400))),
        action: command), throwsStateError);
  });

  for (final patch in [{'archived': true}, {'archived': false}, {'remove': true}]) {
    test('reviewed lifecycle survives goal-flush interruption: $patch', () async {
      if (patch['archived'] == false) {
        goals.get(11)!.archived = true;
        await goals.put(11, goals.get(11)!);
      }
      await Hive.close(); await open();
      final cyclesBefore = occurrences.values.map((row) => row.toJson()).toList();
      final (update, receipt) = await prepare(patch);
      await expectLater(journal(fault: (step) async {
        if (step == 'goal') throw StateError('Interrupted after goal flush');
      }).apply('owner', receipt.operationId), throwsStateError);
      await Hive.close(); await open();
      await journal().apply('owner', receipt.operationId);
      expect(goals.get(11)!.toJson(), update.plan['goalAfter']);
      expect(goals.get(11)!.recurrenceCount,36);
      expect(goals.get(11)!.scheduleVersion,update.before.scheduleVersion);
      expect(transactions.isEmpty,true);
      if (patch['remove'] == true) {
        expect(goals.get(11)!.deletedAt,isNotNull);
        expect(occurrences.values.every((row)=>row.deletedAt != null),true);
      } else {
        expect(occurrences.values.map((row)=>row.toJson()).toList(),cyclesBefore);
      }
      final uploads=jsonEncode(outbox.toMap());
      await journal().apply('owner', receipt.operationId);
      expect(jsonEncode(outbox.toMap()),uploads);
    });
  }

  for (final enabled in [false, true]) {
    test('one-time reminders $enabled survive journal recovery without financial changes', () async {
      final goal = SavingsGoal(uuid: 'goal', title: 'Trip', type: 'custom',
          priority: 'medium', targetAmount: 1000, targetDate: DateTime(2030),
          remindersMuted: enabled, created_at: DateTime(2025))..id = 11;
      await goals.put(11, goal);
      await occurrences.clear();
      final before = goal.toJson();
      final (update, receipt) = await prepare({'remindersEnabled': enabled});
      expect(update.plan['occurrenceChanges'], isEmpty);
      await expectLater(journal(fault: (step) async {
        if (step == 'goal') throw StateError('Interrupted reminder write');
      }).apply('owner', receipt.operationId), throwsStateError);
      await Hive.close(); await open();
      await journal().apply('owner', receipt.operationId);
      final after = goals.get(11)!.toJson();
      expect(after, update.plan['goalAfter']);
      expect(goals.get(11)!.remindersMuted, !enabled);
      expect({for (final key in before.keys) if (before[key] != after[key]) key},
          {'remindersMuted', 'updated_at'});
      expect(occurrences.isEmpty, isTrue);
      expect(transactions.isEmpty, isTrue);
      final uploads = jsonEncode(outbox.toMap());
      await journal().apply('owner', receipt.operationId);
      expect(jsonEncode(outbox.toMap()), uploads);
    });
  }

  test('unstarted future revision preserves first cycle count and closed history across restart', () async {
    final goal = goals.get(11)!
      ..recurrenceAnchorDate = DateTime(2027, 1, 1)
      ..stepUpAnchorDate = DateTime(2027, 1, 1)
      ..recurrenceCount = 22;
    await goals.put(11, goal);
    // Earlier schedule history is retained when the current schedule has not started.
    final old = GoalOccurrence.fromJson({
      ...occurrences.get(21)!.toJson(),
      'createdAt': DateTime(2025).toIso8601String(),
    })
      ..scheduleVersion = 0
      ..fulfilledAt = DateTime(2025, 12, 1)
      ..updatedAt = DateTime(2025, 12, 1);
    await occurrences.put(21, old);
    final historyBefore = jsonEncode(old.toJson());
    await occurrences.delete(22);
    final first = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.windowForIndex(goal, 0)!)..id = 23;
    await occurrences.put(23, first);
    final (update, receipt) = await prepare({'cycleTargetAmount': 650});
    expect(update.after.recurrenceAnchorDate, DateTime(2027, 1, 1));
    expect(update.after.recurrenceCount, 22);
    expect(update.after.cycleTargetAmount, 650);
    expect(update.after.stepUpPercent, goal.stepUpPercent);
    expect(update.after.stepUpIntervalMonths, goal.stepUpIntervalMonths);
    await journal().apply('owner', receipt.operationId);
    await Hive.close();
    await open();
    expect(goals.get(11)!.toJson(), update.plan['goalAfter']);
    expect(occurrences.get(23)!.deletedAt, isNotNull);
    expect(occurrences.get(23)!.status, GoalOccurrenceStatus.open.name);
    expect(jsonEncode(occurrences.get(21)!.toJson()), historyBefore);
    expect(transactions.isEmpty, true);
    expect(outbox.length, 2);
    await journal().apply('owner', receipt.operationId);
    expect(goals.get(11)!.recurrenceCount, 22);
    expect(outbox.length, 2);
  });

  test('funded future cycle offers activity without changing records', () async {
    final goal = goals.get(11)!
      ..recurrenceAnchorDate = DateTime(2027, 1, 1)
      ..stepUpAnchorDate = DateTime(2027, 1, 1)
      ..recurrenceCount = 22;
    await goals.put(11, goal);
    await occurrences.clear();
    final future = GoalScheduleService.occurrenceForWindow(
        goal, GoalScheduleService.windowForIndex(goal, 0)!)
      ..id = 21
      ..fulfilledAmount = 1;
    await occurrences.put(21, future);
    final beforeGoal = jsonEncode(goal.toJson());
    final beforeCycle = jsonEncode(future.toJson());
    final proposal = action({'cycleTargetAmount': 650});
    expect(
        () => ReviewedGoalUpdate.fromResolvedSnapshot(
            snapshot: snapshot(), goalUuid: 'goal', action: proposal),
        throwsA(isA<GoalUpdateClarification>()
            .having((e) => e.question.field, 'resolution field',
                'goalScheduleResolution')
            .having((e) => e.question.prompt, 'actual cycle blocker',
                contains('Resolve the open cycle'))
            .having((e) => e.question.options.map((o) => o.value).toList(),
                'activity or cancellation',
                ["Open this goal's activity", 'Cancel this schedule change'])
            .having((e) => e.payload, 'original request', proposal.payload)));
    expect(jsonEncode(goals.get(11)!.toJson()), beforeGoal);
    expect(jsonEncode(occurrences.get(21)!.toJson()), beforeCycle);
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);

    final rename = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal',
        action: action({'title': 'Retirement plan'}));
    expect(rename.after.title, 'Retirement plan');
    expect(rename.after.scheduleVersion, goal.scheduleVersion);
    expect(rename.after.recurrenceCount, 22);
    expect(jsonEncode(goals.get(11)!.toJson()), beforeGoal);
    expect(jsonEncode(occurrences.get(21)!.toJson()), beforeCycle);
  });

  for (final faultAt in ['afterPrepare', 'beforePlan', 'afterPlan']) {
    test(
        'private proposal survives reopen after $faultAt without starting Apply',
        () async {
      final proposal = action({'title': 'Retirement plan'});
      final update = ReviewedGoalUpdate.fromResolvedSnapshot(
          snapshot: snapshot(), goalUuid: 'goal', action: proposal);
      final originalGoal = goals.get(11)!.toJson();
      final interrupted =
          _ProposalFaultStore(box: receipts, ownerGuard: guard, fault: faultAt);
      await expectLater(
          interrupted.prepareGoalProposals(
              origin: origin,
              actions: [proposal],
              updates: {0: update},
              isCurrent: () => true),
          throwsStateError);
      expect(receipts.length, 1);
      expect((await store.read(origin, 0))!.attemptStarted, isFalse);
      expect(goals.get(11)!.toJson(), originalGoal);
      expect(outbox.isEmpty, isTrue);
      await Hive.close();
      await open();
      final timestamp = await store.prepareGoalProposals(
          origin: origin,
          actions: [proposal],
          updates: {0: update},
          isCurrent: () => true);
      final frozenTimestamp = DateTime.parse(update.plan['asOf'] as String);
      expect(timestamp, frozenTimestamp);
      final prepared = (await store.read(origin, 0))!;
      expect(prepared.state, ReviewedActionState.prepared);
      expect(prepared.attemptStarted, isFalse);
      expect(prepared.mutationPlan,
          update.freezeForOperation(prepared.operationId));
      final stored = jsonEncode(prepared.toMap());
      final later = ReviewedGoalUpdate.fromResolvedSnapshot(
          snapshot: snapshot().withAsOf(now.add(const Duration(days: 1))),
          goalUuid: 'goal',
          action: proposal);
      expect(
          await store.prepareGoalProposals(
              origin: origin,
              actions: [proposal],
              updates: {0: later},
              isCurrent: () => true),
          frozenTimestamp);
      expect(jsonEncode((await store.read(origin, 0))!.toMap()), stored);
      // Hive persists DateTime at millisecond precision, as the frozen plan does.
      expect(goals.get(11)!.toJson(), update.plan['goalBefore']);
      expect(outbox.isEmpty, isTrue);
      expect(transactions.isEmpty, isTrue);
    });
  }

  test('private proposal refuses incomplete action sets before storage',
      () async {
    final proposal = action({'title': 'Retirement plan'});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: proposal);
    await expectLater(
        store.prepareGoalProposals(
            origin: origin,
            actions: [proposal, proposal],
            updates: {0: update},
            isCurrent: () => true),
        throwsStateError);
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
  });

  test('context changing during private preparation prevents publication',
      () async {
    var current = true;
    final proposal = action({'title': 'Retirement plan'});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: proposal);
    final changed = _ProposalFaultStore(
        box: receipts,
        ownerGuard: guard,
        afterStep: (step) {
          if (step == 'afterPrepare') current = false;
        });
    await expectLater(
        changed.prepareGoalProposals(
            origin: origin,
            actions: [proposal],
            updates: {0: update},
            isCurrent: () => current),
        throwsStateError);
    final receipt = (await store.read(origin, 0))!;
    expect(receipt.attemptStarted, isFalse);
    expect(receipt.mutationPlan, isNull);
    expect(goals.get(11)!.title, 'Retirement');
    expect(outbox.isEmpty, isTrue);
  });

  test('private proposal refuses stale context and invalidated original',
      () async {
    final proposal = action({'title': 'Retirement plan'});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: proposal);
    await expectLater(
        store.prepareGoalProposals(
            origin: origin,
            actions: [proposal],
            updates: {0: update},
            isCurrent: () => false),
        throwsStateError);
    expect(receipts.isEmpty, isTrue);
    await store.prepareGoalProposals(
        origin: origin,
        actions: [proposal],
        updates: {0: update},
        isCurrent: () => true);
    final prepared = (await store.read(origin, 0))!;
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: prepared.payloadHash,
        state: ReviewedActionState.invalidated);
    await expectLater(
        store.prepareGoalProposals(
            origin: origin,
            actions: [proposal],
            updates: {0: update},
            isCurrent: () => true),
        throwsStateError);
    expect(
        (await store.read(origin, 0))!.state, ReviewedActionState.invalidated);
    expect(outbox.isEmpty, isTrue);
  });

  test('applied review proof survives restart before cloud acknowledgment',
      () async {
    final proposal = action({'cycleTargetAmount': 6000});
    final (update, receipt) = await prepare({'cycleTargetAmount': 6000});
    const extra = ChatbotAction(
        type: ChatbotActionType.createAccount,
        payload: {'name': 'Savings', 'balance': 1234.567});
    final entries = [IndexedChatbotAction(rawActionIndex: 0, action: proposal)];
    Future<({bool applied, bool needsAcknowledgment})> proof(
            {int? version = 2, List<IndexedChatbotAction>? actions}) =>
        store.reviewState(
            origin: origin,
            entries: actions ?? entries,
            reviewedActionContractVersion: version);
    expect((await proof()).applied, isFalse);
    await journal().apply('owner', receipt.operationId);
    await Hive.close();
    await open();
    final before = jsonEncode(receipts.toMap());
    expect(await proof(), (applied: true, needsAcknowledgment: true));
    expect((await proof(version: null)).applied, isFalse);
    expect((await proof(actions: [entries.single, entries.single])).applied,
        isFalse);
    expect(
        (await proof(actions: [
          IndexedChatbotAction(
              rawActionIndex: 0,
              action: action({'cycleTargetAmount': 6000.001}))
        ]))
            .applied,
        isFalse);
    final mixed = [
      ...entries,
      const IndexedChatbotAction(rawActionIndex: 3, action: extra)
    ];
    expect((await proof(actions: mixed)).applied, isFalse);
    final pending =
        await store.prepare(origin: origin, rawActionIndex: 3, action: extra);
    expect((await proof(actions: mixed)).applied, isFalse);
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 3,
        payloadHash: pending.payloadHash,
        state: ReviewedActionState.committed);
    expect(await proof(actions: mixed),
        (applied: true, needsAcknowledgment: true));
    expect(jsonEncode(receipts.get(receipt.operationId)),
        jsonEncode((jsonDecode(before) as Map)[receipt.operationId]));
    await store.acknowledgeReview(
        origin: origin, entries: mixed, saveMarker: () async {});
    expect(await proof(actions: mixed),
        (applied: true, needsAcknowledgment: false));
    expect(goals.get(11)!.toJson(), update.plan['goalAfter']);
    expect(outbox.length, 2);
  });

  test(
      'partial batch retains an untouched frozen goal after another goal commits',
      () async {
    final other = SavingsGoal(
        uuid: 'other-goal',
        title: 'Travel',
        type: 'custom',
        priority: 'medium',
        targetAmount: 10000,
        targetDate: DateTime(2027),
        created_at: DateTime(2025),
        updated_at: DateTime(2025))
      ..id = 12;
    await goals.put(12, other);
    const edit = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': 'sr_22345678-1234-4234-8234-123456789012',
      'patch': {'title': 'Summer travel'},
    });
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: other.uuid, action: edit);
    var pending = await store.prepare(
        origin: origin, rawActionIndex: 1, action: edit, goalUpdate: update);
    pending = await store.savePlan(
        origin: origin,
        rawActionIndex: 1,
        payloadHash: pending.payloadHash,
        mutationPlan: update.freezeForOperation(pending.operationId));
    final (_, first) = await prepare({'cycleTargetAmount': 6000});
    await journal().apply('owner', first.operationId);
    final current = snapshot();
    expect(current.revision,
        isNot(pending.mutationPlan!['binding']['snapshotRevision']));

    final remaining = ReviewedGoalUpdate.fromStoredProposal(
        proposal: pending.mutationPlan!, snapshot: current, action: edit);
    expect(remaining.plan, pending.mutationPlan);
    expect(remaining.after.title, 'Summer travel');
    expect(goals.get(11)!.scheduleVersion, 2);
    expect(goals.get(12)!.title, 'Travel');
    expect(outbox.length, 2);
    expect((await store.read(origin, 1))!.attemptStarted, isFalse);
  });

  test(
      'frozen target review rejects changed context, funding and cycle history',
      () {
    final edit = action({'title': 'Retirement plan'});
    final base = snapshot();
    final proposal = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: base, goalUuid: 'goal', action: edit);
    expect(
        () => ReviewedGoalUpdate.fromStoredProposal(
            proposal: proposal.plan, snapshot: base, action: edit),
        returnsNormally);
    final changedCycles = base.occurrences;
    changedCycles.first.note = 'User changed this cycle';
    final funding = AccountTransaction(
        accountId: 1,
        accountUuid: 'account',
        goalUuid: 'goal',
        uuid: 'new-funding',
        amount: 100,
        date: now,
        type: 'credit',
        created_at: now,
        updated_at: now)
      ..id = 31;
    final alternatives = [
      SaraFinanceSnapshot.fromRecords(
          ownerUid: base.ownerUid,
          conversationId: base.conversationId,
          sessionEpoch: base.sessionEpoch,
          asOf: now,
          goals: base.goals,
          accounts: base.accounts,
          transactions: base.transactions,
          occurrences: base.occurrences,
          preferences: const {'currency': 'INR'}),
      SaraFinanceSnapshot.fromRecords(
          ownerUid: base.ownerUid,
          conversationId: base.conversationId,
          sessionEpoch: base.sessionEpoch,
          asOf: now,
          goals: base.goals,
          accounts: base.accounts,
          transactions: base.transactions,
          occurrences: base.occurrences,
          preferences: base.preferences,
          datasetState: const {'generation': 'new'}),
      SaraFinanceSnapshot.fromRecords(
          ownerUid: base.ownerUid,
          conversationId: base.conversationId,
          sessionEpoch: base.sessionEpoch,
          asOf: now,
          goals: base.goals,
          accounts: base.accounts,
          transactions: [...base.transactions, funding],
          occurrences: base.occurrences,
          preferences: base.preferences),
      SaraFinanceSnapshot.fromRecords(
          ownerUid: base.ownerUid,
          conversationId: base.conversationId,
          sessionEpoch: base.sessionEpoch,
          asOf: now,
          goals: base.goals,
          accounts: base.accounts,
          transactions: base.transactions,
          occurrences: changedCycles,
          preferences: base.preferences),
    ];
    for (final changed in alternatives) {
      expect(
          () => ReviewedGoalUpdate.fromStoredProposal(
              proposal: proposal.plan, snapshot: changed, action: edit),
          throwsStateError);
    }
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
    expect(transactions.isEmpty, isTrue);
    expect(occurrences.get(21)!.note, isNull);
  });

  test('missing end and increase values ask for the exact input without writes',
      () async {
    final source = goals.get(11)!;
    source.recurrenceEndType = 'ongoing';
    source.recurrenceCount = null;
    source.stepUpPercent = null;
    await goals.put(11, source);
    for (final item in [
      ({'recurrenceEndType': 'endDate'}, 'recurrenceEndDate'),
      ({'recurrenceEndType': 'occurrenceCount'}, 'recurrenceCount'),
      ({'stepUpPercent': 5}, 'stepUpIntervalMonths'),
      ({'stepUpIntervalMonths': 12}, 'stepUpPercent'),
    ]) {
      expect(
          () => ReviewedGoalUpdate.fromResolvedSnapshot(
              snapshot: snapshot(), goalUuid: 'goal', action: action(item.$1)),
          throwsA(isA<GoalUpdateClarification>().having(
              (error) => error.question.field, 'requested field', item.$2)));
    }
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
    expect(goals.get(11)!.scheduleVersion, 1);
  });

  test(
      'payment goals reject saving-only intent before irrelevant clarification',
      () async {
    final source = goals.get(11)!;
    source.goalMode = 'recurringObligation';
    source.stepUpPercent = null;
    await goals.put(11, source);
    for (final patch in [
      {'overallTargetAmount': 100000},
      {'overallTargetAmount': null},
      {'stepUpPercent': 5},
      {'stepUpIntervalMonths': 12},
    ]) {
      expect(
          () => ReviewedGoalUpdate.fromResolvedSnapshot(
              snapshot: snapshot(), goalUuid: 'goal', action: action(patch)),
          throwsA(isA<StateError>().having(
              (error) => error is GoalUpdateClarification,
              'not an unrelated question',
              false)));
    }
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
  });

  test(
      'frozen review retains original clock and rejects a now-stale cycle boundary',
      () {
    final proposal = action({'cycleTargetAmount': 6000});
    final original = snapshot();
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: original, goalUuid: 'goal', action: proposal);
    final later = original.withAsOf(DateTime(2026, 2, 6));
    expect(later.revision, original.revision);
    expect(
        () => ReviewedGoalUpdate.fromStoredProposal(
            proposal: update.plan, snapshot: later, action: proposal),
        throwsStateError);
    final metadataAction = action({'title': 'Renamed'});
    final metadata = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: original, goalUuid: 'goal', action: metadataAction);
    final reopened = ReviewedGoalUpdate.fromStoredProposal(
        proposal: metadata.plan, snapshot: later, action: metadataAction);
    expect(reopened.plan, metadata.plan);
    expect(reopened.plan['asOf'],
        now.toIso8601String().replaceFirst('000296', '000'));
  });

  test(
      'session accepts only issued references and refuses stale/new-chat contexts',
      () async {
    var current = true;
    final session = await SaraToolSession.open(
        store: readStore(),
        ownerUid: 'owner',
        conversationId: 'conversation',
        isContextCurrent: () => current);
    expect(session.reviewedGoalEditContractVersion, isNull);
    await expectLater(
        session.reviewGoalUpdate(action({'cycleTargetAmount': 6000})),
        throwsA(isA<GoalUpdateClarification>().having(
            (e) => e.question.field, 'unissued reference', 'goalSelection')));
    final invented = ChatbotAction(type: ChatbotActionType.updateGoal,
        payload: {'goalRef': 'sr_00000000-0000-0000-0000-000000000000',
          'patch': {'targetAmount': 11000}});
    await expectLater(session.reviewGoalUpdate(invented),
        throwsA(isA<GoalUpdateClarification>().having(
            (e) => e.question.options.first.label, 'safe recovery', 'View my goals')));
    expect(receipts.isEmpty, true);
    expect(outbox.isEmpty, true);
    final results = await session.execute(SaraToolRequest(
        requestId: 'goals-01',
        tool: SaraToolName.listGoals,
        arguments: {'scope': 'active'}));
    final issued = (results.data!['items'] as List).single['goalRef'];
    expect(session.reviewedGoalEditContractVersion, 2);
    final edit = ChatbotAction(type: ChatbotActionType.updateGoal, payload: {
      'goalRef': issued,
      'patch': {'cycleTargetAmount': 6000}
    });
    final bound = await session.reviewGoalUpdate(edit);
    expect(bound.targetUuid, 'goal');
    expect(bound.after.scheduleVersion, 2);
    current = false;
    await expectLater(session.reviewGoalUpdate(edit), throwsStateError);
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
  });

  test('record updates reject unissued, cross-kind and stale references', () async {
    await accounts.put(1, Account(uuid: 'account', name: 'Savings', accountType: 'bankSavings', currentBalance: 1000)..id = 1);
    await transactions.put(1, AccountTransaction(id: 1, uuid: 'activity', accountId: 1,
        accountUuid: 'account', goalUuid: 'goal', amount: 250,
        date: DateTime(2025, 12, 1), type: 'credit'));
    var current = true;
    final session = await SaraToolSession.open(store: readStore(), ownerUid: 'owner',
        conversationId: 'conversation', isContextCurrent: () => current);
    ChatbotAction rename(String reference) => ChatbotAction(type: ChatbotActionType.updateAccount,
        payload: {'accountRef': reference, 'patch': {'name': 'Renamed'}});
    await expectLater(session.reviewRecordUpdate(rename(ref)), throwsStateError);
    final goalResults = await session.execute(SaraToolRequest(requestId: 'goal-record-01',
        tool: SaraToolName.listGoals, arguments: {'scope': 'all'}));
    final goalReference = (goalResults.data!['items'] as List).single['goalRef'] as String;
    await expectLater(session.reviewRecordUpdate(rename(goalReference)), throwsStateError);
    final accountResults = await session.execute(SaraToolRequest(requestId: 'account-record-01',
        tool: SaraToolName.listAccounts, arguments: {'scope': 'all'}));
    final accountReference = (accountResults.data!['items'] as List).single['accountRef'] as String;
    expect((await session.reviewRecordUpdate(rename(accountReference))).targetUuid, 'account');
    await expectLater(session.reviewRecordUpdate(ChatbotAction(type: ChatbotActionType.deleteTransaction,
        payload: {'activityRef': accountReference})), throwsStateError);
    ChatbotAction correct(String reference) => ChatbotAction(
        type: ChatbotActionType.updateTransaction,
        payload: {'activityRef': reference, 'patch': {'amount': 300}});
    await expectLater(session.reviewRecordUpdate(correct(ref)), throwsStateError);
    await expectLater(session.reviewRecordUpdate(correct(accountReference)), throwsStateError);
    final activityResults = await session.execute(SaraToolRequest(requestId: 'activity-record-01',
        tool: SaraToolName.listAccountActivity, arguments: {'accountRef': accountReference}));
    final activityReference = (activityResults.data!['items'] as List).single['activityRef'] as String;
    final correction = await session.reviewRecordUpdate(correct(activityReference));
    expect(correction.targetUuid, 'activity');
    expect(correction.plan['resolvedPayload']['amount'], 300);
    expect(correction.plan['resolvedPayload']['goalUuid'], 'goal');
    current = false;
    await expectLater(session.reviewRecordUpdate(correct(activityReference)), throwsStateError);
    await expectLater(session.reviewRecordUpdate(rename(accountReference)), throwsStateError);
    expect(receipts.isEmpty, true);
    expect(outbox.isEmpty, true);
  });

  test(
      'snapshot waits through partial durable transition and sees only complete records',
      () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 6000});
    final entered = Completer<void>(), release = Completer<void>();
    final write = journal(fault: (step) async {
      if (step == 'goal') {
        entered.complete();
        await release.future;
      }
    }).apply('owner', receipt.operationId);
    await entered.future;
    var readFinished = false;
    final read = readStore()
        .capture(ownerUid: 'owner', conversationId: 'conversation')
        .then((value) {
      readFinished = true;
      return value;
    });
    await Future<void>.delayed(Duration.zero);
    expect(readFinished, isFalse);
    release.complete();
    await write;
    final actual = await read;
    expect(actual.goals.single.scheduleVersion, 2);
    expect(
        actual.occurrences.singleWhere((r) => r.id == 22).deletedAt, isNotNull);
    expect(outbox.length, 2);
  });

  test('pure snapshot fails closed before explicit pending recovery', () async {
    await prepare({'cycleTargetAmount': 6000});
    await expectLater(
        readStore().capture(ownerUid: 'owner', conversationId: 'conversation'),
        throwsStateError);
    expect(goals.get(11)!.scheduleVersion, 1);
    expect(outbox.isEmpty, isTrue);
    await readStore().recoverReviewedGoalUpdates();
    expect(
        (await store.read(origin, 0))!.state, ReviewedActionState.notApplied);
  });

  test(
      'typed upload intent validates receipt, exact payload and owner but preserves later edits',
      () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 6000});
    await journal().apply('owner', receipt.operationId);
    for (final operation in outbox.values) {
      expect(ReviewedGoalUpdateJournal.isUploadIntent(operation), isTrue);
      expect(
          () => ReviewedGoalUpdateJournal.validateUploadIntent(
              operation, 'owner', receipts),
          returnsNormally);
      expect(
          () => ReviewedGoalUpdateJournal.validateUploadIntent(
              operation, 'other', receipts),
          throwsStateError);
      final altered = jsonDecode(jsonEncode(operation)) as Map<String, dynamic>;
      (altered['data'] as Map)['uuid'] = 'wrong-target';
      expect(
          () => ReviewedGoalUpdateJournal.validateUploadIntent(
              altered, 'owner', receipts),
          throwsStateError);
    }
    final newer = SavingsGoal.fromJson(goals.get(11)!.toJson())
      ..id = 11
      ..title = 'Explicit later manual edit';
    await goals.put(11, newer);
    for (final operation in outbox.values) {
      ReviewedGoalUpdateJournal.validateUploadIntent(
          operation, 'owner', receipts);
    }
    expect(goals.get(11)!.title, 'Explicit later manual edit');
    final raw = Map<String, dynamic>.from(receipts.get(receipt.operationId)!)
      ..['state'] = 'prepared';
    await receipts.put(receipt.operationId, raw);
    expect(
        () => ReviewedGoalUpdateJournal.validateUploadIntent(
            outbox.values.first, 'owner', receipts),
        throwsStateError);
  });

  test('incomplete frozen upload set is rejected before any finance write',
      () async {
    final proposal = action({'cycleTargetAmount': 6000});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: snapshot(), goalUuid: 'goal', action: proposal);
    final receipt = await store.prepare(
        origin: origin,
        rawActionIndex: 0,
        action: proposal,
        goalUpdate: update);
    final incomplete = update.freezeForOperation(receipt.operationId)
      ..['outboxOperations'] = [];
    await store.savePlan(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: receipt.payloadHash,
        mutationPlan: incomplete);
    await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: receipt.payloadHash);
    await expectLater(
        journal().apply('owner', receipt.operationId), throwsStateError);
    expect(goals.get(11)!.scheduleVersion, 1);
    expect(occurrences.get(22)!.deletedAt, isNull);
    expect(outbox.isEmpty, isTrue);
  });

  test('one-time date edits and completed/archived metadata preserve identity',
      () {
    final source = SavingsGoal.fromJson(goals.get(11)!.toJson())
      ..id = 11
      ..goalMode = 'oneTime'
      ..stepUpPercent = null
      ..targetDate = DateTime(2030)
      ..completed = true
      ..archived = true;
    SaraFinanceSnapshot oneTime() => SaraFinanceSnapshot.fromRecords(
        ownerUid: 'owner',
        conversationId: 'conversation',
        sessionEpoch: guard.sessionEpoch,
        asOf: now,
        goals: [source],
        accounts: [],
        transactions: [],
        occurrences: [],
        preferences: {});
    final update = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: oneTime(),
        goalUuid: 'goal',
        action: action({'targetDate': '2031-03-02', 'title': 'Updated'}));
    expect(update.after.targetDate, DateTime(2031, 3, 2));
    expect(update.after.uuid, source.uuid);
    expect(update.after.id, 11);
    expect(update.after.archived, isTrue);
    expect(update.after.completed, isTrue);
    expect(update.after.scheduleVersion, 1);
    source.goalMode = 'recurringContribution';
    source.targetDate = null;
    final metadata = ReviewedGoalUpdate.fromResolvedSnapshot(
        snapshot: oneTime(),
        goalUuid: 'goal',
        action: action({'title': 'Only title'}));
    expect(metadata.after.completed, isTrue);
    expect(metadata.after.scheduleVersion, 1);
    expect(
        () => ReviewedGoalUpdate.fromResolvedSnapshot(
            snapshot: oneTime(),
            goalUuid: 'goal',
            action: action({'cycleTargetAmount': 7000})),
        throwsStateError);
  });

  test('initialized empty signed-out finance can read without mutation',
      () async {
    await goals.clear();
    await occurrences.clear();
    await state.clear();
    uid = null;
    final guest = FinanceOwnerGuard.forTesting(
        currentAuthUid: () => uid,
        store: FinanceOwnerStore(
            stateBox: state,
            archiveBox: archives,
            dataBoxes: [
              FinanceOwnerDataBox.fromBox('goals', goals),
              FinanceOwnerDataBox.fromBox('receipts', receipts)
            ]));
    await guest.initializeWithResolvedAuth(null);
    final stateBefore = state.toMap();
    expect(
        await guest.runFinancial(() => Future.value(goals.values.toList()),
            readOnly: true),
        isEmpty);
    expect(state.toMap(), stateBefore);
    expect(receipts.isEmpty, isTrue);
    expect(outbox.isEmpty, isTrue);
    await expectLater(
        guest.runFinancial(() => Future.value()), throwsStateError);
  });

  test('target must be resolved before receipt preparation', () async {
    await expectLater(
        store.prepare(
            origin: origin,
            rawActionIndex: 0,
            action: action({'cycleTargetAmount': 6000})),
        throwsStateError);
    expect(receipts.isEmpty, isTrue);
    expect(goals.get(11)!.scheduleVersion, 1);
  });

  test(
      'omission preserves growth, removal keeps accrued amount, explicit old base wins',
      () {
    ReviewedGoalUpdate make(Map<String, dynamic> patch) =>
        ReviewedGoalUpdate.fromResolvedSnapshot(
            snapshot: snapshot(), goalUuid: 'goal', action: action(patch));
    final metadata = make({'title': 'New title'});
    expect(metadata.after.stepUpPercent, 10);
    expect(metadata.after.scheduleVersion, 1);
    expect(metadata.after.recurrenceCount, 36);
    expect(make({'stepUpPercent': null}).after.effectiveCycleTarget, 5500);
    final explicit = make({'stepUpPercent': null, 'cycleTargetAmount': 5000});
    expect(explicit.after.effectiveCycleTarget, 5000);
    expect(explicit.after.stepUpPercent, isNull);
    expect(explicit.after.recurrenceCount, 23);
    expect(explicit.after.recurrenceAnchorDate, DateTime(2026, 2, 5));
  });

  test(
      'complete transition preserves IDs/history and is idempotent after reopening',
      () async {
    final (update, receipt) = await prepare({'stepUpPercent': null});
    final closed = occurrences.get(21)!.toJson();
    await journal().apply('owner', receipt.operationId);
    expect(
        ReviewedGoalUpdateJournal.same(
            goals.get(11)!.toJson(), update.plan['goalAfter']),
        isTrue);
    expect(goals.get(11)!.id, 11);
    expect(goals.get(11)!.scheduleVersion, 2);
    expect(occurrences.get(22)!.deletedAt, isNotNull);
    expect(occurrences.get(21)!.toJson(), closed);
    expect(outbox.length, 2);
    final keys = outbox.keys.toList();
    await Hive.close();
    await open();
    await journal().recover();
    await journal().apply('owner', receipt.operationId);
    expect(goals.get(11)!.scheduleVersion, 2);
    expect(outbox.keys.toList(), keys);
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
  });

  for (final faultAt in [
    'goal',
    'occurrence:22',
    'outbox:first',
    'outbox:second',
    'committed'
  ]) {
    test('real-Hive close/reopen completes frozen intent after $faultAt',
        () async {
      final (update, receipt) = await prepare({'cycleTargetAmount': 6000});
      var outboxSteps = 0;
      await expectLater(
          journal(fault: (step) async {
            if (step.startsWith('outbox:')) outboxSteps++;
            if (step == faultAt ||
                faultAt == 'outbox:first' && outboxSteps == 1 ||
                faultAt == 'outbox:second' && outboxSteps == 2) {
              throw StateError('Stopped at $step');
            }
          }).apply('owner', receipt.operationId),
          throwsStateError);
      await Hive.close();
      await open();
      await journal().recover();
      expect(
          ReviewedGoalUpdateJournal.same(
              goals.get(11)!.toJson(), update.plan['goalAfter']),
          isTrue);
      expect(goals.get(11)!.scheduleVersion, 2);
      expect(occurrences.get(22)!.deletedAt, isNotNull);
      expect(outbox.length, 2);
      expect(
          (await store.read(origin, 0))!.state, ReviewedActionState.committed);
      final all = outbox.toMap();
      await journal().recover();
      expect(outbox.toMap(), all);
    });
  }

  test(
      'stopped before first finance write is notApplied and reuses frozen retry',
      () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 6000});
    await Hive.close();
    await open();
    await journal().recover();
    expect(
        (await store.read(origin, 0))!.state, ReviewedActionState.notApplied);
    expect(goals.get(11)!.scheduleVersion, 1);
    expect(outbox.isEmpty, isTrue);
    await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: receipt.payloadHash);
    await journal().apply('owner', receipt.operationId);
    expect(goals.get(11)!.scheduleVersion, 2);
  });

  test('third-state edit blocks without overwriting or queueing', () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 6000});
    final changed = SavingsGoal.fromJson(goals.get(11)!.toJson())
      ..id = 11
      ..title = 'Other edit';
    await goals.put(11, changed);
    await goals.flush();
    await Hive.close();
    await open();
    await expectLater(journal().recover(), throwsStateError);
    expect(goals.get(11)!.title, 'Other edit');
    expect(outbox.isEmpty, isTrue);
    expect(receipts.get(receipt.operationId)!['state'], 'uncertain');
    expect(occurrences.get(22)!.deletedAt, isNull);
  });

  test('foreign-owner pending intent fails closed and retains all finance',
      () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 6000});
    final before = goals.get(11)!.toJson();
    final foreign =
        Map<String, dynamic>.from(receipts.get(receipt.operationId)!)
          ..['ownerUid'] = 'other';
    await receipts.put(receipt.operationId, foreign);
    await expectLater(journal().recover(), throwsStateError);
    expect(goals.get(11)!.toJson(), before);
    expect(outbox.isEmpty, isTrue);
  });

  test('no-op commits its review without financial writes or upload intents',
      () async {
    final (_, receipt) = await prepare({'cycleTargetAmount': 5000});
    final steps = <String>[];
    await journal(fault: (step) async {
      steps.add(step);
    }).apply('owner', receipt.operationId);
    expect(steps, ['committed']);
    expect(outbox.isEmpty, isTrue);
    expect(goals.get(11)!.scheduleVersion, 1);
  });

  test(
      'strict patch rejects identity, malformed dates, null amount and unsupported values',
      () {
    for (final patch in [
      {'goalUuid': 'other'},
      {'cycleTargetAmount': null},
      {'recurrenceAnchorDate': '2026-02-30'},
      {'stepUpIntervalMonths': 6},
      {'stepUpPercent': double.infinity},
      {'recurrenceCount': 0},
      <String, dynamic>{}
    ]) {
      expect(() => ReviewedGoalPatch({'goalRef': ref, 'patch': patch}),
          throwsFormatException);
    }
  });

  test('write version has separate request hash without changing old hashes',
      () {
    final old = SaathiCallableClient.requestHashForTesting(
        feature: 'chat', prompt: 'hello', tier: 'basic');
    final read = SaathiCallableClient.requestHashForTesting(
        feature: 'chat',
        prompt: 'hello',
        tier: 'basic',
        toolContractVersion: 1);
    final write = SaathiCallableClient.requestHashForTesting(
        feature: 'chat',
        prompt: 'hello',
        tier: 'basic',
        toolContractVersion: 1,
        reviewedActionContractVersion: 2);
    expect({old, read, write}.length, 3);
    expect(
        () => SaathiCallableClient.requestHashForTesting(
            feature: 'chat', prompt: 'hello', reviewedActionContractVersion: 2),
        throwsArgumentError);
    expect(
        () => SaathiCallableClient.requestHashForTesting(
            feature: 'final_plan',
            prompt: 'hello',
            toolContractVersion: 1,
            reviewedActionContractVersion: 2),
        throwsArgumentError);
  });
}
