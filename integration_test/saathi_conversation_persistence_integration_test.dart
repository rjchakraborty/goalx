import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:goal_x/firebase_options.dart';
import 'package:goal_x/models/chat_message.dart';
import 'package:goal_x/modules/ai_chatbot/services/conversation_firebase_service.dart';
import 'package:goal_x/services/firebase_app_check_service.dart';

/// Explicit existing QA fixture only. No generation, record mutation or cleanup.
/// Run with `flutter test --no-uninstall` to preserve the QA app and its data.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const ownerHash = String.fromEnvironment('CHAT_QA_OWNER_HASH');
  const conversationId = String.fromEnvironment('CHAT_QA_CONVERSATION');
  const messageId = String.fromEnvironment('CHAT_QA_MESSAGE');

  testWidgets('real immutable source replay and legacy origin recovery',
      (tester) async {
    expect([ownerHash, conversationId, messageId].every((v) => v.isNotEmpty),
        isTrue,
        reason: 'An explicitly owned real QA source is required.');
    await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform);
    expect(Firebase.app().options.projectId,
        DefaultFirebaseOptions.currentPlatform.projectId);
    await FirebaseAppCheckService.activate();
    final user = await FirebaseAuth.instance.authStateChanges().first;
    expect(user != null && !user.isAnonymous, isTrue);
    expect(sha256.convert(utf8.encode(user!.uid)).toString().substring(0, 12),
        ownerHash);
    final firestore = FirebaseFirestore.instance;
    final parents =
        firestore.collection('users').doc(user.uid).collection('conversations');
    final parent = parents.doc(conversationId);
    const server = GetOptions(source: Source.server);
    final source = parent.collection('messages').doc(messageId);
    final before = (await source.get(server)).data()!;
    final original = ChatMessage.fromMap(before);
    expect(original.isBot, isTrue);
    expect(original.resultData?['reviewReceiptVersion'], 1);
    final beforeParent = (await parent.get(server)).data()!;
    final originalIds =
        (await parents.get(server)).docs.map((d) => d.id).toSet();
    final service = ConversationFirebaseService.instance;

    expect(await service.findReviewedConversation(user.uid, original),
        conversationId);
    // Two real concurrent retries read the existing immutable source. Neither
    // may attempt its prohibited update or increment the parent count.
    await Future.wait([
      service.addMessage(user.uid, conversationId, original),
      service.addMessage(user.uid, conversationId, original),
    ]);
    await expectLater(
        service.addMessage(user.uid, conversationId,
            original.copyWith(text: '${original.text} changed')),
        throwsStateError);
    final after = (await source.get(server)).data()!;
    expect(after, before);
    final afterParent = (await parent.get(server)).data()!;
    for (final key in ['userId', 'messageCount', 'appliedActionMessageIds']) {
      expect(afterParent[key], beforeParent[key], reason: key);
    }
    expect(
        (await parents.get(server)).docs.map((d) => d.id).toSet(), originalIds);
  });
}
