import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/services/form_draft_store.dart';

void main() {
  test('draft is isolated by profile and form type', () async {
    final storage = _MemoryDraftStorage();
    final store = FormDraftStore(
      storage: storage,
      clock: () => DateTime.utc(2026, 7, 15, 10),
    );

    await store.save(
      profileKey: 'user-a',
      type: FormDraftType.accountCreation,
      fields: const {'name': 'Emergency cash', 'amount': '45k'},
    );

    expect(
      (await store.restore(
        profileKey: 'user-a',
        type: FormDraftType.accountCreation,
      ))
          ?.fields['name'],
      'Emergency cash',
    );
    expect(
      await store.restore(
        profileKey: 'user-b',
        type: FormDraftType.accountCreation,
      ),
      isNull,
    );
    expect(
      await store.restore(
        profileKey: 'user-a',
        type: FormDraftType.goalCreation,
      ),
      isNull,
    );
  });

  test('expired draft is removed after 24 hours', () async {
    final storage = _MemoryDraftStorage();
    var now = DateTime.utc(2026, 7, 15, 10);
    final store = FormDraftStore(storage: storage, clock: () => now);

    await store.save(
      profileKey: 'user-a',
      type: FormDraftType.goalCreation,
      fields: const {'title': 'Trip'},
    );
    now = now.add(const Duration(hours: 24, seconds: 1));

    expect(
      await store.restore(
        profileKey: 'user-a',
        type: FormDraftType.goalCreation,
      ),
      isNull,
    );
    expect(storage.values, isEmpty);
  });

  test('conversation and credential fields are rejected', () async {
    final store = FormDraftStore(storage: _MemoryDraftStorage());

    expect(
      () => store.save(
        profileKey: 'user-a',
        type: FormDraftType.accountCreation,
        fields: const {'rawMessage': 'secret'},
      ),
      throwsArgumentError,
    );
    expect(
      () => store.save(
        profileKey: 'user-a',
        type: FormDraftType.accountCreation,
        fields: const {'password': 'secret'},
      ),
      throwsArgumentError,
    );
  });

  test('clearAll removes every form for one profile only', () async {
    final storage = _MemoryDraftStorage();
    final store = FormDraftStore(storage: storage);
    for (final type in FormDraftType.values) {
      await store.save(
        profileKey: 'user-a',
        type: type,
        fields: const {'value': 'draft'},
      );
      await store.save(
        profileKey: 'user-b',
        type: type,
        fields: const {'value': 'keep'},
      );
    }

    await store.clearAll('user-a');

    for (final type in FormDraftType.values) {
      expect(
        await store.restore(profileKey: 'user-a', type: type),
        isNull,
      );
      expect(
        (await store.restore(profileKey: 'user-b', type: type))
            ?.fields['value'],
        'keep',
      );
    }
  });
}

class _MemoryDraftStorage implements FormDraftStorage {
  final Map<String, Object> values = {};

  @override
  T? read<T>(String key) => values[key] as T?;

  @override
  Future<void> remove(String key) async {
    values.remove(key);
  }

  @override
  Future<void> write(String key, Object value) async {
    values[key] = value;
  }
}
