import 'package:goal_x/models/goal_occurrence.dart';
import 'package:hive/hive.dart';

class GoalOccurrenceAdapter extends TypeAdapter<GoalOccurrence> {
  static const int typeIdValue = 5;

  @override
  int get typeId => typeIdValue;

  @override
  GoalOccurrence read(BinaryReader reader) {
    final count = reader.readByte();
    final fields = <int, dynamic>{};
    for (var index = 0; index < count; index++) {
      fields[reader.readByte()] = reader.read();
    }
    return GoalOccurrence(
      id: fields[0] as int? ?? 0,
      uuid: fields[1] as String?,
      goalUuid: fields[2] as String? ?? '',
      cycleKey: fields[3] as String? ?? '',
      windowStart: fields[4] as DateTime,
      dueDate: fields[5] as DateTime,
      targetAmount: (fields[6] as num?)?.toDouble() ?? 0,
      status: fields[7] as String? ?? GoalOccurrenceStatus.open.name,
      fulfilledAmount: (fields[8] as num?)?.toDouble() ?? 0,
      fulfilledAt: fields[9] as DateTime?,
      note: fields[10] as String?,
      scheduleVersion: fields[11] as int? ?? 1,
      deletedAt: fields[12] as DateTime?,
      createdAt: fields[13] as DateTime?,
      updatedAt: fields[14] as DateTime?,
    );
  }

  @override
  void write(BinaryWriter writer, GoalOccurrence occurrence) {
    writer
      ..writeByte(15)
      ..writeByte(0)
      ..write(occurrence.id)
      ..writeByte(1)
      ..write(occurrence.uuid)
      ..writeByte(2)
      ..write(occurrence.goalUuid)
      ..writeByte(3)
      ..write(occurrence.cycleKey)
      ..writeByte(4)
      ..write(occurrence.windowStart)
      ..writeByte(5)
      ..write(occurrence.dueDate)
      ..writeByte(6)
      ..write(occurrence.targetAmount)
      ..writeByte(7)
      ..write(occurrence.status)
      ..writeByte(8)
      ..write(occurrence.fulfilledAmount)
      ..writeByte(9)
      ..write(occurrence.fulfilledAt)
      ..writeByte(10)
      ..write(occurrence.note)
      ..writeByte(11)
      ..write(occurrence.scheduleVersion)
      ..writeByte(12)
      ..write(occurrence.deletedAt)
      ..writeByte(13)
      ..write(occurrence.createdAt)
      ..writeByte(14)
      ..write(occurrence.updatedAt);
  }
}
