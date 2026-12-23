import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/ai_chatbot/models/conversation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Auth auth;
  late ConversationListController controller;
  late List<int> limits;
  late List<String> owners;
  late List<StreamController<List<Conversation>>> streams;
  List<Conversation> rows(int count, {int start = 0, String owner = 'a'}) =>
      List.generate(
          count,
          (index) =>
              Conversation.create(id: '${index + start}', userId: owner));

  setUp(() async {
    Get.testMode = true;
    auth = _Auth();
    auth.firebaseUser.value = _User('a');
    Get.put<FirebaseController>(auth);
    limits = [];
    owners = [];
    streams = [];
    controller = Get.put(
        ConversationListController(conversationPageStream: (owner, limit) {
      limits.add(limit);
      owners.add(owner);
      final stream = StreamController<List<Conversation>>.broadcast();
      streams.add(stream);
      return stream.stream;
    }));
    await pumpEventQueue();
  });
  tearDown(() async {
    Get.reset();
    for (final stream in streams) {
      await stream.close();
    }
  });

  test(
      'first page is bounded; sentinel appears exactly once after loading older',
      () async {
    expect(limits, [21]);
    streams.last.add(rows(21));
    await pumpEventQueue();
    expect(controller.conversations, hasLength(20));
    expect(controller.hasMoreConversations.value, isTrue);
    await controller.loadOlderConversations();
    await controller.loadOlderConversations();
    expect(limits, [21, 41]);
    streams.last.add(rows(41));
    await pumpEventQueue();
    expect(controller.conversations, hasLength(40));
    expect(controller.conversations.map((c) => c.id).toSet(), hasLength(40));
    expect(controller.conversations.where((c) => c.id == '20'), hasLength(1));
  });

  test('short final page stops further requests', () async {
    streams.last.add(rows(7));
    await pumpEventQueue();
    expect(controller.hasMoreConversations.value, isFalse);
    await controller.loadOlderConversations();
    expect(limits, [21]);
  });

  test('failed older page preserves rows and retries the same window',
      () async {
    streams.last.add(rows(21));
    await pumpEventQueue();
    await controller.loadOlderConversations();
    streams.last.addError(StateError('offline'));
    await pumpEventQueue();
    expect(controller.conversations, hasLength(20));
    expect(controller.loadError.value, isNotNull);
    expect(controller.isLoadingMore.value, isFalse);
    await controller.retryConversations();
    expect(limits, [21, 41, 41]);
    streams.last.add(rows(25));
    await pumpEventQueue();
    expect(controller.conversations, hasLength(25));
    expect(controller.loadError.value, isNull);
    expect(controller.hasMoreConversations.value, isFalse);
  });

  test('exact page size does not expose an empty extra page', () async {
    streams.last.add(rows(20));
    await pumpEventQueue();
    expect(controller.hasMoreConversations.value, isFalse);
    expect(controller.conversations, hasLength(20));
  });

  test('peer insert, deletion and reordering replace the live loaded window',
      () async {
    streams.last.add(rows(21));
    await pumpEventQueue();
    await controller.loadOlderConversations();
    streams.last.add(rows(35));
    await pumpEventQueue();
    final peer = rows(35)..removeAt(4);
    final moved = peer.removeLast().copyWith(title: 'Renamed on peer');
    peer.insert(0, moved);
    streams.last.add(peer);
    await pumpEventQueue();
    expect(controller.conversations.first.title, 'Renamed on peer');
    expect(controller.conversations.any((c) => c.id == '4'), isFalse);
    expect(controller.conversations, hasLength(34));
    expect(controller.hasMoreConversations.value, isFalse);
  });

  test('account switch clears old rows and paging before any new response',
      () async {
    streams.last.add(rows(21));
    await pumpEventQueue();
    await controller.loadOlderConversations();
    streams.last.add(rows(41));
    await pumpEventQueue();
    auth.firebaseUser.value = _User('b');
    await pumpEventQueue();
    expect(controller.conversations, isEmpty);
    expect(controller.hasMoreConversations.value, isFalse);
    expect(limits.last, 21);
    expect(owners.last, 'b');
    streams.first.add(rows(21));
    streams.last.add(rows(3, owner: 'b'));
    await pumpEventQueue();
    expect(controller.conversations.every((c) => c.userId == 'b'), isTrue);
    expect(controller.conversations, hasLength(3));
  });

  test('auth transition cancels expanded listener and resets paging', () async {
    streams.last.add(rows(21));
    await pumpEventQueue();
    await controller.loadOlderConversations();
    streams.last.add(rows(41));
    await pumpEventQueue();
    expect(await controller.stopListeningForAuthTransition('a'), isTrue);
    expect(controller.conversations, isEmpty);
    expect(controller.hasMoreConversations.value, isFalse);
    await controller.loadConversations();
    expect(limits.last, 21);
  });
}

class _Auth extends FirebaseController {
  @override
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  bool get isAnonymous => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
