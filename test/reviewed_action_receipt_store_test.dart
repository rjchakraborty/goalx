import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

void main() {
  late Directory directory;
  late Box<Map> receipts;
  late FinanceOwnerGuard guard;
  late ReviewedActionReceiptStore store;
  String? currentUid;
  const origin = ReviewedActionOrigin(
    ownerUid: 'owner-a',
    conversationId: 'conversation-a',
    messageStorageId: 'message-a',
  );
  const action = ChatbotAction(
    type: ChatbotActionType.createAccount,
    payload: {'name': 'Savings', 'balance': 1234.567},
  );

  Future<void> open() async {
    Hive.init(directory.path);
    receipts = await Hive.openBox<Map>('receipts');
    guard = FinanceOwnerGuard.forTesting(
      currentAuthUid: () => currentUid,
      store: FinanceOwnerStore(
        stateBox: await Hive.openBox<Map>('owner-state'),
        archiveBox: await Hive.openBox<Map>('owner-archive'),
        dataBoxes: [FinanceOwnerDataBox.fromBox('receipts', receipts)],
      ),
    );
    await guard.initializeWithResolvedAuth(currentUid);
    store = ReviewedActionReceiptStore(box: receipts, ownerGuard: guard);
  }

  Future<ReviewedActionReceipt> prepare([int index = 0]) => store.prepare(
        origin: origin,
        rawActionIndex: index,
        action: action,
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('goalx-action-receipts-');
    currentUid = 'owner-a';
    await open();
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> commitReceipt(int index) async {
    final receipt = await prepare(index);
    await store.recordOutcome(
      origin: origin,
      rawActionIndex: index,
      payloadHash: receipt.payloadHash,
      state: ReviewedActionState.committed,
    );
  }

  test('view targets survive receipt reopen and retain exact original indices',
      () async {
    await commitReceipt(5);
    const entries = [IndexedChatbotAction(rawActionIndex: 5, action: action)];
    final before = Map.of(receipts.toMap());
    final targets = await store.committedViewTargets(origin, entries);
    expect(targets.single['uuid'], (await store.read(origin, 5))!.targetUuid);
    expect(targets.single['rawActionIndex'], 5);
    await Hive.close();
    await open();
    expect(await store.committedViewTargets(origin, entries), targets);
    expect(receipts.toMap(), before); // Viewing cannot apply or acknowledge.
    expect(
        ReviewedActionReceiptStore.validatedViewTargets(
            origin, entries, targets),
        [
          {'kind': 'account', 'uuid': targets.single['uuid']}
        ]);
    // Older cloud creation markers recover the same origin-derived UUID.
    expect(
        ReviewedActionReceiptStore.validatedViewTargets(origin, entries, null),
        [
          {'kind': 'account', 'uuid': targets.single['uuid']}
        ]);
    final other = ReviewedActionOrigin(
        ownerUid: 'other',
        conversationId: origin.conversationId,
        messageStorageId: origin.messageStorageId);
    expect(
        ReviewedActionReceiptStore.validatedViewTargets(other, entries, null),
        isNot(ReviewedActionReceiptStore.validatedViewTargets(
            origin, entries, null)));
  });

  test('view refuses uncommitted, invalidated, changed and foreign receipts',
      () async {
    const entries = [IndexedChatbotAction(rawActionIndex: 0, action: action)];
    await prepare();
    await expectLater(
        store.committedViewTargets(origin, entries), throwsStateError);
    await commitReceipt(0);
    const changed =
        ChatbotAction(type: ChatbotActionType.createGoal, payload: {});
    await expectLater(
        store.committedViewTargets(origin,
            const [IndexedChatbotAction(rawActionIndex: 0, action: changed)]),
        throwsStateError);
    currentUid = 'owner-b';
    await expectLater(
        store.committedViewTargets(origin, entries), throwsStateError);
    currentUid = 'owner-a';
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: ReviewedActionReceiptStore.hashAction(action),
        state: ReviewedActionState.invalidated);
    await expectLater(
        store.committedViewTargets(origin, entries), throwsStateError);
  });

  test(
      'restored updates require matching target metadata and deduplicate entities',
      () {
    const update = ChatbotAction(
        type: ChatbotActionType.updateGoal,
        payload: {'goalRef': 'opaque-reference'});
    const entries = [IndexedChatbotAction(rawActionIndex: 3, action: update)];
    final target = {
      'rawActionIndex': 3,
      'kind': 'goal',
      'uuid': 'saved-goal',
      'actionHash': ReviewedActionReceiptStore.hashAction(update)
    };
    expect(
        ReviewedActionReceiptStore.validatedViewTargets(
            origin, entries, [target]),
        [
          {'kind': 'goal', 'uuid': 'saved-goal'}
        ]);
    for (final invalid in [
      null,
      [
        {...target, 'actionHash': 'changed'}
      ],
      [
        {...target, 'kind': 'account'}
      ],
      [
        {...target, 'uuid': 'other/path'}
      ],
      [target, target]
    ]) {
      expect(
          ReviewedActionReceiptStore.validatedViewTargets(
              origin, entries, invalid),
          isEmpty);
    }
    expect(
        ReviewedActionReceiptStore.validatedViewTargets(
            origin,
            const [
              IndexedChatbotAction(rawActionIndex: 0, action: action),
              IndexedChatbotAction(rawActionIndex: 3, action: update)
            ],
            null),
        isEmpty);
  });

  test('review acknowledgment survives reopen without changing receipt outcome',
      () async {
    await commitReceipt(2);
    await commitReceipt(5);
    var markerWrites = 0;
    await store.acknowledgeReview(
      origin: origin,
      entries: const [
        IndexedChatbotAction(rawActionIndex: 2, action: action),
        IndexedChatbotAction(rawActionIndex: 5, action: action),
      ],
      saveMarker: () async => markerWrites++,
    );
    await Hive.close();
    await open();
    for (final index in [2, 5]) {
      final receipt = (await store.read(origin, index))!;
      expect(receipt.state, ReviewedActionState.committed);
      expect(receipt.toMap()['reviewAcknowledged'], true);
      expect(
          receipt.payloadHash, ReviewedActionReceiptStore.hashAction(action));
    }
    expect(markerWrites, 1);
    expect(receipts.length, 2);
  });

  test('partial or changed proposal cannot publish an acknowledgment',
      () async {
    await commitReceipt(0);
    await prepare(1);
    var writes = 0;
    Future<void> saveMarker() async => writes++;
    await expectLater(
      store.acknowledgeReview(
        origin: origin,
        entries: const [
          IndexedChatbotAction(rawActionIndex: 0, action: action),
          IndexedChatbotAction(rawActionIndex: 1, action: action),
        ],
        saveMarker: saveMarker,
      ),
      throwsStateError,
    );
    await expectLater(
      store.acknowledgeReview(
        origin: origin,
        entries: const [
          IndexedChatbotAction(
            rawActionIndex: 0,
            action: ChatbotAction(
              type: ChatbotActionType.createAccount,
              payload: {'name': 'Savings', 'balance': 1234.57},
            ),
          ),
        ],
        saveMarker: saveMarker,
      ),
      throwsStateError,
    );
    expect(writes, 0);
    expect(
        (await store.read(origin, 0))!.toMap()['reviewAcknowledged'], isNull);
  });

  test('legacy applied projection still requires saved acknowledgment',
      () async {
    await commitReceipt(0);
    const entries = [IndexedChatbotAction(rawActionIndex: 0, action: action)];
    for (final version in [null, 1, 2, 3]) {
      expect(
          await store.reviewState(
              origin: origin,
              entries: entries,
              reviewedActionContractVersion: version),
          (applied: false, needsAcknowledgment: false));
    }
    await store.acknowledgeReview(
        origin: origin, entries: entries, saveMarker: () async {});
    expect(await store.reviewState(origin: origin, entries: entries),
        (applied: true, needsAcknowledgment: false));
  });

  test('failed acknowledgment retains committed replay protection for retry',
      () async {
    await commitReceipt(0);
    const entries = [IndexedChatbotAction(rawActionIndex: 0, action: action)];
    await expectLater(
      store.acknowledgeReview(
        origin: origin,
        entries: entries,
        saveMarker: () async => throw StateError('cloud unavailable'),
      ),
      throwsStateError,
    );
    await Hive.close();
    await open();
    final before = (await store.read(origin, 0))!;
    expect(before.state, ReviewedActionState.committed);
    expect(before.toMap()['reviewAcknowledged'], isNull);
    await store.acknowledgeReview(
        origin: origin, entries: entries, saveMarker: () async {});
    final after = (await store.read(origin, 0))!;
    expect(after.targetUuid, before.targetUuid);
    expect(after.state, ReviewedActionState.committed);
    expect(after.toMap()['reviewAcknowledged'], true);
    expect(receipts.length, 1);
  });

  test('committed projection precedes detached queued financial upload', () async {
    const edit = ChatbotAction(
        type: ChatbotActionType.updatePreferences,
        payload: {'theme': 'dark'});
    final order = <String>[];
    late Future<void> upload;
    await store.runFinancialExclusive(origin, () async {
      final receipt = await store.prepare(
          origin: origin, rawActionIndex: 0, action: edit);
      await store.recordOutcome(
          origin: origin, rawActionIndex: 0,
          payloadHash: receipt.payloadHash,
          state: ReviewedActionState.committed);
      upload = guard.detachedFinancial(() =>
          guard.runFinancialOwned(origin.ownerUid, () async {
            order.add('upload');
          }));
      await Future<void>.delayed(Duration.zero);
      // The controller reopens the store for its receipt overlay. Nested
      // admission must recognize the same box and owner rather than deadlock.
      final overlayStore = ReviewedActionReceiptStore(
          box: receipts, ownerGuard: guard);
      await overlayStore.runExclusive(origin, () async {
        final state = await overlayStore.reviewState(
            origin: origin,
            entries: const [IndexedChatbotAction(rawActionIndex: 0, action: edit)],
            reviewedActionContractVersion: 3);
        expect(state.applied, isTrue);
        expect(state.needsAcknowledgment, isTrue);
        expect(order, isEmpty);
        order.add('projection');
      });
    }).timeout(const Duration(seconds: 2));
    await upload.timeout(const Duration(seconds: 2));
    expect(order, ['projection', 'upload']);
  });

  test('held acknowledgment releases financial and receipt admission',
      () async {
    await commitReceipt(0);
    final entered = Completer<void>();
    final release = Completer<void>();
    final ack = store.acknowledgeReview(
        origin: origin,
        entries: const [
          IndexedChatbotAction(rawActionIndex: 0, action: action)
        ],
        saveMarker: () async {
          entered.complete();
          await release.future;
        });
    await entered.future.timeout(const Duration(seconds: 2));
    try {
      await guard.runFinancialOwned(origin.ownerUid, () async {
        expect((await store.read(origin, 0))!.state,
            ReviewedActionState.committed);
        await prepare(3);
      }).timeout(const Duration(seconds: 2));
      expect(
          (await store.read(origin, 0))!.toMap()['reviewAcknowledged'], isNull);
      expect(
          (await store.read(origin, 3))!.state, ReviewedActionState.prepared);
    } finally {
      release.complete();
      await ack;
    }
    expect(
        (await store.read(origin, 0))!.toMap()['reviewAcknowledged'], isTrue);
    expect(receipts.length, 2);
  });

  for (final ownerChange in [false, true]) {
    test(
        'held acknowledgment cannot resurrect changed dataset (owner=$ownerChange)',
        () async {
      await commitReceipt(0);
      final entered = Completer<void>();
      final release = Completer<void>();
      final ack = store.acknowledgeReview(
          origin: origin,
          entries: const [
            IndexedChatbotAction(rawActionIndex: 0, action: action)
          ],
          saveMarker: () async {
            entered.complete();
            await release.future;
          });
      final outcome = expectLater(ack, throwsStateError);
      await entered.future.timeout(const Duration(seconds: 2));
      try {
        if (ownerChange) {
          await guard.beginTransition().timeout(const Duration(seconds: 2));
          currentUid = 'owner-b';
          await guard.reconcileAfterAuth(currentUid);
          expect(receipts.isEmpty, isTrue);
        } else {
          final receipt = (await store.read(origin, 0))!;
          await guard
              .runFinancialOwned(
                  origin.ownerUid,
                  () => store.recordOutcome(
                      origin: origin,
                      rawActionIndex: 0,
                      payloadHash: receipt.payloadHash,
                      state: ReviewedActionState.invalidated))
              .timeout(const Duration(seconds: 2));
        }
      } finally {
        release.complete();
        await outcome;
      }
      if (ownerChange) {
        expect(receipts.isEmpty, isTrue);
        await guard.beginTransition();
        currentUid = 'owner-a';
        await guard.reconcileAfterAuth(currentUid);
      }
      final after = (await store.read(origin, 0))!;
      expect(
          after.state,
          ownerChange
              ? ReviewedActionState.committed
              : ReviewedActionState.invalidated);
      expect(after.toMap()['reviewAcknowledged'], isNull);
      expect(receipts.length, 1);
    });
  }

  test('hash ignores map order and display title, preserves exact amount', () {
    expect(
      ReviewedActionReceiptStore.hashAction(action),
      ReviewedActionReceiptStore.hashAction(const ChatbotAction(
        type: ChatbotActionType.createAccount,
        title: 'Presentation only',
        payload: {'balance': 1234.567, 'name': 'Savings'},
      )),
    );
    expect(
      ReviewedActionReceiptStore.hashAction(action),
      isNot(ReviewedActionReceiptStore.hashAction(const ChatbotAction(
        type: ChatbotActionType.createAccount,
        payload: {'name': 'Savings', 'balance': 1234.57},
      ))),
    );
  });

  test(
      'raw index and origin separate proposals; repeated preparation is stable',
      () async {
    final first = await prepare();
    expect((await prepare()).targetUuid, first.targetUuid);
    expect((await prepare(2)).operationId, isNot(first.operationId));
    expect(receipts.length, 2);
    expect(
      const ReviewedActionOrigin(
        ownerUid: 'owner-a',
        conversationId: 'conversation-b',
        messageStorageId: 'message-a',
      ).operationId(0),
      isNot(first.operationId),
    );
  });

  test('separate store instances serialize conflicting preparations', () async {
    final other = ReviewedActionReceiptStore(box: receipts, ownerGuard: guard);
    final first = prepare();
    final conflicting = other.prepare(
      origin: origin,
      rawActionIndex: 0,
      action: const ChatbotAction(
        type: ChatbotActionType.createAccount,
        payload: {'name': 'Savings', 'balance': 9000},
      ),
    );
    final rejection = expectLater(conflicting, throwsStateError);
    final original = await first;
    await rejection;
    expect(receipts.length, 1);
    expect((await prepare()).payloadHash, original.payloadHash);
  });

  test('committed receipt survives disk reopen and cannot become retryable',
      () async {
    final first = await prepare();
    await store.recordOutcome(
      origin: origin,
      rawActionIndex: 0,
      payloadHash: first.payloadHash,
      state: ReviewedActionState.committed,
    );
    await Hive.close();
    await open();
    expect((await prepare()).state, ReviewedActionState.committed);
    expect((await prepare()).targetUuid, first.targetUuid);
    for (final state in [
      ReviewedActionState.prepared,
      ReviewedActionState.notApplied,
      ReviewedActionState.uncertain,
    ]) {
      await expectLater(
        store.recordOutcome(
          origin: origin,
          rawActionIndex: 0,
          payloadHash: first.payloadHash,
          state: state,
        ),
        throwsStateError,
      );
    }
    expect((await store.read(origin, 0))!.state, ReviewedActionState.committed);
  });

  test('prepared cannot be recorded as an outcome and corruption fails closed',
      () async {
    final first = await prepare();
    await expectLater(
      store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: first.payloadHash,
        state: ReviewedActionState.prepared,
      ),
      throwsStateError,
    );
    await receipts.put(first.operationId, {
      ...first.toMap(),
      'targetUuid': 'another-target',
    });
    await expectLater(prepare(), throwsStateError);
    expect(receipts.length, 1);
  });

  test('owner transition archives receipts and rejects captured old origin',
      () async {
    final first = await prepare();
    await guard.beginTransition();
    currentUid = 'owner-b';
    await guard.reconcileAfterAuth(currentUid);
    expect(receipts.isEmpty, isTrue);
    await expectLater(prepare(), throwsStateError);
    await guard.beginTransition();
    currentUid = 'owner-a';
    await guard.reconcileAfterAuth(currentUid);
    expect((await prepare()).targetUuid, first.targetUuid);
  });

  test('exclusive scope permits nested storage while keeping one mutation plan',
      () async {
    await store.runExclusive(origin, () async {
      final prepared = await prepare();
      final planned = await store.savePlan(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: prepared.payloadHash,
        mutationPlan: {
          'payload': {'amount': 1234.567},
          'beforeBalance': 5000
        },
      );
      final exposed = planned.mutationPlan!;
      (exposed['payload'] as Map)['amount'] = 1234.57;
      expect((await store.read(origin, 0))!.mutationPlan!['payload'],
          {'amount': 1234.567});
      await expectLater(
          store.savePlan(
            origin: origin,
            rawActionIndex: 0,
            payloadHash: prepared.payloadHash,
            mutationPlan: {
              'payload': {'amount': 1234.57},
              'beforeBalance': 5000
            },
          ),
          throwsStateError);
      final started = await store.beginAttempt(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: prepared.payloadHash,
      );
      expect(started.attemptStarted, isTrue);
      await expectLater(
          store.beginAttempt(
            origin: origin,
            rawActionIndex: 0,
            payloadHash: prepared.payloadHash,
          ),
          throwsStateError);
    });
    await Hive.close();
    await open();
    final restarted = (await store.read(origin, 0))!;
    expect(restarted.attemptStarted, isTrue);
    expect(restarted.mutationPlan!['payload'], {'amount': 1234.567});
    await expectLater(
        store.beginAttempt(
          origin: origin,
          rawActionIndex: 0,
          payloadHash: restarted.payloadHash,
        ),
        throwsStateError);
  });

  test(
      'only proven not-applied outcome allows a new attempt with its same plan',
      () async {
    final first = await prepare();
    await store.savePlan(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: first.payloadHash,
        mutationPlan: {'beforeBalance': 5000});
    await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: first.payloadHash);
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: first.payloadHash,
        state: ReviewedActionState.uncertain);
    await expectLater(
        store.beginAttempt(
            origin: origin, rawActionIndex: 0, payloadHash: first.payloadHash),
        throwsStateError);
    // Only a domain reconciliation with exact rollback proof can record this.
    await store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: first.payloadHash,
        state: ReviewedActionState.notApplied);
    final resumed = await store.beginAttempt(
        origin: origin, rawActionIndex: 0, payloadHash: first.payloadHash);
    expect(resumed.targetUuid, first.targetUuid);
    expect(resumed.state, ReviewedActionState.prepared);
    expect(resumed.mutationPlan, {'beforeBalance': 5000});
  });

  test('invalidated receipt is permanent and mismatched outcome is rejected',
      () async {
    final first = await prepare();
    await expectLater(
      store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: 'wrong',
        state: ReviewedActionState.committed,
      ),
      throwsStateError,
    );
    await store.recordOutcome(
      origin: origin,
      rawActionIndex: 0,
      payloadHash: first.payloadHash,
      state: ReviewedActionState.invalidated,
    );
    await expectLater(
      store.recordOutcome(
        origin: origin,
        rawActionIndex: 0,
        payloadHash: first.payloadHash,
        state: ReviewedActionState.committed,
      ),
      throwsStateError,
    );
    expect((await prepare()).state, ReviewedActionState.invalidated);
  });
}
