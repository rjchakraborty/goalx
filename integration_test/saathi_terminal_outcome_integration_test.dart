import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';
import 'package:goal_x/services/saathi_callable_client.dart';

/// Real SDK persistence gate for an already failed, owned QA request.
/// This does not generate content or simulate the pending-request UI flow.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const owner = String.fromEnvironment('TERMINAL_QA_OWNER');
  const requestId = String.fromEnvironment('TERMINAL_QA_REQUEST');
  const conversationId = String.fromEnvironment('TERMINAL_QA_CONVERSATION');
  const sourceId = String.fromEnvironment('TERMINAL_QA_SOURCE');

  testWidgets(
      'real charged outcome persists exactly once with immutable origin',
      (tester) async {
    expect(
        [owner, requestId, conversationId, sourceId].every((v) => v.isNotEmpty),
        isTrue,
        reason: 'Explicit owned real-request fixture required.');
    await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform);
    await FirebaseAppCheckService.activate();
    final user = await FirebaseAuth.instance.authStateChanges().first;
    expect(user?.uid == owner && user?.isAnonymous == false, isTrue,
        reason: 'Existing signed-in QA owner required; no auth substitute.');
    final client = SaathiCallableClient.instance;
    final recovered = await client.recover(requestId, expectedUid: owner);
    expect(recovered.status, 'failed');
    expect(recovered.creditsSpent, 5);
    final firestore = FirebaseFirestore.instance;
    final userRef = firestore.collection('users').doc(owner);
    final dayRef =
        userRef.collection('saathi_allowance_days').doc(recovered.dayKey);
    await expectLater(dayRef.get(const GetOptions(source: Source.server)),
        throwsA(isA<FirebaseException>().having(
            (error) => error.code, 'code', 'permission-denied')));
    final dayBefore = await client.getAllowance();
    final conversation =
        userRef.collection('conversations').doc(conversationId);
    final parentBefore =
        (await conversation.get(const GetOptions(source: Source.server)))
            .data()!;
    final source = ChatMessage.fromMap((await conversation
            .collection('messages')
            .doc(sourceId)
            .get(const GetOptions(source: Source.server)))
        .data()!);
    expect(source.isBot, isFalse);
    final service = ConversationFirebaseService.instance;
    final expected = ConversationFirebaseService.terminalRequestOutcome(
      ownerUid: owner,
      sourceMessageId: sourceId,
      requestId: requestId,
      status: recovered.status,
      dayKey: recovered.dayKey!,
      creditsSpent: 5,
    );
    final existed = (await conversation
            .collection('messages')
            .doc(expected.storageId)
            .get(const GetOptions(source: Source.server)))
        .exists;
    Future<ChatMessage> record(
            {ChatMessage? suppliedSource, int credits = 5}) =>
        service.recordTerminalRequestOutcome(
          ownerUid: owner,
          conversationId: conversationId,
          sourceMessage: suppliedSource ?? source,
          requestId: requestId,
          status: recovered.status,
          dayKey: recovered.dayKey!,
          creditsSpent: credits,
        );
    final first = await record();
    final replay = await record();
    expect(replay.storageId, first.storageId);
    final stored = (await conversation
            .collection('messages')
            .doc(first.storageId)
            .get(const GetOptions(source: Source.server)))
        .data()!;
    ConversationFirebaseService.assertTerminalOutcomeMatches(first, stored);
    await expectLater(
        record(suppliedSource: source.copyWith(text: '${source.text} changed')),
        throwsStateError);
    await expectLater(record(credits: 3), throwsStateError);
    final parentAfter =
        (await conversation.get(const GetOptions(source: Source.server)))
            .data()!;
    expect(parentAfter['messageCount'],
        (parentBefore['messageCount'] as num) + (existed ? 0 : 1));
    final dayAfter = await client.getAllowance();
    expect(dayAfter.dayKey, dayBefore.dayKey);
    expect(dayAfter.spent, dayBefore.spent);
    expect(dayAfter.reserved, dayBefore.reserved);
    expect(dayAfter.remaining, dayBefore.remaining,
        reason: 'Persistence must not charge again.');
    final usage = (await userRef
            .collection('saathi_usage_ledger')
            .doc(requestId)
            .get(const GetOptions(source: Source.server)))
        .data()!;
    expect(usage['creditsSpent'], 5);
    expect(stored['resultData']['actions'], isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
