import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/answer_suggestion_service.dart';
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
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_tool_session.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/finance_restore_journal.dart';
import 'package:goal_x/services/sync_outbox_contract.dart';

void main() {
  late Directory directory;
  late Box<SavingsGoal> goals;
  late Box<Account> accounts;
  late Box<AccountTransaction> transactions;
  late Box<GoalOccurrence> occurrences;
  late Map<String, Box<Map>> other;
  late FinanceOwnerGuard guard;
  late SaraFinanceSnapshotStore store;
  String? authUid;
  final now = DateTime(2026, 10, 21, 12);

  Future<SaraFinanceSnapshot> capture() =>
      store.capture(ownerUid: 'owner', conversationId: 'conversation');

  Future<Map<String, List<int>>> disk() async => {
        for (final file in directory.listSync().whereType<File>())
          if (file.path.endsWith('.hive')) file.path: await file.readAsBytes(),
      };

  setUpAll(() {
    Hive.registerAdapter<SavingsGoal>(SavingsGoalAdapter());
    Hive.registerAdapter<Account>(AccountAdapter());
    Hive.registerAdapter<AccountTransaction>(AccountTransactionAdapter());
    Hive.registerAdapter<GoalOccurrence>(GoalOccurrenceAdapter());
  });
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('sara-read-snapshot-');
    Hive.init(directory.path);
    goals = await Hive.openBox<SavingsGoal>(HiveBoxNames.savingsGoals);
    accounts = await Hive.openBox<Account>(HiveBoxNames.accounts);
    transactions =
        await Hive.openBox<AccountTransaction>(HiveBoxNames.transactions);
    occurrences =
        await Hive.openBox<GoalOccurrence>(HiveBoxNames.goalOccurrences);
    other = {};
    for (final name in [
      HiveBoxNames.userProfiles,
      HiveBoxNames.conversations,
      HiveBoxNames.ledgerMutations,
      HiveBoxNames.syncOutbox,
      HiveBoxNames.accountBalanceEvents,
      HiveBoxNames.reviewedActionReceipts,
      HiveBoxNames.financeOwnerState,
      HiveBoxNames.financeOwnerArchive
    ]) {
      other[name] = await Hive.openBox<Map>(name);
    }
    authUid = 'owner';
    guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => authUid,
      store: FinanceOwnerStore(
        stateBox: other[HiveBoxNames.financeOwnerState]!,
        archiveBox: other[HiveBoxNames.financeOwnerArchive]!,
        dataBoxes: [
          FinanceOwnerDataBox.fromBox(HiveBoxNames.savingsGoals, goals),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.accounts, accounts),
          FinanceOwnerDataBox.fromBox(HiveBoxNames.transactions, transactions),
          FinanceOwnerDataBox.fromBox(
              HiveBoxNames.goalOccurrences, occurrences),
          for (final entry in other.entries)
            if (entry.key != HiveBoxNames.financeOwnerState &&
                entry.key != HiveBoxNames.financeOwnerArchive)
              FinanceOwnerDataBox.fromBox(entry.key, entry.value),
        ],
      ),
    );
    await guard.initializeWithResolvedAuth('owner');
    await accounts.put(
        1,
        Account(
            uuid: 'account',
            name: 'Recorded savings',
            accountType: 'bankSavings',
            currentBalance: 2750,
            created_at: now,
            updated_at: now)
          ..id = 1);
    await goals.put(
        1,
        SavingsGoal(
            uuid: 'goal',
            title: 'Retirement',
            type: 'custom',
            targetDate: null,
            priority: 'medium',
            targetAmount: 10000,
            created_at: now,
            updated_at: now)
          ..id = 1);
    store = SaraFinanceSnapshotStore(
        guard: guard,
        goals: goals,
        accounts: accounts,
        transactions: transactions,
        occurrences: occurrences,
        ledger: other[HiveBoxNames.ledgerMutations]!,
        outbox: other[HiveBoxNames.syncOutbox]!,
        ownerState: other[HiveBoxNames.financeOwnerState]!,
        readPreferences: () => {
              'currency': 'INR',
              'notifications': {'enabled': true}
            },
        clock: () => now);
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('suggestions use current Hive records and exclude archived/tombstones',
      () async {
    final suggestions = AnswerSuggestionService.forTesting();
    List<String> chips(SaraFinanceSnapshot snapshot) => suggestions
        .contextualStarters(SuggestionAppState.fromSnapshot(snapshot));
    expect(chips(await capture()),
        containsAll(['Show my goals', 'Show my accounts']));
    final goal = goals.get(1)!..archived = true;
    final account = accounts.get(1)!..deletedAt = now;
    await goals.put(1, goal);
    await accounts.put(1, account);
    expect(chips(await capture()),
        ['Create a goal', 'Add an account', 'How does GoalX work?']);
    goal.archived = false;
    account.deletedAt = null;
    await goals.put(1, goal);
    await accounts.put(1, account);
    expect(chips(await capture()),
        containsAll(['Show my goals', 'Show my accounts']));
  });

  test('capture leaves all twelve real Hive files byte exact', () async {
    for (final box in Hive.isBoxOpen(HiveBoxNames.accounts)
        ? [goals, accounts, transactions, occurrences, ...other.values]
        : <Box>[]) {
      await box.flush();
    }
    final before = await disk();
    final snapshot = await capture();
    expect(snapshot.accounts.single.currentBalance, 2750);
    expect(snapshot.ownerUid, 'owner');
    expect(snapshot.conversationId, 'conversation');
    expect(before.length, 12);
    expect(await disk(), before);
  });

  test('detached models and nested preferences cannot alter snapshot or Hive',
      () async {
    final snapshot = await capture();
    final revision = snapshot.revision;
    snapshot.accounts.single.currentBalance = -999;
    snapshot.goals.single.title = 'changed';
    (snapshot.preferences['notifications'] as Map)['enabled'] = false;
    expect(snapshot.accounts.single.currentBalance, 2750);
    expect(snapshot.goals.single.title, 'Retirement');
    expect((snapshot.preferences['notifications'] as Map)['enabled'], true);
    expect(snapshot.revision, revision);
    expect(accounts.get(1)!.currentBalance, 2750);
    expect(goals.get(1)!.title, 'Retirement');
  });

  test(
      'revision changes for local edits without touching timestamp or generation',
      () async {
    final before = await capture();
    accounts.get(1)!.currentBalance = 3000;
    await accounts.put(1, accounts.get(1)!);
    final after = await capture();
    expect(after.revision, isNot(before.revision));
    expect(after.accounts.single.updated_at, before.accounts.single.updated_at);
    expect(before.accounts.single.currentBalance, 2750);
  });

  test('dataset replacement invalidates unchanged record snapshot', () async {
    final before = await capture();
    await other[HiveBoxNames.financeOwnerState]!.put('cloudDataset:owner',
        {'generation': 'replacement', 'archiveId': 'preserved'});
    expect((await capture()).revision, isNot(before.revision));
  });

  test('restored snapshot clock preserves revision but new records invalidate it',
      () async {
    final original = await capture();
    final revision = original.revision;
    final restored = original.withAsOf(DateTime.utc(2020, 1, 1));
    expect(restored.revision, revision);
    expect(restored.asOf, DateTime.utc(2020, 1, 1));
    accounts.get(1)!.currentBalance = 3100;
    await accounts.put(1, accounts.get(1)!);
    expect((await capture()).revision, isNot(revision));
    expect(original.revision, revision);
    expect(restored.revision, revision);
  });

  test('wrong owner and changed authentication fail before returning data',
      () async {
    await expectLater(
        store.capture(ownerUid: 'someone-else', conversationId: 'conversation'),
        throwsStateError);
    authUid = 'someone-else';
    await expectLater(capture(), throwsStateError);
  });

  test('pending ledger and restore journal are refused without recovery',
      () async {
    final ledger = other[HiveBoxNames.ledgerMutations]!;
    await ledger.put('pending', {'phase': 'prepared'});
    await expectLater(capture(), throwsStateError);
    expect(ledger.get('pending'), {'phase': 'prepared'});
    await ledger.clear();
    final outbox = other[HiveBoxNames.syncOutbox]!;
    await outbox.put(FinanceRestoreJournal.key, {'version': 1});
    final before = await disk();
    await expectLater(capture(), throwsStateError);
    expect(await disk(), before);
  });

  test(
      'integer-key authoritative restore marker is refused, not just UUID keys',
      () async {
    final outbox = other[HiveBoxNames.syncOutbox]!;
    await outbox.add({
      'entity': SyncOutboxContract.authoritativeRestoreEntity,
      'uuid': SyncOutboxContract.authoritativeRestoreUuid
    });
    await expectLater(capture(), throwsStateError);
    expect(outbox.length, 1);
  });

  test('legacy zero key or duplicate UUID needs recovery; query never repairs',
      () async {
    await accounts.put(
        0,
        Account(
            uuid: 'account',
            name: 'Duplicate legacy',
            accountType: 'bankSavings',
            currentBalance: 9000));
    final before = await disk();
    await expectLater(capture(), throwsStateError);
    expect(await disk(), before);
    expect(accounts.keys, unorderedEquals([1, 0]));
  });

  test(
      'owner change while waiting for financial lease cannot disclose snapshot',
      () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final busy = guard.runFinancialOwned('owner', () async {
      entered.complete();
      await release.future;
    });
    await entered.future;
    final pending = capture();
    final assertion = expectLater(pending, throwsStateError);
    authUid = 'someone-else';
    release.complete();
    await busy;
    await assertion;
  });

  SaraToolRequest query(String name, Map<String, dynamic> arguments) =>
      SaraToolRequest.fromJson({
        'version': 1,
        'requestId': 'test_read_001',
        'tool': name,
        'arguments': arguments
      });

  Future<SaraToolSession> session({bool Function()? current}) =>
      SaraToolSession.open(
          store: store,
          ownerUid: 'owner',
          conversationId: 'conversation',
          isContextCurrent: current ?? () => true);

  test(
      'live query session returns issued refs with all persisted files unchanged',
      () async {
    final tools = await session();
    final before = await disk();
    final listed =
        await tools.execute(query('list_accounts', {'scope': 'all'}));
    expect(listed.outcome, SaraToolOutcome.success);
    final ref = ((listed.data!['items'] as List).single as Map)['accountRef'];
    final details =
        await tools.execute(query('get_account', {'accountRef': ref}));
    expect(details.outcome, SaraToolOutcome.success);
    expect((details.data!['account'] as Map)['balance'], '2750');
    expect(await disk(), before);
    expect(
        tools.availableTools, isNot(contains(SaraToolName.openAppDestination)));
  });

  test('local edit invalidates issued references before old balance can escape',
      () async {
    final tools = await session();
    final listed =
        await tools.execute(query('list_accounts', {'scope': 'all'}));
    final ref = ((listed.data!['items'] as List).single as Map)['accountRef'];
    accounts.get(1)!.currentBalance = 9900;
    await accounts.put(1, accounts.get(1)!);
    final result =
        await tools.execute(query('get_account', {'accountRef': ref}));
    expect(result.outcome, SaraToolOutcome.stale);
    expect(result.data, isNull);
    expect(accounts.get(1)!.currentBalance, 9900);
  });

  test('cancelled or switched conversation cannot return an old query result',
      () async {
    var selected = true;
    final tools = await session(current: () => selected);
    selected = false;
    final result = await tools.execute(query('list_goals', {'scope': 'all'}));
    expect(result.outcome, SaraToolOutcome.stale);
    expect(result.data, isNull);
    final closed = await session();
    closed.close();
    expect(
        (await closed.execute(query('list_goals', {'scope': 'all'}))).outcome,
        SaraToolOutcome.stale);
  });

  test(
      'pending recovery after session creation is unavailable without a repair',
      () async {
    final tools = await session();
    await other[HiveBoxNames.syncOutbox]!
        .put(FinanceRestoreJournal.key, {'version': 1});
    final before = await disk();
    final result = await tools.execute(query('list_goals', {'scope': 'all'}));
    expect(result.outcome, SaraToolOutcome.unavailable);
    expect(result.data, isNull);
    expect(await disk(), before);
  });

  test('legacy account metadata survives detachment and invalidates revision',
      () async {
    final account = accounts.get(1)!;
    account.lockingPeriod = 12;
    account.maturityDate = DateTime(2027, 10, 21);
    account.schemeCode = 'recorded-code';
    account.averageReturn = 5;
    account.expenseRatio = 0.5;
    account.interestRate = 4;
    account.penalty = 1;
    final before = await capture();
    final copied = before.accounts.single;
    expect(copied.lockingPeriod, 12);
    expect(copied.maturityDate, account.maturityDate);
    expect(copied.schemeCode, 'recorded-code');
    expect(copied.averageReturn, 5);
    expect(copied.expenseRatio, 0.5);
    expect(copied.interestRate, 4);
    expect(copied.penalty, 1);
    account.penalty = 2;
    expect((await capture()).revision, isNot(before.revision));
    expect(before.accounts.single.penalty, 1);
  });

  test('detachment never silently normalizes malformed schedule fields',
      () async {
    final goal = goals.get(1)!;
    goal.recurrenceInterval = 0;
    goal.scheduleVersion = 0;
    goal.goalMode = 'unknown';
    goal.fundingFrequency = 'unknown';
    final snapshot = await capture();
    expect(snapshot.goals.single.recurrenceInterval, 0);
    expect(snapshot.goals.single.scheduleVersion, 0);
    expect(snapshot.goals.single.goalMode, 'unknown');
    expect(snapshot.goals.single.fundingFrequency, 'unknown');
  });

  test('late navigation completion cannot report success after cancellation',
      () async {
    final entered = Completer<void>();
    final completion = Completer<SaraToolResult>();
    final tools = await SaraToolSession.open(
        store: store,
        ownerUid: 'owner',
        conversationId: 'conversation',
        isContextCurrent: () => true,
        navigate: (request, references, snapshot) {
          entered.complete();
          return completion.future;
        });
    final request = query('open_app_destination', {'destination': 'settings'});
    final pending = tools.execute(request);
    await entered.future;
    tools.close();
    completion.complete(SaraToolResult(
        requestId: request.requestId,
        tool: request.tool,
        outcome: SaraToolOutcome.success));
    final result = await pending;
    expect(result.outcome, SaraToolOutcome.stale);
    expect(result.data, isNull);
  });

  test('tool iteration is bounded without changing records', () async {
    final tools = await session();
    final request = query('list_accounts', {'scope': 'active'});
    for (var index = 0; index < SaraToolSession.maxOperations; index++) {
      expect((await tools.execute(request)).outcome, SaraToolOutcome.success);
    }
    final before = await disk();
    expect((await tools.execute(request)).outcome, SaraToolOutcome.unavailable);
    expect((await tools.execute(request)).outcome, SaraToolOutcome.stale);
    expect(await disk(), before);
  });
}
