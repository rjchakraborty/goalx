enum ChatbotActionType {
  createGoal,
  addTransaction,
  updateTransaction,
  createAccount,
  updateGoal,
  updatePreferences,
  updateAccount,
  deleteTransaction,
}

/// Keeps proposal identity tied to the persisted response, even when an earlier
/// item cannot be parsed. Display positions must never become receipt indices.
class IndexedChatbotAction {
  const IndexedChatbotAction(
      {required this.rawActionIndex, required this.action});

  final int rawActionIndex;
  final ChatbotAction action;

  static List<IndexedChatbotAction> parse(Object? raw) {
    if (raw is! List) return const [];
    final result = <IndexedChatbotAction>[];
    for (var index = 0; index < raw.length; index++) {
      final item = raw[index];
      if (item is! Map) continue;
      try {
        result.add(IndexedChatbotAction(
          rawActionIndex: index,
          action: ChatbotAction.fromJson(Map<String, dynamic>.from(item)),
        ));
      } on FormatException {
        // Retain the gap so a later valid action keeps its durable identity.
      } on TypeError {
        // Non-string map keys cannot represent a persisted action object.
      }
    }
    return List.unmodifiable(result);
  }
}

class ChatbotAction {
  const ChatbotAction({
    required this.type,
    required this.payload,
    this.title,
  });

  final ChatbotActionType type;
  final Map<String, dynamic> payload;
  final String? title;

  /// Presentation follows the executable kind, never a generated success claim.
  String get reviewLabel => switch (type) {
        ChatbotActionType.createGoal => 'Create goal',
        ChatbotActionType.createAccount => 'Create account',
        ChatbotActionType.addTransaction => 'Add transaction',
        ChatbotActionType.updateTransaction => 'Update transaction',
        ChatbotActionType.updateGoal => 'Update goal',
        ChatbotActionType.updatePreferences => 'Update settings',
        ChatbotActionType.updateAccount => 'Update account',
        ChatbotActionType.deleteTransaction => 'Remove activity',
      };

  String get proposalSummary {
    final name = switch (type) {
      ChatbotActionType.createGoal => payload['title'],
      ChatbotActionType.createAccount => payload['name'],
      _ => null,
    };
    return name is String && name.trim().isNotEmpty
        ? '$reviewLabel: ${name.trim()}'
        : reviewLabel;
  }

  String get typeName {
    switch (type) {
      case ChatbotActionType.updateAccount: return 'update_account';
      case ChatbotActionType.deleteTransaction: return 'delete_transaction';
      case ChatbotActionType.updatePreferences:
        return 'update_preferences';
      case ChatbotActionType.createGoal:
        return 'create_goal';
      case ChatbotActionType.addTransaction:
        return 'add_transaction';
      case ChatbotActionType.updateTransaction:
        return 'update_transaction';
      case ChatbotActionType.createAccount:
        return 'create_account';
      case ChatbotActionType.updateGoal:
        return 'update_goal';
    }
  }

  Map<String, dynamic> toJson() => {
        'type': typeName,
        if (title != null) 'title': title,
        'payload': payload,
      };

  static ChatbotActionType? _parseType(String raw) {
    switch (raw) {
      case 'update_account': return ChatbotActionType.updateAccount;
      case 'delete_transaction': return ChatbotActionType.deleteTransaction;
      case 'update_preferences':
        return ChatbotActionType.updatePreferences;
      case 'create_goal':
        return ChatbotActionType.createGoal;
      case 'add_transaction':
        return ChatbotActionType.addTransaction;
      case 'update_transaction':
        return ChatbotActionType.updateTransaction;
      case 'create_account':
        return ChatbotActionType.createAccount;
      case 'update_goal':
        return ChatbotActionType.updateGoal;
      default:
        return null;
    }
  }

  factory ChatbotAction.fromJson(Map<String, dynamic> json) {
    final rawType = (json['type'] ?? '').toString();
    final parsed = _parseType(rawType);
    if (parsed == null) {
      throw FormatException('Unknown action type: $rawType');
    }

    final payloadValue = json['payload'];
    final payload = payloadValue is Map
        ? Map<String, dynamic>.from(payloadValue)
        : <String, dynamic>{};

    return ChatbotAction(
      type: parsed,
      title: json['title']?.toString(),
      payload: payload,
    );
  }
}
