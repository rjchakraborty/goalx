import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/services/account_deletion_request.dart';
import 'package:goal_x/services/account_deletion_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/screens/account_deletion_recovery_screen.dart';
import 'package:goal_x/utils/app_theme.dart';

// Real file/reopen tests of local owner transitions. Resolver callbacks supply
// component outcomes; these tests do not claim Firebase/HTTP/queue acceptance.
void main() {
  recoveryGateWidgetTests();
  late Directory directory;
  late Box<Map> state;
  late Box<Map> archive;
  late Map<String, Box<Map>> boxes;
  late FinanceOwnerStore store;
  String? authUid;
  const names = [
    HiveBoxNames.savingsGoals,
    HiveBoxNames.accounts,
    HiveBoxNames.transactions,
    HiveBoxNames.userProfiles,
    HiveBoxNames.conversations,
    HiveBoxNames.ledgerMutations,
    HiveBoxNames.syncOutbox,
    HiveBoxNames.accountBalanceEvents,
    HiveBoxNames.goalOccurrences,
    HiveBoxNames.reviewedActionReceipts
  ];
  FinanceOwnerGuard guard() =>
      FinanceOwnerGuard.forTesting(store: store, currentAuthUid: () => authUid);

  Future<void> open() async {
    Hive.init(directory.path);
    state = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
    archive = await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
    boxes = {for (final name in names) name: await Hive.openBox<Map>(name)};
    store = FinanceOwnerStore(stateBox: state, archiveBox: archive, dataBoxes: [
      for (final e in boxes.entries)
        FinanceOwnerDataBox.fromBox(e.key, e.value),
    ]);
  }

  Future<void> reopen() async {
    await Hive.close();
    await open();
  }

  Map<dynamic, dynamic> accounts() => boxes[HiveBoxNames.accounts]!.toMap();
  Future<void> seed(String uid) => boxes[HiveBoxNames.accounts]!.put(7, {
        'ownerUid': uid,
        'name': 'Exact local account',
        'amount': 1.23,
        'note': 'Keep every field',
        'schemaVersion': 3,
        'nested': {
          'unchanged': [1, true, null]
        },
        'createdAt': DateTime.utc(2026),
      });
  Future<AccountDeletionRequest> prepare(FinanceOwnerGuard owner) async {
    await owner.beginTransition();
    return owner.prepareDeletionRequest('owner-a');
  }

  Future<void> signOut(String expected) async {
    if (authUid == expected) authUid = null;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goalx-deletion-intent-');
    authUid = 'owner-a';
    await open();
    await guard().initializeWithResolvedAuth(authUid);
    await seed('owner-a');
  });
  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
      'proof roundtrip is bounded, unique and omitted from diagnostics/wire metadata',
      () {
    final a = AccountDeletionRequest.create('owner-a', 'a' * 32);
    final b = AccountDeletionRequest.create('owner-a', 'a' * 32);
    expect(a.requestId, isNot(b.requestId));
    expect(a.recoverySecret, isNot(b.recoverySecret));
    expect(a.recoverySecret, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(AccountDeletionRequest.fromMap(a.toMap()).matches(a), isTrue);
    expect(a.toString(), isNot(contains(a.recoverySecret)));
    expect(a.toString(), isNot(contains(a.uid)));
    expect(a.parameters().keys.toSet(),
        {'expectedUid', 'requestId', 'recoverySecret'});
    expect(a.parameters(), isNot(contains('sourceSnapshotId')));
  });
  test(
      'malformed persisted proof never becomes acceptance or exposes raw fields',
      () {
    final valid = AccountDeletionRequest.create('owner-a', 'a' * 32).toMap();
    for (final value in [
      {...valid, 'version': 1.0},
      {...valid, 'version': 2},
      {...valid}..remove('recoverySecret'),
      {...valid, 'unexpected': true},
      {...valid, 'uid': 'users/other'},
      {...valid, 'requestId': 'bad'},
      {...valid, 'recoverySecret': 'a' * 63},
      {...valid, 'sourceSnapshotId': 'bad'},
    ]) {
      expect(() => AccountDeletionRequest.fromMap(value),
          throwsA(isA<AccountDeletionUncertain>()));
    }
  });
  test(
      'wire validators reject missing, unconfirmed, overbroad and forged success',
      () {
    expect(AccountDeletionService.parseStatus({'state': 'accepted'}),
        AccountDeletionResolution.accepted);
    expect(AccountDeletionService.parseStatus({'state': 'cancelled'}),
        AccountDeletionResolution.cancelled);
    expect(AccountDeletionService.parseStatus({'state': 'unconfirmed'}),
        AccountDeletionResolution.unconfirmed);
    expect(
        AccountDeletionService.parseSubmission(
            {'accepted': true, 'completionTargetHours': 24}),
        AccountDeletionResolution.accepted);
    expect(
        AccountDeletionService.parseSubmission(
            {'accepted': false, 'state': 'cancelled'}),
        AccountDeletionResolution.cancelled);
    for (final bad in [
      null,
      [],
      {},
      {'accepted': true},
      {'state': 'accepted', 'uid': 'other'},
      {'state': 'unknown'}
    ]) {
      expect(() => AccountDeletionService.parseStatus(bad),
          throwsA(isA<AccountDeletionUncertain>()));
    }
    for (final bad in [
      null,
      {},
      {'accepted': true},
      {'accepted': true, 'completionTargetHours': 1},
      {'accepted': false, 'state': 'unconfirmed'},
      {'accepted': true, 'completionTargetHours': 24, 'extra': true}
    ]) {
      expect(() => AccountDeletionService.parseSubmission(bad),
          throwsA(isA<AccountDeletionUncertain>()));
    }
  });
  test(
      'durable preparation keeps one proof and fences cached owner before dispatch',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final before = accounts();
    final request = await prepare(owner);
    expect((await owner.prepareDeletionRequest('owner-a')).matches(request),
        isTrue);
    expect(owner.isActiveFor('owner-a'), isFalse);
    expect(owner.isTransitioning, isTrue);
    expect(() => owner.assertActive(), throwsStateError);
    await expectLater(owner.reconcileAfterAuth(authUid),
        throwsA(isA<AccountDeletionUncertain>()));
    expect(accounts(), before);
    await reopen();
    expect(
        AccountDeletionRequest.fromMap(state.get('deletionRequest')!)
            .matches(request),
        isTrue);
  });
  test('restart without a resolver cannot republish the cached same owner',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final before = accounts();
    final request = await prepare(owner);
    await reopen();
    final restored = guard();
    await expectLater(restored.initializeWithResolvedAuth(authUid),
        throwsA(isA<AccountDeletionUncertain>()));
    expect(restored.isActiveFor('owner-a'), isFalse);
    expect(restored.pendingDeletionRequest!.matches(request), isTrue);
    expect(accounts(), before);
  });
  for (final outcome in ['unconfirmed', 'network error']) {
    test('$outcome preserves exact records and proof across another reopen',
        () async {
      final owner = guard();
      await owner.initializeWithResolvedAuth(authUid);
      final before = accounts();
      final request = await prepare(owner);
      await reopen();
      final restored = guard();
      var calls = 0;
      await expectLater(
          restored.initializeWithResolvedAuth(authUid,
              resolveDeletionRequest: (r) async {
            calls++;
            expect(r.matches(request), isTrue);
            if (outcome == 'network error') {
              throw const AccountDeletionUncertain();
            }
            return AccountDeletionResolution.unconfirmed;
          }),
          throwsA(isA<AccountDeletionUncertain>()));
      expect(calls, 1);
      expect(restored.isActiveFor('owner-a'), isFalse);
      await reopen();
      expect(accounts(), before);
      expect(
          AccountDeletionRequest.fromMap(state.get('deletionRequest')!)
              .matches(request),
          isTrue);
    });
  }
  test(
      'accepted recovery after Auth erasure purges only the selected owner without another dispatch',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final request = await prepare(owner);
    await reopen();
    authUid = null;
    final restored = guard();
    var recoveries = 0;
    var signOuts = 0;
    await restored.initializeWithResolvedAuth(null,
        resolveDeletionRequest: (r) async {
      recoveries++;
      expect(r.matches(request), isTrue);
      expect(restored.activeOwnerUid, isNull);
      return AccountDeletionResolution.accepted;
    }, signOutAcceptedOwner: (_) async {
      signOuts++;
    });
    expect(recoveries, 1);
    expect(signOuts, 0);
    expect(boxes.values.every((b) => b.isEmpty), isTrue);
    expect(archive.isEmpty, isTrue);
    expect(state.containsKey('deletionRequest'), isFalse);
    expect(state.containsKey('acceptedDeletion'), isFalse);
    expect(restored.deletionBlockedFor('owner-a'), isTrue);
    await reopen();
    await guard().initializeWithResolvedAuth(null,
        resolveDeletionRequest: (_) async =>
            throw StateError('No second network recovery'));
    expect(boxes.values.every((b) => b.isEmpty), isTrue);
  });
  test(
      'confirmed cancellation preserves all records and retry reopens without redispatch',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final before = accounts();
    await prepare(owner);
    await reopen();
    final restored = guard();
    var calls = 0;
    await expectLater(
        restored.initializeWithResolvedAuth(authUid,
            resolveDeletionRequest: (_) async {
          calls++;
          return AccountDeletionResolution.cancelled;
        }),
        throwsA(isA<AccountDeletionCancelled>()));
    expect(calls, 1);
    expect(accounts(), before);
    expect(state.containsKey('deletionRequest'), isFalse);
    expect(restored.deletionBlockedFor('owner-a'), isFalse);
    await restored.initializeWithResolvedAuth(authUid,
        resolveDeletionRequest: (_) async =>
            throw StateError('No second recovery'));
    expect(restored.isActiveFor('owner-a'), isTrue);
    expect(accounts(), before);
  });
  test(
      'acceptance already flushed before proof removal needs no server recovery',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final request = await prepare(owner);
    await owner.markDeletionAccepted('owner-a');
    // Recreate the durable boundary of a failed proof-removal flush.
    await state.put('deletionRequest', request.toMap());
    await state.flush();
    await reopen();
    final restored = guard();
    await restored.initializeWithResolvedAuth(authUid,
        signOutAcceptedOwner: signOut,
        resolveDeletionRequest: (_) async =>
            throw StateError('Accepted receipt must recover locally'));
    expect(authUid, isNull);
    expect(boxes.values.every((b) => b.isEmpty), isTrue);
    expect(restored.hasPendingDeletionRequest, isFalse);
  });
  test('wrong local cancellation proof cannot release the fence', () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final request = await prepare(owner);
    final wrong =
        AccountDeletionRequest.create('owner-b', request.sourceSnapshotId);
    await expectLater(owner.cancelDeletionRequest(wrong),
        throwsA(isA<AccountDeletionUncertain>()));
    expect(owner.pendingDeletionRequest!.matches(request), isTrue);
    expect(owner.isActiveFor('owner-a'), isFalse);
  });
  test('a real state-box write failure fences memory and prevents dispatch',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final before = accounts();
    await owner.beginTransition();
    await state.close();
    var dispatches = 0;
    Future<void> prepareBeforeDispatch() async {
      await owner.prepareDeletionRequest('owner-a');
      dispatches++;
    }

    await expectLater(prepareBeforeDispatch(), throwsA(isA<HiveError>()));
    expect(dispatches, 0);
    expect(owner.hasPendingDeletionRequest, isTrue);
    expect(owner.isActiveFor('owner-a'), isFalse);
    expect(accounts(), before);
    await reopen();
    // Nothing was dispatched and no proof reached disk; ordinary archived Auth
    // reconciliation preserves the owner on the next process start.
    final restored = guard();
    await restored.initializeWithResolvedAuth(authUid);
    expect(restored.isActiveFor('owner-a'), isTrue);
    expect(accounts(), before);
  });
  test('corrupt or mismatched disk intent blocks publication before recovery',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    final before = accounts();
    final request = await prepare(owner);
    await state.put('deletionRequest', {...request.toMap(), 'uid': 'owner-b'});
    await state.flush();
    await reopen();
    final restored = guard();
    var calls = 0;
    await expectLater(
        restored.initializeWithResolvedAuth(authUid,
            resolveDeletionRequest: (_) async {
          calls++;
          return AccountDeletionResolution.accepted;
        }),
        throwsA(isA<AccountDeletionUncertain>()));
    expect(calls, 0);
    expect(restored.isActiveFor('owner-a'), isFalse);
    expect(restored.isActiveFor('owner-b'), isFalse);
    expect(accounts(), before);
  });
  test('accepted owner A recovery preserves owner B records and Auth',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    await owner.beginTransition();
    authUid = 'owner-b';
    await owner.reconcileAfterAuth(authUid);
    await seed('owner-b');
    final b = accounts();
    await owner.beginTransition();
    authUid = 'owner-a';
    await owner.reconcileAfterAuth(authUid);
    final request = await prepare(owner);
    await reopen();
    authUid = 'owner-b';
    final restored = guard();
    var signOuts = 0;
    await restored.initializeWithResolvedAuth(authUid,
        resolveDeletionRequest: (r) async {
      expect(r.matches(request), isTrue);
      return AccountDeletionResolution.accepted;
    }, signOutAcceptedOwner: (_) async {
      signOuts++;
    });
    expect(signOuts, 0);
    expect(authUid, 'owner-b');
    expect(accounts(), b);
    expect(restored.isActiveFor('owner-b'), isTrue);
    expect(restored.deletionBlockedFor('owner-a'), isTrue);
  });
  test('concurrent startup joins one recovery while the old owner stays fenced',
      () async {
    final owner = guard();
    await owner.initializeWithResolvedAuth(authUid);
    await prepare(owner);
    await reopen();
    final restored = guard();
    final ready = Completer<void>();
    final result = Completer<AccountDeletionResolution>();
    var calls = 0;
    Future<AccountDeletionResolution> resolve(AccountDeletionRequest _) {
      calls++;
      ready.complete();
      return result.future;
    }

    final first = restored.initializeWithResolvedAuth(authUid,
        resolveDeletionRequest: resolve, signOutAcceptedOwner: signOut);
    final second = restored.initializeWithResolvedAuth(authUid,
        resolveDeletionRequest: resolve, signOutAcceptedOwner: signOut);
    await ready.future;
    expect(calls, 1);
    expect(restored.isActiveFor('owner-a'), isFalse);
    result.complete(AccountDeletionResolution.accepted);
    await Future.wait([first, second]);
    expect(authUid, isNull);
    expect(boxes.values.every((b) => b.isEmpty), isTrue);
  });
}

void recoveryGateWidgetTests() {
  testWidgets(
      'privacy gate hides records and semantics without disposing Navigator',
      (tester) async {
    final state = ValueNotifier<AccountDeletionResolution?>(null);
    final busy = ValueNotifier(false);
    addTearDown(state.dispose);
    addTearDown(busy.dispose);
    final semantics = tester.ensureSemantics();
    final privateFocus = FocusNode();
    addTearDown(privateFocus.dispose);
    try {
      final key = GlobalKey<NavigatorState>();
      final navigator = Navigator(
          key: key,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                      body: Column(children: [
                    const Text('Private balance 1.23'),
                    TextField(focusNode: privateFocus),
                  ]))));
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme(),
          home: ValueListenableBuilder<AccountDeletionResolution?>(
              valueListenable: state,
              builder: (context, value, _) => ValueListenableBuilder<bool>(
                  valueListenable: busy,
                  builder: (context, active, _) => AccountDeletionRecoveryGate(
                      state: value,
                      busy: active,
                      onRetry: () async {},
                      child: navigator)))));
      await tester.pumpAndSettle();
      final originalNavigator = key.currentState;
      expect(find.text('Private balance 1.23'), findsOneWidget);
      privateFocus.requestFocus();
      await tester.pump();
      expect(privateFocus.hasFocus, isTrue);
      state.value = AccountDeletionResolution.unconfirmed;
      await tester.pumpAndSettle();
      privateFocus.requestFocus();
      await tester.pump();
      expect(privateFocus.canRequestFocus, isFalse);
      expect(privateFocus.hasFocus, isFalse);
      expect(find.text('Private balance 1.23'), findsNothing);
      expect(find.bySemanticsLabel('Private balance 1.23'), findsNothing);
      expect(find.text('Private balance 1.23', skipOffstage: false),
          findsOneWidget);
      expect(identical(key.currentState, originalNavigator), isTrue);
      key.currentState!.push(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Another private route'))));
      await tester.pumpAndSettle();
      expect(find.text('Another private route'), findsNothing);
      state.value = AccountDeletionResolution.accepted;
      await tester.pumpAndSettle();
      expect(find.text('Finish account cleanup'), findsOneWidget);
      busy.value = true;
      state.value = null;
      await tester.pump();
      expect(find.text('Another private route'), findsNothing);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      busy.value = false;
      await tester.pumpAndSettle();
      expect(find.text('Another private route'), findsOneWidget);
      expect(identical(key.currentState, originalNavigator), isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
        'recovery action is single-flight and readable at 2x text: $brightness',
        (tester) async {
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var calls = 0;
      final done = Completer<void>();
      await tester.pumpWidget(MaterialApp(
          theme: brightness == Brightness.light
              ? AppTheme.lightTheme()
              : AppTheme.darkTheme(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: child!),
          home: AccountDeletionRecoveryScreen(
              accepted: false,
              busy: false,
              onRetry: () {
                calls++;
                return done.future;
              })));
      await tester.pumpAndSettle();
      expect(find.text('Check status'), findsOneWidget);
      await tester.tap(find.text('Check status'));
      await tester.pump();
      expect(calls, 1);
      expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull);
      done.complete();
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Check status'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
