import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_finance_snapshot.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_navigation.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_read_tools.dart';

SavingsGoal goal(String uuid, {bool deleted = false}) => SavingsGoal(
    uuid: uuid,
    title: 'Same name',
    type: 'custom',
    priority: 'medium',
    targetDate: DateTime(2027),
    targetAmount: 100,
    created_at: DateTime(2026),
    updated_at: DateTime(2026),
    deletedAt: deleted ? DateTime(2026) : null);

SaraFinanceSnapshot snapshot({
  String owner = 'owner',
  String conversation = 'conversation',
  int epoch = 1,
  List<SavingsGoal>? goals,
  List<Account>? accounts,
}) =>
    SaraFinanceSnapshot.fromRecords(
        ownerUid: owner,
        conversationId: conversation,
        sessionEpoch: epoch,
        asOf: DateTime(2026),
        goals: goals ?? [goal('goal-one'), goal('goal-two')],
        accounts: accounts ??
            [
              Account(
                  uuid: 'account-one',
                  name: 'Account',
                  accountType: 'bankSavings',
                  currentBalance: 100,
                  created_at: DateTime(2026),
                  updated_at: DateTime(2026))
                ..id = 78
            ],
        transactions: [],
        occurrences: [],
        preferences: {});

SaraToolRequest request(SaraAppDestination destination,
        {String? goalRef, String? accountRef}) =>
    SaraToolRequest(
        requestId: 'navigation_test_01',
        tool: SaraToolName.openAppDestination,
        arguments: {
          'destination': destination.name,
          if (goalRef != null) 'goalRef': goalRef,
          if (accountRef != null) 'accountRef': accountRef
        });

List<dynamic> list(SaraReadTools reader, SaraToolName tool) => reader
    .dispatch(SaraToolRequest(
        requestId: 'reference_list_01',
        tool: tool,
        arguments: {'scope': 'all'}))
    .data!['items'] as List<dynamic>;

void main() {
  test(
      'saved item opens exact UUID with current local ID and fences deferred build',
      () {
    var current = true;
    SaraNavigationTarget? target;
    final fresh = snapshot();
    expect(
        SaraNavigation.openSavedItem(
            snapshot: fresh,
            kind: 'account',
            uuid: 'account-one',
            isCurrent: () => current,
            openDestination: (value) {
              target = value;
              return true;
            }),
        true);
    expect(target!.account!.id, 78);
    expect(target!.destination, SaraAppDestination.accountDetails);
    current = false;
    var built = false;
    target!.buildPage(() {
      built = true;
      return const SizedBox();
    });
    expect(built, false);
    expect(
        SaraNavigation.openSavedItem(
            snapshot: fresh,
            kind: 'goal',
            uuid: 'goal-one',
            isCurrent: () => current),
        false);
  });

  test('saved item rejects missing, deleted, duplicate or wrong-kind entities',
      () {
    var opened = 0;
    bool open(SaraNavigationTarget target) {
      opened++;
      return true;
    }

    for (final records in [
      <SavingsGoal>[],
      [goal('goal-one', deleted: true)],
      [goal('goal-one'), goal('goal-one')]
    ]) {
      expect(
          SaraNavigation.openSavedItem(
              snapshot: snapshot(goals: records),
              kind: 'goal',
              uuid: 'goal-one',
              isCurrent: () => true,
              openDestination: open),
          false);
    }
    expect(
        SaraNavigation.openSavedItem(
            snapshot: snapshot(),
            kind: 'account',
            uuid: 'goal-one',
            isCurrent: () => true,
            openDestination: open),
        false);
    expect(opened, 0);
    expect(
        SaraNavigation.openSavedItem(
            snapshot: snapshot(),
            kind: 'goal',
            uuid: 'goal-two',
            isCurrent: () => true,
            openDestination: open),
        true);
    expect(opened, 1); // Duplicate display names never choose the first record.
  });
  test('plain goals navigation refuses stale scope or a missing navigator', () {
    expect(SaraNavigation.openGoals(isCurrent: () => false), isFalse);
    expect(SaraNavigation.openGoals(isCurrent: () => true), isFalse);
  });

  testWidgets('plain goals navigation rechecks scope before building its page',
      (tester) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(
        GetMaterialApp(home: const Scaffold(body: Text('Chat fixture'))));
    await tester.pumpAndSettle();
    var current = true;
    expect(SaraNavigation.openGoals(isCurrent: () => current), isTrue);
    current = false;
    await tester.pumpAndSettle();
    expect(find.text('Page unavailable'), findsOneWidget);
    expect(find.text('Goals'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Chat fixture'), findsOneWidget);
  });

  testWidgets(
      'actual Get push accepts billing once and refuses suppressed duplicate',
      (tester) async {
    addTearDown(Get.reset);
    await tester.pumpWidget(GetMaterialApp(
      initialRoute: '/sara',
      getPages: [
        GetPage(
            name: '/sara',
            page: () => const Scaffold(body: Text('Chat fixture'))),
        GetPage(
            name: '/billing',
            page: () => const Scaffold(body: Text('Billing fixture'))),
      ],
    ));
    await tester.pumpAndSettle();
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        refreshSnapshot: () async => source,
        isCurrent: (_) => true,
        openDestination: (target) => SaraNavigation.pushPage(
            target, () => const Scaffold(body: Text('Billing fixture'))));
    // A push result is accepted immediately; waiting for pop would hang here.
    expect(
        (await nav
                .open(request(SaraAppDestination.billing))
                .timeout(const Duration(seconds: 2)))
            .outcome,
        SaraToolOutcome.success);
    await tester.pumpAndSettle();
    expect(Get.currentRoute, '/billing');
    expect(find.text('Billing fixture'), findsOneWidget);
    expect((await nav.open(request(SaraAppDestination.billing))).outcome,
        SaraToolOutcome.unavailable);
    await tester.pumpAndSettle();
    expect(find.text('Billing fixture'), findsOneWidget);
    Get.back<void>();
    await tester.pumpAndSettle();
    expect(Get.currentRoute, '/sara');
    expect(find.text('Chat fixture'), findsOneWidget);
  });

  for (final destination in [
    SaraAppDestination.goals,
    SaraAppDestination.goalDetails,
    SaraAppDestination.goalActivity,
    SaraAppDestination.accountDetails,
    SaraAppDestination.billing
  ]) {
    for (final changedScope in ['owner', 'epoch', 'conversation']) {
      testWidgets(
          'deferred ${destination.name}/$changedScope never constructs old-owner payload',
          (tester) async {
        addTearDown(Get.reset);
        await tester.pumpWidget(
            GetMaterialApp(home: const Scaffold(body: Text('Chat fixture'))));
        await tester.pumpAndSettle();
        final source = snapshot();
        var owner = source.ownerUid;
        var epoch = source.sessionEpoch;
        var conversation = source.conversationId;
        bool current(SaraFinanceSnapshot bound) =>
            bound.ownerUid == owner &&
            bound.sessionEpoch == epoch &&
            bound.conversationId == conversation;
        final reader = SaraReadTools.forSnapshot(source, isCurrent: current);
        final goalRef =
            list(reader, SaraToolName.listGoals).first['goalRef'] as String;
        final accountRef = list(reader, SaraToolName.listAccounts)
            .first['accountRef'] as String;
        var constructed = 0;
        var payloadReads = 0;
        final nav = SaraNavigation(
            snapshot: source,
            readTools: reader,
            refreshSnapshot: () async => source,
            isCurrent: current,
            openDestination: (target) => SaraNavigation.pushPage(target, () {
                  payloadReads++;
                  final label =
                      target.goal?.title ?? target.account?.name ?? 'Goals';
                  constructed++;
                  return Scaffold(body: Text('Original owner: $label'));
                }));
        final isGoal = destination == SaraAppDestination.goalDetails ||
            destination == SaraAppDestination.goalActivity;
        expect(
            (await nav.open(request(destination,
                    goalRef: isGoal ? goalRef : null,
                    accountRef: destination == SaraAppDestination.accountDetails
                        ? accountRef
                        : null)))
                .outcome,
            SaraToolOutcome
                .success); // The push was accepted, not yet rendered.
        expect(constructed, 0);
        switch (changedScope) {
          case 'owner':
            owner = 'new-owner';
          case 'epoch':
            epoch++;
          case 'conversation':
            conversation = 'new-conversation';
        }
        await tester.pumpAndSettle();
        expect(constructed, 0);
        expect(payloadReads, 0);
        expect(find.text('Page unavailable'), findsOneWidget);
        expect(find.textContaining('Original owner:'), findsNothing);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('Chat fixture'), findsOneWidget);
      });
    }
  }

  test('reader from another conversation cannot be paired with navigation',
      () async {
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(snapshot(conversation: 'other'),
        isCurrent: (_) => true);
    var touched = false;
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => true,
        refreshSnapshot: () async {
          touched = true;
          return source;
        },
        openDestination: (_) {
          touched = true;
          return true;
        });
    expect((await nav.open(request(SaraAppDestination.settings))).outcome,
        SaraToolOutcome.stale);
    expect(touched, false);
  });

  test('unavailable owner validation fails closed before refresh', () async {
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    var touched = false;
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => throw StateError('owner unavailable'),
        refreshSnapshot: () async {
          touched = true;
          return source;
        },
        openDestination: (_) {
          touched = true;
          return true;
        });
    expect((await nav.open(request(SaraAppDestination.settings))).outcome,
        SaraToolOutcome.stale);
    expect(touched, false);
  });

  test('home channel unregisters without clearing a newer Home owner', () {
    final channel = SaraHomeNavigation();
    final calls = <SaraHomeDestination>[];
    expect(channel.open(SaraHomeDestination.settings), false);
    final old = channel.register((tab) {
      calls.add(tab);
      return true;
    });
    final current = channel.register((tab) {
      calls.add(tab);
      return true;
    });
    old();
    expect(channel.open(SaraHomeDestination.accounts), true);
    expect(calls, [SaraHomeDestination.accounts]);
    current();
    expect(channel.open(SaraHomeDestination.dashboard), false);
  });

  test('home channel preserves unavailable route result', () {
    final channel = SaraHomeNavigation();
    final release = channel.register((_) => false);
    expect(channel.open(SaraHomeDestination.settings), false);
    release();
  });

  for (final destination in SaraAppDestination.values) {
    test('typed ${destination.name} uses issued reference and fresh scope',
        () async {
      final source = snapshot();
      final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
      final goalReference =
          list(reader, SaraToolName.listGoals)[1]['goalRef'] as String;
      final accountReference =
          list(reader, SaraToolName.listAccounts)[0]['accountRef'] as String;
      final opened = <SaraNavigationTarget>[];
      var refreshes = 0;
      final nav = SaraNavigation(
          snapshot: source,
          readTools: reader,
          isCurrent: (_) => true,
          refreshSnapshot: () async {
            refreshes++;
            return snapshot();
          },
          openDestination: (target) {
            opened.add(target);
            return true;
          });
      final isGoal = destination == SaraAppDestination.goalDetails ||
          destination == SaraAppDestination.goalActivity;
      final result = await nav.open(request(destination,
          goalRef: isGoal ? goalReference : null,
          accountRef: destination == SaraAppDestination.accountDetails
              ? accountReference
              : null));
      expect(result.outcome, SaraToolOutcome.success);
      expect(result.data, {
        'destination': destination.name,
        'navigationStatus': 'accepted',
        'mayMaterializeOccurrences':
            destination == SaraAppDestination.goalDetails,
      });
      expect(refreshes, 1);
      expect(opened.single.destination, destination);
      expect(opened.single.goal?.uuid, isGoal ? 'goal-two' : null);
      expect(opened.single.account?.id,
          destination == SaraAppDestination.accountDetails ? 78 : null);
      expect(opened.single.mayMaterializeOccurrences,
          destination == SaraAppDestination.goalDetails);
    });
  }

  test('raw UUID and references issued by another reader cannot open entities',
      () async {
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final other = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final foreign = list(other, SaraToolName.listGoals)[0]['goalRef'] as String;
    var writes = 0;
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => true,
        refreshSnapshot: () async {
          writes++;
          return source;
        },
        openDestination: (_) {
          writes++;
          return true;
        });
    for (final reference in ['goal-one', foreign]) {
      expect(
          (await nav.open(
                  request(SaraAppDestination.goalDetails, goalRef: reference)))
              .outcome,
          SaraToolOutcome.needsInput);
    }
    expect(writes, 0);
  });

  test('account reference cannot be used to open a goal', () async {
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final ref =
        list(reader, SaraToolName.listAccounts)[0]['accountRef'] as String;
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => true,
        refreshSnapshot: () async => source,
        openDestination: (_) => throw StateError('must not navigate'));
    expect(
        (await nav.open(request(SaraAppDestination.goalDetails, goalRef: ref)))
            .outcome,
        SaraToolOutcome.needsInput);
  });

  for (final replacement in [
    snapshot(owner: 'other'),
    snapshot(conversation: 'other'),
    snapshot(epoch: 2),
    snapshot(goals: [goal('changed')])
  ]) {
    test(
        'fresh owner/conversation/epoch/revision mismatch refuses navigation ${replacement.ownerUid}/${replacement.conversationId}/${replacement.sessionEpoch}/${replacement.revision}',
        () async {
      final source = snapshot();
      final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
      var opened = false;
      final nav = SaraNavigation(
          snapshot: source,
          readTools: reader,
          isCurrent: (_) => true,
          refreshSnapshot: () async => replacement,
          openDestination: (_) {
            opened = true;
            return true;
          });
      expect((await nav.open(request(SaraAppDestination.settings))).outcome,
          SaraToolOutcome.stale);
      expect(opened, false);
    });
  }

  test('owner switch or New Chat while refresh waits cannot open old selection',
      () async {
    final source = snapshot();
    var current = true;
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => current);
    final ref = list(reader, SaraToolName.listGoals)[0]['goalRef'] as String;
    final held = Completer<SaraFinanceSnapshot>();
    var opened = false;
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => current,
        refreshSnapshot: () => held.future,
        openDestination: (_) {
          opened = true;
          return true;
        });
    final pending =
        nav.open(request(SaraAppDestination.goalActivity, goalRef: ref));
    current = false;
    held.complete(source);
    expect((await pending).outcome, SaraToolOutcome.stale);
    expect(opened, false);
  });

  test('duplicate UUID and deleted entity never open', () async {
    for (final goals in [
      [goal('same'), goal('same')],
      [goal('deleted', deleted: true)]
    ]) {
      final source = snapshot(goals: goals);
      final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
      final entries = list(reader, SaraToolName.listGoals);
      if (entries.isEmpty) {
        expect(reader.resolveReference('deleted', kind: 'goal'), null);
        continue;
      }
      final nav = SaraNavigation(
          snapshot: source,
          readTools: reader,
          isCurrent: (_) => true,
          refreshSnapshot: () async => source,
          openDestination: (_) => throw StateError('must not navigate'));
      expect(
          (await nav.open(request(SaraAppDestination.goalDetails,
                  goalRef: entries.first['goalRef'] as String)))
              .outcome,
          SaraToolOutcome.unavailable);
    }
  });

  test('unavailable route and refresh failure are not reported opened',
      () async {
    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final nav = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => true,
        refreshSnapshot: () async => source,
        openDestination: (_) => false);
    expect((await nav.open(request(SaraAppDestination.settings))).outcome,
        SaraToolOutcome.unavailable);
    final failing = SaraNavigation(
        snapshot: source,
        readTools: reader,
        isCurrent: (_) => true,
        refreshSnapshot: () async => throw StateError('offline'),
        openDestination: (_) => throw StateError('must not navigate'));
    expect((await failing.open(request(SaraAppDestination.goals))).outcome,
        SaraToolOutcome.failed);
  });

  test('plan and settings home destinations dispatch to registered Home shell',
      () async {
    final visited = <SaraHomeDestination>[];
    final release = SaraHomeNavigation.instance.register((destination) {
      visited.add(destination);
      return true;
    });
    addTearDown(release);

    final source = snapshot();
    final reader = SaraReadTools.forSnapshot(source, isCurrent: (_) => true);
    final nav = SaraNavigation(
      snapshot: source,
      readTools: reader,
      isCurrent: (_) => true,
      refreshSnapshot: () async => source,
    );

    expect(
      SaraHomeNavigation.instance.open(SaraHomeDestination.plan),
      isTrue,
    );
    expect(
      (await nav.open(request(SaraAppDestination.settings))).outcome,
      SaraToolOutcome.success,
    );
    expect(visited, [SaraHomeDestination.plan, SaraHomeDestination.settings]);
  });
}
