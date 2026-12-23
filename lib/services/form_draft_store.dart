import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:get/get.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/storage/storage_manager.dart';

enum FormDraftType {
  accountCreation,
  goalCreation,
  transactionCreation,
}

class FormDraft {
  const FormDraft({required this.savedAt, required this.fields});

  final DateTime savedAt;
  final Map<String, Object?> fields;
}

abstract interface class FormDraftStorage {
  T? read<T>(String key);

  Future<void> write(String key, Object value);

  Future<void> remove(String key);
}

class StorageManagerFormDraftStorage implements FormDraftStorage {
  StorageManagerFormDraftStorage([StorageManager? storage])
      : _storage = storage ?? StorageManager();

  final StorageManager _storage;

  @override
  T? read<T>(String key) => _storage.readData<T>(key);

  @override
  Future<void> remove(String key) => _storage.removeData(key);

  @override
  Future<void> write(String key, Object value) =>
      _storage.writeData(key, value);
}

class FormDraftStore {
  FormDraftStore({
    FormDraftStorage? storage,
    DateTime Function()? clock,
    this.ttl = const Duration(hours: 24),
  })  : _storage = storage ?? StorageManagerFormDraftStorage(),
        _clock = clock ?? DateTime.now;

  static final FormDraftStore instance = FormDraftStore();

  static const String _keyPrefix = 'goalx_form_draft_v1';
  static const Set<String> _blockedFieldTerms = {
    'credential',
    'message',
    'password',
    'token',
    'transcript',
  };

  final FormDraftStorage _storage;
  final DateTime Function() _clock;
  final Duration ttl;

  Future<void> save({
    required String profileKey,
    required FormDraftType type,
    required Map<String, Object?> fields,
  }) async {
    final sanitized = _sanitize(fields);
    final key = _key(profileKey, type);
    if (_isEmpty(sanitized)) {
      await _safeRemove(key);
      return;
    }

    try {
      await _storage.write(key, <String, Object>{
        'savedAt': _clock().toUtc().toIso8601String(),
        'fields': sanitized,
      });
    } catch (_) {
      // Draft recovery is best-effort and must never block a form.
    }
  }

  Future<FormDraft?> restore({
    required String profileKey,
    required FormDraftType type,
  }) async {
    final key = _key(profileKey, type);
    try {
      final raw = _storage.read<Object?>(key);
      if (raw is! Map) return null;
      final savedAt = DateTime.tryParse(raw['savedAt']?.toString() ?? '');
      final rawFields = raw['fields'];
      if (savedAt == null || rawFields is! Map) {
        await _safeRemove(key);
        return null;
      }

      final age = _clock().toUtc().difference(savedAt.toUtc());
      if (age > ttl) {
        await _safeRemove(key);
        return null;
      }

      final fields = <String, Object?>{};
      for (final entry in rawFields.entries) {
        if (entry.key is! String) continue;
        final value = entry.value;
        if (value == null || value is String || value is num || value is bool) {
          fields[entry.key as String] = value;
        }
      }
      if (_isEmpty(fields)) return null;
      return FormDraft(savedAt: savedAt, fields: fields);
    } catch (_) {
      return null;
    }
  }

  Future<void> clear({
    required String profileKey,
    required FormDraftType type,
  }) =>
      _safeRemove(_key(profileKey, type));

  Future<void> clearAll(String profileKey) async {
    for (final type in FormDraftType.values) {
      await clear(profileKey: profileKey, type: type);
    }
  }

  static String currentProfileKey() {
    if (Get.isRegistered<FirebaseController>()) {
      return FirebaseController.to.firebaseUser.value?.uid ?? 'guest';
    }
    return 'guest';
  }

  Map<String, Object?> _sanitize(Map<String, Object?> fields) {
    final sanitized = <String, Object?>{};
    for (final entry in fields.entries) {
      final normalizedKey = entry.key.trim();
      if (normalizedKey.isEmpty || normalizedKey.length > 64) {
        throw ArgumentError.value(entry.key, 'fields', 'Invalid draft key');
      }
      final lowerKey = normalizedKey.toLowerCase();
      if (_blockedFieldTerms.any(lowerKey.contains)) {
        throw ArgumentError.value(
          entry.key,
          'fields',
          'Sensitive conversation or credential fields are not allowed',
        );
      }

      final value = entry.value;
      if (value is String) {
        sanitized[normalizedKey] =
            value.length <= 500 ? value : value.substring(0, 500);
      } else if (value == null || value is num || value is bool) {
        sanitized[normalizedKey] = value;
      } else {
        throw ArgumentError.value(value, normalizedKey, 'Unsupported value');
      }
    }
    return sanitized;
  }

  bool _isEmpty(Map<String, Object?> fields) => fields.values.every(
        (value) => value == null || (value is String && value.trim().isEmpty),
      );

  String _key(String profileKey, FormDraftType type) {
    final normalized = profileKey.trim().isEmpty ? 'guest' : profileKey.trim();
    final profileHash = sha256.convert(utf8.encode(normalized)).toString();
    return '$_keyPrefix.$profileHash.${type.name}';
  }

  Future<void> _safeRemove(String key) async {
    try {
      await _storage.remove(key);
    } catch (_) {
      // Draft recovery is best-effort and must never block a form.
    }
  }
}
