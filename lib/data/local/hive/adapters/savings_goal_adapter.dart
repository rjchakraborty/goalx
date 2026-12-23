import 'package:hive/hive.dart';
import 'package:goal_x/models/savings_goal.dart';

class SavingsGoalAdapter extends TypeAdapter<SavingsGoal> {
  SavingsGoalAdapter();

  static const int typeIdValue = 0;

  @override
  int get typeId => typeIdValue;

  @override
  SavingsGoal read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (var i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    final goal = SavingsGoal(
      title: fields[2] as String?,
      type: fields[3] as String?,
      targetAmount: (fields[4] as num?)?.toDouble() ?? 0,
      targetDate: fields[5] as DateTime?,
      priority: fields[6] as String?,
      uuid: fields[1] as String?,
      archived: fields[7] as bool? ?? false,
      completed: fields[8] as bool? ?? false,
      created_at: fields[9] as DateTime?,
      updated_at: fields[10] as DateTime?,
      deletedAt: fields[11] as DateTime?,
      schemaVersion: fields[12] as int? ?? 1,
      monthlyCommitment: (fields[13] as num?)?.toDouble(),
      checkInDay: fields[14] as int?,
      pulseStartedAt: fields[15] as DateTime?,
      pulsePaused: fields[16] as bool? ?? false,
      goalMode: fields[17] as String? ?? GoalMode.oneTime.name,
      cycleTargetAmount: (fields[18] as num?)?.toDouble(),
      overallTargetAmount: (fields[19] as num?)?.toDouble(),
      recurrenceFrequency: fields[20] as String?,
      recurrenceInterval: fields[21] as int? ?? 1,
      recurrenceAnchorDate: fields[22] as DateTime?,
      recurrenceEndType: fields[23] as String?,
      recurrenceEndDate: fields[24] as DateTime?,
      recurrenceCount: fields[25] as int?,
      fundingFrequency: fields[26] as String? ?? FundingFrequency.manual.name,
      carryForward: fields[27] as bool? ?? true,
      remindersMuted: fields[28] as bool? ?? false,
      scheduleVersion: fields[29] as int? ?? 1,
      stepUpPercent: (fields[30] as num?)?.toDouble(),
      stepUpIntervalMonths: fields[31] as int? ?? 12,
      stepUpAnchorDate: fields[32] as DateTime?,
    );
    goal.id = fields[0] as int? ?? 0;
    return goal;
  }

  @override
  void write(BinaryWriter writer, SavingsGoal obj) {
    writer
      ..writeByte(33)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.uuid)
      ..writeByte(2)
      ..write(obj.title)
      ..writeByte(3)
      ..write(obj.type)
      ..writeByte(4)
      ..write(obj.targetAmount)
      ..writeByte(5)
      ..write(obj.targetDate)
      ..writeByte(6)
      ..write(obj.priority)
      ..writeByte(7)
      ..write(obj.archived)
      ..writeByte(8)
      ..write(obj.completed)
      ..writeByte(9)
      ..write(obj.created_at)
      ..writeByte(10)
      ..write(obj.updated_at)
      ..writeByte(11)
      ..write(obj.deletedAt)
      ..writeByte(12)
      ..write(obj.schemaVersion)
      ..writeByte(13)
      ..write(obj.monthlyCommitment)
      ..writeByte(14)
      ..write(obj.checkInDay)
      ..writeByte(15)
      ..write(obj.pulseStartedAt)
      ..writeByte(16)
      ..write(obj.pulsePaused)
      ..writeByte(17)
      ..write(obj.goalMode)
      ..writeByte(18)
      ..write(obj.cycleTargetAmount)
      ..writeByte(19)
      ..write(obj.overallTargetAmount)
      ..writeByte(20)
      ..write(obj.recurrenceFrequency)
      ..writeByte(21)
      ..write(obj.recurrenceInterval)
      ..writeByte(22)
      ..write(obj.recurrenceAnchorDate)
      ..writeByte(23)
      ..write(obj.recurrenceEndType)
      ..writeByte(24)
      ..write(obj.recurrenceEndDate)
      ..writeByte(25)
      ..write(obj.recurrenceCount)
      ..writeByte(26)
      ..write(obj.fundingFrequency)
      ..writeByte(27)
      ..write(obj.carryForward)
      ..writeByte(28)
      ..write(obj.remindersMuted)
      ..writeByte(29)
      ..write(obj.scheduleVersion)
      ..writeByte(30)
      ..write(obj.stepUpPercent)
      ..writeByte(31)
      ..write(obj.stepUpIntervalMonths)
      ..writeByte(32)
      ..write(obj.stepUpAnchorDate);
  }
}
