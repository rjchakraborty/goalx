import 'package:get_storage/get_storage.dart';

class GoalXKeyValueStore {
  final GetStorage _storage = GetStorage();

  static Future<void> initialize() async {
    await GetStorage.init();
  }

  dynamic read(String key) => _storage.read(key);
  bool containsKey(String key) => _storage.getKeys<Iterable<String>>().contains(key);

  Future<void> write(String key, dynamic value) => _storage.write(key, value);

  /// Stage one preference transition and await the native primary/backup flush.
  /// A failed flush is surfaced; callers must reconcile any partial disk write.
  Future<void> writeDurableBatch(Map<String, dynamic> values,
      {Iterable<String> removeKeys = const []}) async {
    final removals = removeKeys.toSet();
    if (removals.any(values.containsKey)) throw ArgumentError('Conflicting preference keys.');
    final writes = <Future<void>>[
      for (final key in removals) _storage.remove(key),
    ];
    for (final entry in values.entries) {
      _storage.writeInMemory(entry.key, entry.value);
    }
    writes.add(_storage.save());
    await Future.wait(writes);
  }

  Future<void> remove(String key) => _storage.remove(key);
}
