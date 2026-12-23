import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

void main() {
  test('immutable chat replay accepts exact payload only, ignoring server time',
      () {
    final original = ChatMessage(
        storageId: 'source',
        text: 'Every year',
        isBot: false,
        timestamp: DateTime(2026, 1, 1));
    ConversationFirebaseService.assertStoredMessageMatches(
        original, {...original.toMap(), 'serverTimestamp': 'server-owned'});
    for (final changed in [
      {...original.toMap(), 'text': 'Every month'},
      {...original.toMap(), 'storageId': 'different'},
      {...original.toMap(), 'timestamp': 1},
      {
        ...original.toMap(),
        'resultData': {'actions': []}
      },
    ]) {
      expect(
          () => ConversationFirebaseService.assertStoredMessageMatches(
              original, changed),
          throwsStateError);
    }
  });
  const origin = ReviewedActionOrigin(
      ownerUid: 'owner', conversationId: 'conversation', messageStorageId: 'm');
  Map<String, dynamic> action(num amount) => {
        'type': 'create_account',
        'payload': {'name': 'Savings', 'balance': amount},
      };
  ChatMessage message(List<dynamic> actions) => ChatMessage(
        storageId: 'm',
        isBot: true,
        text: 'Proposal',
        resultData: {'reviewReceiptVersion': 1, 'actions': actions},
      );
  void verify(ChatMessage expected, Map<String, dynamic>? stored) =>
      ConversationFirebaseService.assertReviewedMessageMatches(
          origin, expected, stored);

  test('exact stored origin survives reconstructed message objects', () {
    final expected = message([action(1234.567)]);
    final restored = ChatMessage.fromMap(expected.toMap());
    expect(identical(expected, restored), false);
    verify(expected, restored.toMap());
  });

  test('portable proposal evidence must match the stored message exactly', () {
    final expected = message([action(1234.567)]);
    final portable = expected.copyWith(resultData: {
      ...expected.resultData!,
      'portableGoalProposals': {'0': {'targetUuid': 'goal', 'stateHash': 'original'}},
    });
    verify(portable, ChatMessage.fromMap(portable.toMap()).toMap());
    expect(() => verify(portable, expected.toMap()), throwsStateError);
    expect(() => verify(expected, portable.toMap()), throwsStateError);
    final changed = portable.copyWith(resultData: {
      ...portable.resultData!,
      'portableGoalProposals': {'0': {'targetUuid': 'other', 'stateHash': 'original'}},
    });
    expect(() => verify(portable, changed.toMap()), throwsStateError);
  });

  test('missing source and non-bot source fail closed', () {
    final expected = message([action(1234.567)]);
    expect(() => verify(expected, null), throwsStateError);
    expect(() => verify(expected, {...expected.toMap(), 'isBot': false}),
        throwsStateError);
  });

  test('rounded amount or another action payload cannot verify', () {
    final expected = message([action(1234.567)]);
    expect(() => verify(expected, message([action(1234.57)]).toMap()),
        throwsStateError);
    final changed = action(1234.567);
    changed['payload'] = {'name': 'Other account', 'balance': 1234.567};
    expect(
        () => verify(expected, message([changed]).toMap()), throwsStateError);
  });

  test('raw index and full action set remain part of verification', () {
    final expected = message([null, action(1234.567)]);
    verify(expected, message([null, action(1234.567)]).toMap());
    expect(() => verify(expected, message([action(1234.567), null]).toMap()),
        throwsStateError);
    expect(
        () => verify(
            expected, message([null, action(1234.567), action(2000)]).toMap()),
        throwsStateError);
  });

  test('legacy or missing review version cannot verify', () {
    final expected = message([action(1234.567)]);
    for (final version in [null, 0, 2]) {
      final stored = expected.toMap();
      stored['resultData'] = {
        'reviewReceiptVersion': version,
        'actions': [action(1234.567)]
      };
      expect(() => verify(expected, stored), throwsStateError);
    }
  });

  test('wrong message identity and incomplete origin cannot verify', () {
    final expected = message([action(1234.567)]);
    expect(
        () => verify(expected.copyWith(storageId: 'other'), expected.toMap()),
        throwsStateError);
    expect(
        () => ConversationFirebaseService.assertReviewedMessageMatches(
            const ReviewedActionOrigin(
                ownerUid: '',
                conversationId: 'conversation',
                messageStorageId: 'm'),
            expected,
            expected.toMap()),
        throwsArgumentError);
  });
}
