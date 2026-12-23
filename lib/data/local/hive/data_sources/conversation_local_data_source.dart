import 'package:hive/hive.dart';
import 'package:goal_x/models/conversation_state.dart';
import 'package:goal_x/data/local/hive/data_sources/uuid_box_upsert.dart';

class ConversationLocalDataSource {
  ConversationLocalDataSource(this._box);

  final Box<ConversationContext> _box;
  Future<void>? _repairFuture;

  Future<void> _ensureLegacyRecordsRepaired() {
    return _repairFuture ??= repairUuidEntities<ConversationContext>(
      box: _box,
      uuidOf: (context) => context.uuid,
      idOf: (context) => context.id,
      setId: (context, id) => context.id = id,
      updatedAtOf: (context) => context.updatedAt,
    );
  }

  Future<List<ConversationContext>> fetchAll() async {
    await _ensureLegacyRecordsRepaired();
    return _box.values.toList();
  }

  Future<ConversationContext> upsert(ConversationContext context) async {
    await _ensureLegacyRecordsRepaired();
    await upsertUuidEntity<ConversationContext>(
      box: _box,
      entity: context,
      uuidOf: (item) => item.uuid,
      idOf: (item) => item.id,
      setId: (item, id) => item.id = id,
    );
    await _box.flush();
    return context;
  }

  Future<void> delete(int id) async {
    await _box.delete(id);
  }

  Future<void> clear() async {
    await _box.clear();
  }
}
