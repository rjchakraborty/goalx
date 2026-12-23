import 'package:hive/hive.dart';
import 'package:goal_x/models/account_transaction.dart';

class AccountTransactionAdapter extends TypeAdapter<AccountTransaction> {
  AccountTransactionAdapter();

  static const int typeIdValue = 2;

  @override
  int get typeId => typeIdValue;

  @override
  AccountTransaction read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (var i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    final transaction = AccountTransaction(
      id: fields[0] as int? ?? 0,
      accountId: fields[2] as int? ?? 0,
      accountUuid: fields[3] as String? ?? '',
      accountName: fields[4] as String?,
      amount: (fields[5] as num?)?.toDouble() ?? 0,
      date: fields[6] as DateTime? ?? DateTime.now(),
      type: fields[7] as String? ?? 'credit',
      note: fields[8] as String?,
      goalOccurrenceKey: fields[14] as String?,
      goalUuid: fields[9] as String? ?? '',
      uuid: fields[1] as String?,
      created_at: fields[10] as DateTime?,
      updated_at: fields[11] as DateTime?,
      deletedAt: fields[12] as DateTime?,
      schemaVersion: fields[13] as int? ?? 1,
    );
    return transaction;
  }

  @override
  void write(BinaryWriter writer, AccountTransaction obj) {
    writer
      ..writeByte(15)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.uuid)
      ..writeByte(2)
      ..write(obj.accountId)
      ..writeByte(3)
      ..write(obj.accountUuid)
      ..writeByte(4)
      ..write(obj.accountName)
      ..writeByte(5)
      ..write(obj.amount)
      ..writeByte(6)
      ..write(obj.date)
      ..writeByte(7)
      ..write(obj.type)
      ..writeByte(8)
      ..write(obj.note)
      ..writeByte(9)
      ..write(obj.goalUuid)
      ..writeByte(10)
      ..write(obj.created_at)
      ..writeByte(11)
      ..write(obj.updated_at)
      ..writeByte(12)
      ..write(obj.deletedAt)
      ..writeByte(13)
      ..write(obj.schemaVersion)
      ..writeByte(14)
      ..write(obj.goalOccurrenceKey);
  }
}
