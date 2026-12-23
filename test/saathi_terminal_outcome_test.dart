import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';

void main() {
  const requestId = '11111111-1111-4111-8111-111111111111';
  ChatMessage outcome(
          {String owner = 'owner',
          String source = 'source',
          String status = 'failed',
          int credits = 5}) =>
      ConversationFirebaseService.terminalRequestOutcome(
        ownerUid: owner,
        sourceMessageId: source,
        requestId: requestId,
        status: status,
        dayKey: '2026-10-09',
        creditsSpent: credits,
      );

  test('retry and reconstructed history retain one outcome identity', () {
    final first = outcome();
    final retry = outcome();
    expect(retry.storageId, first.storageId);
    final restored = ChatMessage.fromMap(first.toMap());
    ConversationFirebaseService.assertTerminalOutcomeMatches(
        retry, restored.toMap());
    expect(restored.resultData?['sourceMessageId'], 'source');
    expect(restored.resultData?['creditsSpent'], 5);
    expect(restored.resultData?.containsKey('actions'), false);
  });

  test('another owner cannot share the same deterministic message identity',
      () {
    expect(outcome(owner: 'other').storageId, isNot(outcome().storageId));
  });

  test('replay refuses a changed source, charge, status or executable payload',
      () {
    final original = outcome();
    for (final changed in [
      outcome(source: 'other'),
      outcome(credits: 3),
      outcome(status: 'expired')
    ]) {
      expect(
          () => ConversationFirebaseService.assertTerminalOutcomeMatches(
              changed, original.toMap()),
          throwsStateError);
    }
    final altered = original.toMap();
    altered['resultData'] = {...original.resultData!, 'actions': <dynamic>[]};
    expect(
        () => ConversationFirebaseService.assertTerminalOutcomeMatches(
            original, altered),
        throwsStateError);
  });

  test('expired content has a durable charge explanation without actions', () {
    final expired = outcome(status: 'expired');
    expect(expired.text, contains('expired after using 5 credits'));
    expect(expired.text, contains('content is no longer available'));
    expect(expired.resultData?['saathiRequestStatus'], 'expired');
  });

  test(
      'pending, completed, or zero-charge input cannot create charged feedback',
      () {
    for (final status in ['pending', 'completed', 'refunded']) {
      expect(() => outcome(status: status), throwsStateError);
    }
    expect(() => outcome(credits: 0), throwsStateError);
  });
}
