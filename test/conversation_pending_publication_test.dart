import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/services/firestore_error_code.dart';

// These checks cover immutable source parsing/comparison. Actual publication,
// owner transitions and count idempotence require the real browser/Firebase gate.
void main() {
  test('retry classification uses codes and deadlines, never error wording',
      () {
    expect(
        firestoreErrorCode(FirebaseException(
            plugin: 'cloud_firestore', code: 'firestore/unavailable')),
        'unavailable');
    expect(
        firestoreErrorCode(FirebaseException(
            plugin: 'cloud_firestore', code: 'permission-denied')),
        'permission-denied');
    expect(
        firestoreErrorCode(TimeoutException('Delayed')), 'deadline-exceeded');
    expect(firestoreErrorCode(StateError('unavailable')), isNull);
  });
  Map<String, dynamic> source() => {
        '_conversationBinding': {
          'ownerUid': 'owner',
          'conversationId': 'original-conversation',
          'creationPending': true,
        },
        '_pendingChatMessages': <Map<String, dynamic>>[
          {
            'storageId': 'original-message',
            'text': 'Original reply',
            'isBot': true,
            'type': 0,
            'timestamp': 123456,
            'resultData': {
              'nested': [1, 2]
            },
            'options': [
              {'text': 'Choice', 'icon': 123, 'iconFontFamily': 'MaterialIcons'}
            ],
          }
        ],
      };

  PendingConversationPublication? parse(Map<String, dynamic> data,
          {String owner = 'owner', int epoch = 7}) =>
      PendingConversationPublication.fromLocal(
          ownerUid: owner, ownerEpoch: epoch, data: data);

  test('captures exact original source without retaining caller mutation', () {
    final data = source();
    final publication = parse(data)!;
    expect(publication.ownerUid, 'owner');
    expect(publication.conversationId, 'original-conversation');
    expect(publication.ownerEpoch, 7);
    expect(publication.creationPending, isTrue);
    final row = (data['_pendingChatMessages'] as List).single as Map;
    row['storageId'] = 'reassigned';
    ((row['resultData'] as Map)['nested'] as List).clear();
    publication.messages.single['text'] = 'Changed read result';
    expect(publication.messages.single['storageId'], 'original-message');
    expect(publication.messages.single['text'], 'Original reply');
    expect(publication.messages.single['resultData'], {
      'nested': [1, 2]
    });
    expect(
        (publication.messages.single['options'] as List).single['icon'], 123);
  });

  test(
      'signature distinguishes epochs and payloads while identical captures join',
      () {
    expect(parse(source())!.signature, parse(source())!.signature);
    expect(parse(source())!.signature,
        isNot(parse(source(), epoch: 8)!.signature));
    final changed = source();
    (changed['_pendingChatMessages'] as List).single['text'] =
        'Different reply';
    expect(parse(source())!.signature, isNot(parse(changed)!.signature));
  });

  test('foreign owner and legacy unbound sources cannot invent a cloud origin',
      () {
    expect(parse(source(), owner: 'other'), isNull);
    expect(parse(source()..remove('_conversationBinding')), isNull);
    final data = source();
    (data['_conversationBinding'] as Map)['conversationId'] = 'owner/foreign';
    expect(parse(data), isNull);
  });

  for (final key in ['storageId', 'timestamp', 'text', 'isBot', 'type']) {
    test('missing $key is rejected instead of regenerating source fields', () {
      final data = source();
      ((data['_pendingChatMessages'] as List).single as Map).remove(key);
      expect(() => parse(data), throwsFormatException);
    });
  }

  test('duplicate IDs and additional wire fields are rejected', () {
    final data = source();
    final rows = data['_pendingChatMessages'] as List;
    rows.add(Map<String, dynamic>.from(rows.single as Map));
    expect(() => parse(data), throwsFormatException);
    rows.removeLast();
    (rows.single as Map)['serverTimestamp'] = 'injected';
    expect(() => parse(data), throwsFormatException);
  });

  test('stored-source comparison accepts only the server timestamp addition',
      () {
    final row = parse(source())!.messages.single;
    ConversationFirebaseService.assertStoredPendingMessageMatches(
        row, {...row, 'serverTimestamp': 'server-only'});
    for (final changed in [
      {...row, 'text': 'Rewritten'},
      {...row, 'timestamp': 123457},
      {...row, 'storageId': 'reassigned'},
    ]) {
      expect(
          () => ConversationFirebaseService.assertStoredPendingMessageMatches(
              row, changed),
          throwsStateError);
    }
  });
}
