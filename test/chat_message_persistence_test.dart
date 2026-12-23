import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/chat_message.dart';

void main() {
  test('message storage ID and action state survive map round trip', () {
    final message = ChatMessage(
      storageId: 'message-123',
      text: 'Goal proposed',
      isBot: true,
      resultData: {
        'actions': [
          {
            'type': 'create_goal',
            'payload': {'title': 'Emergency Fund'},
          },
        ],
        'actionsApplied': true,
      },
    );

    final restored = ChatMessage.fromMap(message.toMap());

    expect(restored.storageId, 'message-123');
    expect(restored.resultData?['actionsApplied'], isTrue);
    expect(restored.resultData?['actions'], hasLength(1));
  });

  test('copyWith retains stable storage ID', () {
    final message = ChatMessage(
      storageId: 'message-456',
      text: 'Goal proposed',
      isBot: true,
    );

    expect(
      message.copyWith(resultData: {'actionsApplied': true}).storageId,
      'message-456',
    );
  });
}
