import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_journal_bank.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_turn.dart';

SaraToolTurn journal(String conversation, {String owner = 'owner'}) =>
    SaraToolTurn.start(
        ownerUid: owner,
        conversationId: conversation,
        sourceKey: 'source-$conversation',
        snapshotRevision: 'a' * 64,
        asOf: DateTime(2026, 10, 21),
        initialPrompt: 'Private prompt for $conversation');

void main() {
  test(
      'local bank keeps distinct conversations and migrates the current journal',
      () {
    final a = journal('a');
    final bank = SaraToolJournalBank.fromLocal(null,
            ownerUid: 'owner', legacyTurn: a.toJson())
        .withTurn(journal('b'));
    final restored = SaraToolJournalBank.fromLocal(
        jsonDecode(jsonEncode(bank.toJson())),
        ownerUid: 'owner');
    expect(restored.forConversation('a')!.sourceKey, 'source-a');
    expect(restored.forConversation('b')!.sourceKey, 'source-b');
    expect(restored.forConversation('foreign'), isNull);
  });

  test('owner collisions and malformed banks cannot confer recovery authority',
      () {
    final bank = SaraToolJournalBank.fromLocal(null, ownerUid: 'owner')
        .withTurn(journal('a'));
    expect(
        () => SaraToolJournalBank.fromLocal(bank.toJson(), ownerUid: 'other'),
        throwsFormatException);
    expect(() => bank.withTurn(journal('b', owner: 'other')),
        throwsFormatException);
    expect(
        () => SaraToolJournalBank.fromLocal({...bank.toJson(), 'extra': true},
            ownerUid: 'owner'),
        throwsFormatException);
    expect(
        () => SaraToolJournalBank.fromLocal({
              ...bank.toJson(),
              'turns': [journal('a').toJson(), journal('a').toJson()]
            }, ownerUid: 'owner'),
        throwsFormatException);
  });

  test('bounded recent retention never evicts a pending paid turn', () {
    var bank = SaraToolJournalBank.fromLocal(null, ownerUid: 'owner')
        .withTurn(journal('old'));
    for (var index = 0; index < 12; index++) {
      bank = bank.withTurn(journal('chat-$index'),
          protectedSourceKeys: {'source-old:tool:1'});
    }
    expect(bank.forConversation('old'), isNotNull);
    expect((bank.toJson()['turns'] as List).length,
        SaraToolJournalBank.recentLimit);
    expect(bank.forConversation('chat-11'), isNotNull);
    expect(bank.forConversation('chat-0'), isNull);
    expect(SaraToolJournalBank.sourceBelongs('source-a', 'source-a:tool:01'),
        false);
    expect(SaraToolJournalBank.sourceBelongs('source-a', 'source-ab'), false);
  });

  test('explicit deletion removes only that conversation journal', () {
    final bank = SaraToolJournalBank.fromLocal(null, ownerUid: 'owner')
        .withTurn(journal('a'))
        .withTurn(journal('b'));
    final removed = bank.withoutConversation('a');
    expect(removed.forConversation('a'), isNull);
    expect(removed.forConversation('b'), isNotNull);
    expect(bank.forConversation('a'), isNotNull);
  });

  test(
      'excess protected journals fail instead of silently dropping pending work',
      () {
    var bank = SaraToolJournalBank.fromLocal(null, ownerUid: 'owner');
    final pending = <String>{};
    for (var index = 0; index < SaraToolJournalBank.maximumEntries; index++) {
      final turn = journal('pending-$index');
      pending.add('${turn.sourceKey}:tool:2');
      bank = bank.withTurn(turn, protectedSourceKeys: pending);
    }
    final before = jsonEncode(bank.toJson());
    expect(
        () =>
            bank.withTurn(journal('over-limit'), protectedSourceKeys: pending),
        throwsFormatException);
    expect(jsonEncode(bank.toJson()), before);
    expect(bank.forConversation('pending-0'), isNotNull);
  });
}
