import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

void main() {
  setUp(() {
    Get.testMode = true;
  });

  tearDown(() {
    Get.reset();
  });

  test('pre-write verification cannot succeed after an owner switch', () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    final gate = Completer<void>();
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageVerification: (origin, message) async {
        expect(origin.conversationId, 'original');
        expect(message.storageId, 'm');
        await gate.future;
      },
    );
    final pending = controller.verifyReviewedMessage(
        const ReviewedActionOrigin(
            ownerUid: 'owner-a',
            conversationId: 'original',
            messageStorageId: 'm'),
        ChatMessage(storageId: 'm', text: 'proposal', isBot: true));
    final rejected = expectLater(pending, throwsStateError);
    auth.firebaseUser.value = _StubUser('owner-b');
    gate.complete();
    await rejected;
  });

  test('pre-write source rejection propagates before acknowledgment', () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    var acknowledgments = 0;
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageVerification: (_, __) async =>
          throw StateError('missing source'),
      reviewedMessageAcknowledgment: (_, __) async => acknowledgments++,
    );
    await expectLater(
        controller.verifyReviewedMessage(
            const ReviewedActionOrigin(
                ownerUid: 'owner-a',
                conversationId: 'original',
                messageStorageId: 'm'),
            ChatMessage(storageId: 'm', text: 'proposal', isBot: true)),
        throwsStateError);
    expect(acknowledgments, 0);
  });

  test(
      'acknowledgment retains its origin across conversation selection changes',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    const origin = ReviewedActionOrigin(
        ownerUid: 'owner-a',
        conversationId: 'original-conversation',
        messageStorageId: 'original-message');
    final gate = Completer<void>();
    final writes = <ReviewedActionOrigin>[];
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageAcknowledgment: (captured, message) async {
        writes.add(captured);
        expect(message.storageId, origin.messageStorageId);
        await gate.future;
      },
    );
    controller.currentConversationId.value = 'another-conversation';
    final acknowledgment = controller.markMessageActionsApplied(
        origin,
        ChatMessage(
            storageId: origin.messageStorageId, text: 'proposal', isBot: true));
    controller.currentConversationId.value = 'third-conversation';
    gate.complete();
    await acknowledgment;
    expect(writes.single.conversationId, 'original-conversation');
    expect(writes.single.ownerUid, 'owner-a');
  });

  test('wrong owner and wrong message are rejected before acknowledgment',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-b');
    Get.put<FirebaseController>(auth);
    var writes = 0;
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageAcknowledgment: (_, __) async => writes++,
    );
    const origin = ReviewedActionOrigin(
        ownerUid: 'owner-a', conversationId: 'original', messageStorageId: 'm');
    final message = ChatMessage(storageId: 'm', text: 'proposal', isBot: true);
    await expectLater(controller.markMessageActionsApplied(origin, message),
        throwsStateError);
    auth.firebaseUser.value = _StubUser('owner-a');
    await expectLater(
        controller.markMessageActionsApplied(
            origin, message.copyWith(storageId: 'other')),
        throwsStateError);
    expect(writes, 0);
  });

  test('owner change during acknowledgment cannot report success', () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    final gate = Completer<void>();
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageAcknowledgment: (_, __) => gate.future,
    );
    final pending = controller.markMessageActionsApplied(
        const ReviewedActionOrigin(
            ownerUid: 'owner-a',
            conversationId: 'original',
            messageStorageId: 'm'),
        ChatMessage(storageId: 'm', text: 'proposal', isBot: true));
    final rejected = expectLater(pending, throwsStateError);
    auth.firebaseUser.value = _StubUser('owner-b');
    gate.complete();
    await rejected;
  });

  test('acknowledgment errors propagate and retry preserves the same origin',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    var attempts = 0;
    final controller = ConversationListController(
      conversationStream: (_) => const Stream<List<Conversation>>.empty(),
      reviewedMessageAcknowledgment: (origin, _) async {
        expect(origin.conversationId, 'original');
        if (++attempts == 1) throw StateError('acknowledgment unavailable');
      },
    );
    const origin = ReviewedActionOrigin(
        ownerUid: 'owner-a', conversationId: 'original', messageStorageId: 'm');
    final message = ChatMessage(storageId: 'm', text: 'proposal', isBot: true);
    await expectLater(controller.markMessageActionsApplied(origin, message),
        throwsStateError);
    controller.currentConversationId.value = 'other';
    await controller.markMessageActionsApplied(origin, message);
    expect(attempts, 2);
  });

  test('auth transition waits for the matching owner listener to stop',
      () async {
    const ownerId = 'owner-a';
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser(ownerId);
    Get.put<FirebaseController>(auth);

    final cancelGate = Completer<void>();
    var cancelStarted = false;
    late final StreamController<List<Conversation>> stream;
    final controller = ConversationListController(
      conversationStream: (requestedOwnerId) {
        expect(requestedOwnerId, ownerId);
        stream = StreamController<List<Conversation>>(
          onCancel: () async {
            cancelStarted = true;
            await cancelGate.future;
          },
        );
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    stream.add(<Conversation>[
      Conversation.create(
        id: 'conversation-a',
        userId: ownerId,
      ),
    ]);
    await pumpEventQueue();
    controller.currentConversationId.value = 'conversation-a';

    var cancellationCompleted = false;
    final cancellation =
        controller.stopListeningForAuthTransition(ownerId).then((result) {
      cancellationCompleted = true;
      return result;
    });
    await pumpEventQueue();

    expect(cancelStarted, isTrue);
    expect(cancellationCompleted, isFalse);

    cancelGate.complete();
    expect(await cancellation, isTrue);
    expect(controller.conversations, isEmpty);
    expect(controller.currentConversationId.value, isNull);
    expect(controller.isLoading.value, isFalse);
    await stream.close();
  });

  test('auth stop waits for cancellation already pending in a reload',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);

    final cancelStarted = Completer<void>();
    final releaseCancel = Completer<void>();
    final streams = <StreamController<List<Conversation>>>[];
    final controller = ConversationListController(
      conversationStream: (_) {
        final stream = StreamController<List<Conversation>>(
          onCancel: streams.isEmpty
              ? () async {
                  cancelStarted.complete();
                  await releaseCancel.future;
                }
              : null,
        );
        streams.add(stream);
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    final reload = controller.loadConversations();
    await cancelStarted.future.timeout(const Duration(seconds: 5));
    var stopped = false;
    final stopping =
        controller.stopListeningForAuthTransition('owner-a').then((value) {
      stopped = true;
      return value;
    });
    try {
      await pumpEventQueue();
      expect(stopped, isFalse,
          reason: 'The old listener cancellation has not settled.');
      releaseCancel.complete();
      expect(await stopping, isTrue);
      await reload;
    } finally {
      if (!releaseCancel.isCompleted) releaseCancel.complete();
      await reload;
      await stopping;
      for (final stream in streams) {
        await stream.close();
      }
    }
  });

  test(
      'auth stop receives failure from a cancellation already pending in reload',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);

    final cancelStarted = Completer<void>();
    final releaseCancel = Completer<void>();
    final failure = StateError('Pending cancellation failed');
    final streams = <StreamController<List<Conversation>>>[];
    final controller = ConversationListController(
      conversationStream: (_) {
        final stream = StreamController<List<Conversation>>(
          onCancel: streams.isEmpty
              ? () async {
                  cancelStarted.complete();
                  await releaseCancel.future;
                }
              : null,
        );
        streams.add(stream);
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    final reload = controller.loadConversations();
    await cancelStarted.future.timeout(const Duration(seconds: 5));
    var stopSettled = false;
    final stopping = controller
        .stopListeningForAuthTransition('owner-a')
        .whenComplete(() => stopSettled = true);
    final stopFailure = expectLater(stopping, throwsA(same(failure)));
    try {
      await pumpEventQueue();
      expect(stopSettled, isFalse);
      releaseCancel.completeError(failure);
      await stopFailure;
      await reload;

      auth.firebaseUser.refresh();
      await pumpEventQueue();
      expect(streams, hasLength(2));
      streams.last.add([
        Conversation.create(id: 'recovered-a', userId: 'owner-a'),
      ]);
      await pumpEventQueue();
      expect(controller.conversations.single.id, 'recovered-a');
      expect(controller.isLoading.value, isFalse);
    } finally {
      if (!releaseCancel.isCompleted) releaseCancel.completeError(failure);
      await reload;
      await stopFailure;
      for (final stream in streams) {
        await stream.close();
      }
    }
  });

  test('joining old-owner reload cancellation preserves a newer owner listener',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);

    final cancelStarted = Completer<void>();
    final releaseCancel = Completer<void>();
    final streams = <String, StreamController<List<Conversation>>>{};
    var newerOwnerCancellations = 0;
    final controller = ConversationListController(
      conversationStream: (ownerId) {
        final stream = StreamController<List<Conversation>>(
          onCancel: ownerId == 'owner-a'
              ? () async {
                  cancelStarted.complete();
                  await releaseCancel.future;
                }
              : () => newerOwnerCancellations++,
        );
        streams[ownerId] = stream;
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    final reload = controller.loadConversations();
    await cancelStarted.future.timeout(const Duration(seconds: 5));
    auth.firebaseUser.value = _StubUser('owner-b');
    await pumpEventQueue();
    streams['owner-b']!.add([
      Conversation.create(id: 'conversation-b', userId: 'owner-b'),
    ]);
    await pumpEventQueue();
    controller.currentConversationId.value = 'conversation-b';

    var stopSettled = false;
    final stopping =
        controller.stopListeningForAuthTransition('owner-a').then((value) {
      stopSettled = true;
      return value;
    });
    try {
      await pumpEventQueue();
      expect(stopSettled, isFalse);
      expect(newerOwnerCancellations, 0);
      expect(controller.conversations.single.id, 'conversation-b');
      expect(controller.currentConversationId.value, 'conversation-b');

      releaseCancel.complete();
      expect(await stopping, isTrue);
      await reload;
      expect(newerOwnerCancellations, 0);
      expect(controller.conversations.single.id, 'conversation-b');
      expect(controller.currentConversationId.value, 'conversation-b');
      streams['owner-b']!.add([
        Conversation.create(id: 'updated-b', userId: 'owner-b'),
      ]);
      await pumpEventQueue();
      expect(controller.conversations.single.id, 'updated-b');
      expect(controller.isLoading.value, isFalse);
    } finally {
      if (!releaseCancel.isCompleted) releaseCancel.complete();
      await reload;
      await stopping;
      for (final stream in streams.values) {
        await stream.close();
      }
    }
  });

  test('late old-owner cancellation cannot clear the new owner conversations',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);

    final cancelStarted = Completer<void>();
    final releaseCancel = Completer<void>();
    final streams = <String, StreamController<List<Conversation>>>{};
    final controller = ConversationListController(
      conversationStream: (ownerId) {
        final stream = StreamController<List<Conversation>>(
          onCancel: ownerId == 'owner-a'
              ? () async {
                  cancelStarted.complete();
                  await releaseCancel.future;
                }
              : null,
        );
        streams[ownerId] = stream;
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    final cancellation = controller.stopListeningForAuthTransition('owner-a');
    try {
      await cancelStarted.future.timeout(const Duration(seconds: 5));
      auth.firebaseUser.value = _StubUser('owner-b');
      await pumpEventQueue();
      streams['owner-b']!.add([
        Conversation.create(id: 'conversation-b', userId: 'owner-b'),
      ]);
      await pumpEventQueue();
      controller.currentConversationId.value = 'conversation-b';
      expect(controller.conversations.single.userId, 'owner-b');

      releaseCancel.complete();
      expect(await cancellation, isTrue);
      expect(
          controller.conversations.map((item) => item.id), ['conversation-b']);
      expect(controller.currentConversationId.value, 'conversation-b');
      expect(controller.isLoading.value, isFalse);
    } finally {
      if (!releaseCancel.isCompleted) releaseCancel.complete();
      await cancellation;
      for (final stream in streams.values) {
        await stream.close();
      }
    }
  });

  test('failed listener cancellation propagates and old owner can reattach',
      () async {
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser('owner-a');
    Get.put<FirebaseController>(auth);
    final streams = <StreamController<List<Conversation>>>[];
    final controller = ConversationListController(
      conversationStream: (_) {
        final stream = StreamController<List<Conversation>>(
          onCancel: streams.isEmpty
              ? () => Future<void>.error(StateError('Cancellation failed'))
              : null,
        );
        streams.add(stream);
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    await expectLater(
        controller.stopListeningForAuthTransition('owner-a'), throwsStateError);
    auth.firebaseUser.refresh();
    await pumpEventQueue();
    expect(streams, hasLength(2));
    streams.last.add([
      Conversation.create(id: 'restored-a', userId: 'owner-a'),
    ]);
    await pumpEventQueue();
    expect(controller.conversations.single.id, 'restored-a');
    expect(controller.isLoading.value, isFalse);
    for (final stream in streams) {
      await stream.close();
    }
  });

  test('a stale owner cannot cancel the active owner listener', () async {
    const activeOwnerId = 'owner-b';
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser(activeOwnerId);
    Get.put<FirebaseController>(auth);

    var cancellations = 0;
    final streams = <StreamController<List<Conversation>>>[];
    final controller = ConversationListController(
      conversationStream: (requestedOwnerId) {
        expect(requestedOwnerId, activeOwnerId);
        final stream = StreamController<List<Conversation>>(
          onCancel: () => cancellations++,
        );
        streams.add(stream);
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    expect(
      await controller.stopListeningForAuthTransition('previous-owner'),
      isFalse,
    );
    expect(cancellations, 0);

    streams.single.add(<Conversation>[
      Conversation.create(
        id: 'active-conversation',
        userId: activeOwnerId,
      ),
    ]);
    await pumpEventQueue();
    expect(controller.conversations.single.id, 'active-conversation');

    expect(
      await controller.stopListeningForAuthTransition(activeOwnerId),
      isTrue,
    );
    expect(cancellations, 1);

    // FirebaseController republishes the old Auth identity if the provider
    // operation fails. The controller must then attach a fresh stream.
    auth.firebaseUser.refresh();
    await pumpEventQueue();
    expect(streams, hasLength(2));

    for (final stream in streams) {
      await stream.close();
    }
  });

  test('owner switch rejects late events from the cancelled owner stream',
      () async {
    const firstOwnerId = 'owner-first';
    const secondOwnerId = 'owner-second';
    final auth = _FakeFirebaseController();
    auth.firebaseUser.value = _StubUser(firstOwnerId);
    Get.put<FirebaseController>(auth);

    final streams = <String, StreamController<List<Conversation>>>{};
    final cancellations = <String>[];
    final controller = ConversationListController(
      conversationStream: (requestedOwnerId) {
        final stream = StreamController<List<Conversation>>(
          onCancel: () => cancellations.add(requestedOwnerId),
        );
        streams[requestedOwnerId] = stream;
        return stream.stream;
      },
    );
    Get.put<ConversationListController>(controller);
    await pumpEventQueue();

    streams[firstOwnerId]!.add(<Conversation>[
      Conversation.create(
        id: 'first-owner-conversation',
        userId: firstOwnerId,
      ),
    ]);
    await pumpEventQueue();
    expect(controller.conversations.single.userId, firstOwnerId);

    auth.firebaseUser.value = _StubUser(secondOwnerId);
    await pumpEventQueue();
    expect(cancellations, contains(firstOwnerId));
    expect(streams, contains(secondOwnerId));

    // A provider stream may have queued a final event before cancellation.
    // It must never replace the newly settled owner's list.
    streams[firstOwnerId]!.add(<Conversation>[
      Conversation.create(
        id: 'late-first-owner-conversation',
        userId: firstOwnerId,
      ),
    ]);
    streams[secondOwnerId]!.add(<Conversation>[
      Conversation.create(
        id: 'second-owner-conversation',
        userId: secondOwnerId,
      ),
    ]);
    await pumpEventQueue();

    expect(controller.conversations, hasLength(1));
    expect(controller.conversations.single.id, 'second-owner-conversation');
    expect(controller.conversations.single.userId, secondOwnerId);

    for (final stream in streams.values) {
      await stream.close();
    }
  });
}

class _FakeFirebaseController extends FirebaseController {
  @override
  // Test fake intentionally skips provider platform initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _StubUser implements User {
  _StubUser(this.uid);

  @override
  final String uid;

  @override
  bool get isAnonymous => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
