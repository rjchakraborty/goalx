import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/models/user_profile.dart';

class UserProfileAdapter extends TypeAdapter<UserProfile> {
  UserProfileAdapter();

  static const int typeIdValue = 3;

  @override
  int get typeId => typeIdValue;

  @override
  UserProfile read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{};
    for (var i = 0; i < numOfFields; i++) {
      fields[reader.readByte()] = reader.read();
    }
    final profile = UserProfile(
      firebaseUid: fields[1] as String? ?? '',
      name: fields[3] as String? ?? 'User',
      email: fields[4] as String?,
      photoUrl: fields[5] as String?,
      income: fields[6] as String? ?? '[]',
      expenses: fields[7] as String? ?? '[]',
      preferredCurrency: fields[8] as String? ?? 'USD',
      themePreference: ThemeMode.values[
          (fields[9] as int? ?? 0).clamp(0, ThemeMode.values.length - 1)],
      isAnonymous: fields[10] as bool? ?? false,
      linkedProviders: fields[11] as String? ?? '',
      createdAt: fields[12] as DateTime? ?? DateTime.now(),
      lastSignInAt: fields[13] as DateTime?,
      uuid: fields[2] as String?,
      updatedAt: fields[14] as DateTime?,
      lastSyncAt: fields[15] as DateTime?,
      needsSync: fields[16] as bool? ?? false,
      isDeleted: fields[17] as bool? ?? false,
    );
    profile.id = fields[0] as int? ?? 0;
    return profile;
  }

  @override
  void write(BinaryWriter writer, UserProfile obj) {
    writer
      ..writeByte(18)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.firebaseUid)
      ..writeByte(2)
      ..write(obj.uuid)
      ..writeByte(3)
      ..write(obj.name)
      ..writeByte(4)
      ..write(obj.email)
      ..writeByte(5)
      ..write(obj.photoUrl)
      ..writeByte(6)
      ..write(obj.income)
      ..writeByte(7)
      ..write(obj.expenses)
      ..writeByte(8)
      ..write(obj.preferredCurrency)
      ..writeByte(9)
      ..write(obj.themePreferenceIndex)
      ..writeByte(10)
      ..write(obj.isAnonymous)
      ..writeByte(11)
      ..write(obj.linkedProviders)
      ..writeByte(12)
      ..write(obj.createdAt)
      ..writeByte(13)
      ..write(obj.lastSignInAt)
      ..writeByte(14)
      ..write(obj.updatedAt)
      ..writeByte(15)
      ..write(obj.lastSyncAt)
      ..writeByte(16)
      ..write(obj.needsSync)
      ..writeByte(17)
      ..write(obj.isDeleted);
  }
}
