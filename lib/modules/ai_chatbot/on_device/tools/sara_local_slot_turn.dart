import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';

/// Durable local state for an in-progress programmatic slot-filling dialogue.
class SaraLocalSlotTurn {
  const SaraLocalSlotTurn({
    required this.actionType,
    required this.collectedSlots,
    required this.pendingField,
    required this.sourceKey,
    required this.updatedAtIso,
  });

  final ChatbotActionType actionType;
  final Map<String, dynamic> collectedSlots;
  final String pendingField;
  final String sourceKey;
  final String updatedAtIso;

  SaraLocalSlotTurn copyWith({
    ChatbotActionType? actionType,
    Map<String, dynamic>? collectedSlots,
    String? pendingField,
    String? sourceKey,
    String? updatedAtIso,
  }) =>
      SaraLocalSlotTurn(
        actionType: actionType ?? this.actionType,
        collectedSlots: collectedSlots ?? this.collectedSlots,
        pendingField: pendingField ?? this.pendingField,
        sourceKey: sourceKey ?? this.sourceKey,
        updatedAtIso: updatedAtIso ?? this.updatedAtIso,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'actionType': actionType.name,
        'collectedSlots': collectedSlots,
        'pendingField': pendingField,
        'sourceKey': sourceKey,
        'updatedAtIso': updatedAtIso,
      };

  factory SaraLocalSlotTurn.fromJson(Map<String, dynamic> json) {
    final typeName = (json['actionType'] ?? '').toString();
    final actionType = ChatbotActionType.values.firstWhere(
      (value) => value.name == typeName,
      orElse: () => throw FormatException('Unknown actionType: $typeName'),
    );
    final slots = json['collectedSlots'] is Map
        ? Map<String, dynamic>.from(json['collectedSlots'] as Map)
        : <String, dynamic>{};
    return SaraLocalSlotTurn(
      actionType: actionType,
      collectedSlots: slots,
      pendingField: (json['pendingField'] ?? '').toString(),
      sourceKey: (json['sourceKey'] ?? '').toString(),
      updatedAtIso: (json['updatedAtIso'] ?? '').toString(),
    );
  }
}
