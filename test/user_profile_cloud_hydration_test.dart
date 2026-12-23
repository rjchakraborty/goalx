import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/data_sources/user_profile_local_data_source.dart';
import 'package:goal_x/models/user_profile.dart';

void main() {
  test('cloud profile replaces a stale local UUID without duplicating an owner',
      () async {
    final directory = await Directory.systemTemp.createTemp('goalx-profile-');
    final boxName = 'profile_${DateTime.now().microsecondsSinceEpoch}';
    Hive.init(directory.path);
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
    final box = await Hive.openBox<UserProfile>(boxName);
    try {
      final source = UserProfileLocalDataSource(box);
      await source.upsert(_profile('owner', 'local-uuid', ''),
          bumpTimestamp: false);
      await source.upsert(_profile('other', 'other-uuid', 'Other'),
          bumpTimestamp: false);

      await source.upsertRemote(_profile('owner', 'cloud-uuid', 'Ada'));

      final all = await source.fetchAll();
      expect(all, hasLength(2));
      final owner = all.singleWhere((item) => item.firebaseUid == 'owner');
      expect(owner.uuid, 'cloud-uuid');
      expect(owner.name, 'Ada');
      expect(
          all.singleWhere((item) => item.firebaseUid == 'other').name, 'Other');

      final committed = owner.copyWith(name: 'Ada', needsSync: true);
      await source.upsert(committed, bumpTimestamp: false);
      final newerEdit = committed.copyWith(name: 'Grace', needsSync: true);
      await source.upsert(newerEdit, bumpTimestamp: false);

      expect(await source.markSyncedIfUnchanged(committed), isFalse);
      expect((await source.getByFirebaseUid('owner'))!.name, 'Grace');
      expect((await source.getByFirebaseUid('owner'))!.needsSync, isTrue);
      expect(await source.markSyncedIfUnchanged(newerEdit), isTrue);
      expect((await source.getByFirebaseUid('owner'))!.needsSync, isFalse);
    } finally {
      await box.close();
      await Hive.deleteBoxFromDisk(boxName);
      await directory.delete(recursive: true);
    }
  });
}

UserProfile _profile(String owner, String uuid, String name) => UserProfile(
      firebaseUid: owner,
      uuid: uuid,
      name: name,
      preferredCurrency: 'USD',
      createdAt: DateTime.utc(2026),
    );
