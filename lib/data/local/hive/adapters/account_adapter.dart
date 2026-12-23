import 'package:hive/hive.dart';
import 'package:goal_x/models/account.dart';

class AccountAdapter extends TypeAdapter<Account> {
  AccountAdapter();

  static const int typeIdValue = 1;

  @override
  int get typeId => typeIdValue;

  @override
  Account read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (var i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    final account = Account(
      name: fields[2] as String? ?? '',
      accountType: fields[3] as String? ?? 'other',
      currentBalance: (fields[4] as num?)?.toDouble() ?? 0,
      uuid: fields[1] as String?,
      lockingPeriod: fields[5] as int?,
      maturityDate: fields[6] as DateTime?,
      schemeCode: fields[7] as String?,
      averageReturn: (fields[8] as num?)?.toDouble(),
      expenseRatio: (fields[9] as num?)?.toDouble(),
      interestRate: (fields[10] as num?)?.toDouble(),
      penalty: (fields[11] as num?)?.toDouble(),
      created_at: fields[12] as DateTime?,
      updated_at: fields[13] as DateTime?,
      goalAvailability:
          fields[14] as String? ?? GoalAvailability.availableNow.name,
      availableOn: fields[15] as DateTime?,
      note: fields[16] as String?,
      archived: fields[17] as bool? ?? false,
      deletedAt: fields[18] as DateTime?,
      schemaVersion: fields[19] as int? ?? 1,
      syncGeneration: fields[20] as String?,
    );
    account.id = fields[0] as int? ?? 0;
    return account;
  }

  @override
  void write(BinaryWriter writer, Account obj) {
    writer
      ..writeByte(21)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.uuid)
      ..writeByte(2)
      ..write(obj.name)
      ..writeByte(3)
      ..write(obj.accountType)
      ..writeByte(4)
      ..write(obj.currentBalance)
      ..writeByte(5)
      ..write(obj.lockingPeriod)
      ..writeByte(6)
      ..write(obj.maturityDate)
      ..writeByte(7)
      ..write(obj.schemeCode)
      ..writeByte(8)
      ..write(obj.averageReturn)
      ..writeByte(9)
      ..write(obj.expenseRatio)
      ..writeByte(10)
      ..write(obj.interestRate)
      ..writeByte(11)
      ..write(obj.penalty)
      ..writeByte(12)
      ..write(obj.created_at)
      ..writeByte(13)
      ..write(obj.updated_at)
      ..writeByte(14)
      ..write(obj.goalAvailability)
      ..writeByte(15)
      ..write(obj.availableOn)
      ..writeByte(16)
      ..write(obj.note)
      ..writeByte(17)
      ..write(obj.archived)
      ..writeByte(18)
      ..write(obj.deletedAt)
      ..writeByte(19)
      ..write(obj.schemaVersion)
      ..writeByte(20)
      ..write(obj.syncGeneration);
  }
}
