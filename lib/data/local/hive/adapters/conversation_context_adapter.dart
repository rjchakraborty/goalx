import 'package:hive/hive.dart';
import 'package:goal_x/models/conversation_state.dart';

class ConversationContextAdapter extends TypeAdapter<ConversationContext> {
  ConversationContextAdapter();

  static const int typeIdValue = 4;

  @override
  int get typeId => typeIdValue;

  @override
  ConversationContext read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (var i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    final context = ConversationContext(
      userId: fields[2] as String? ?? '',
      currentState: ConversationState.values[(fields[3] as int? ?? 0)
          .clamp(0, ConversationState.values.length - 1)],
      uuid: fields[1] as String?,
      currentQuestionId: fields[4] as String?,
      collectedData: fields[5] as String? ?? '{}',
      title: fields[8] as String? ?? 'Untitled conversation',
      description: fields[9] as String? ?? '',
      initialTags: (fields[10] as List?)?.map((e) => e.toString()).toList(),
      transcript: fields[11] as String? ?? '[]',
      syncedWithVector: fields[12] as bool? ?? false,
      summaryHash: fields[13] as String?,
      lastOpenedAt: fields[14] as DateTime?,
      embeddingUpdatedAt: fields[15] as DateTime?,
      embeddingDocPath: fields[16] as String?,
      createdAt: fields[6] as DateTime?,
      updatedAt: fields[7] as DateTime?,
    );
    context.id = fields[0] as int? ?? 0;
    return context;
  }

  @override
  void write(BinaryWriter writer, ConversationContext obj) {
    writer
      ..writeByte(17)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.uuid)
      ..writeByte(2)
      ..write(obj.userId)
      ..writeByte(3)
      ..write(obj.currentStateIndex)
      ..writeByte(4)
      ..write(obj.currentQuestionId)
      ..writeByte(5)
      ..write(obj.collectedData)
      ..writeByte(6)
      ..write(obj.createdAt)
      ..writeByte(7)
      ..write(obj.updatedAt)
      ..writeByte(8)
      ..write(obj.title)
      ..writeByte(9)
      ..write(obj.description)
      ..writeByte(10)
      ..write(obj.tags)
      ..writeByte(11)
      ..write(obj.transcript)
      ..writeByte(12)
      ..write(obj.syncedWithVector)
      ..writeByte(13)
      ..write(obj.summaryHash)
      ..writeByte(14)
      ..write(obj.lastOpenedAt)
      ..writeByte(15)
      ..write(obj.embeddingUpdatedAt)
      ..writeByte(16)
      ..write(obj.embeddingDocPath);
  }
}
