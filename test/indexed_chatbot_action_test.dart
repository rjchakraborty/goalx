import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/services/reviewed_action_receipt_store.dart';

void main() {
  test('proposal summaries use executable kinds and preserve stored payloads', () {
    const labels = {
      ChatbotActionType.createGoal: 'Create goal',
      ChatbotActionType.createAccount: 'Create account',
      ChatbotActionType.addTransaction: 'Add transaction',
      ChatbotActionType.updateTransaction: 'Update transaction',
      ChatbotActionType.updateGoal: 'Update goal',
      ChatbotActionType.updatePreferences: 'Update settings',
      ChatbotActionType.updateAccount: 'Update account',
      ChatbotActionType.deleteTransaction: 'Remove activity',
    };
    for (final entry in labels.entries) {
      final action = ChatbotAction(type: entry.key,
          title: 'I have saved everything', payload: const {});
      final before = action.toJson();
      expect(action.reviewLabel, entry.value);
      expect(action.proposalSummary, entry.value);
      expect(action.toJson(), before);
    }
    const goal = ChatbotAction(type: ChatbotActionType.createGoal,
        payload: {'title': ' Holiday ', 'targetAmount': 1000});
    const account = ChatbotAction(type: ChatbotActionType.createAccount,
        payload: {'name': '**Savings**', 'balance': 42});
    expect(goal.proposalSummary, 'Create goal: Holiday');
    expect(account.proposalSummary, 'Create account: **Savings**');
    expect(goal.payload['title'], ' Holiday ');
    expect(account.payload['balance'], 42);
  });

  const origin = ReviewedActionOrigin(
    ownerUid: 'owner',
    conversationId: 'conversation',
    messageStorageId: 'message',
  );
  const valid = {
    'type': 'create_account',
    'payload': {'name': 'Savings'}
  };

  test('malformed proposals preserve later raw receipt indices', () {
    final entries = IndexedChatbotAction.parse([
      {'type': 'unsupported'},
      null,
      valid,
      {7: 'invalid key'},
      valid,
    ]);
    expect(entries.map((entry) => entry.rawActionIndex), [2, 4]);
    expect(entries.map((entry) => entry.action.type),
        everyElement(ChatbotActionType.createAccount));
    expect(origin.operationId(entries.first.rawActionIndex),
        isNot(origin.operationId(0)));
    expect(origin.operationId(entries.first.rawActionIndex),
        isNot(origin.operationId(entries.last.rawActionIndex)));
    expect(() => entries.clear(), throwsUnsupportedError);
  });

  test('repeated persisted response parsing keeps operation identities', () {
    final raw = [false, valid];
    final first = IndexedChatbotAction.parse(raw).single;
    final reopened = IndexedChatbotAction.parse(raw).single;
    expect(origin.operationId(first.rawActionIndex),
        origin.operationId(reopened.rawActionIndex));
    expect(ReviewedActionReceiptStore.hashAction(first.action),
        ReviewedActionReceiptStore.hashAction(reopened.action));
  });

  test('missing or non-list actions expose no executable entries', () {
    for (final raw in [
      null,
      'actions',
      {'type': 'create_account'}
    ]) {
      expect(IndexedChatbotAction.parse(raw), isEmpty);
    }
  });
}
