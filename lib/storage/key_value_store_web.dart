import 'dart:convert';

import 'package:web/web.dart' as web;

/// Synchronous browser storage used instead of GetStorage's event-queued web
/// initializer, which can stall before Flutter's first frame in Safari.
class GoalXKeyValueStore {
  GoalXKeyValueStore() {
    _values.addAll(_readStoredValues() ?? const <String, dynamic>{});
  }

  static const String _containerName = 'GetStorage';
  final Map<String, dynamic> _values = <String, dynamic>{};

  static Future<void> initialize() => Future<void>.value();

  dynamic read(String key) => _values[key];
  bool containsKey(String key) => _values.containsKey(key);

  Future<void> write(String key, dynamic value) async {
    final stored = _readStoredValues();
    final nextValues = Map<String, dynamic>.from(stored ?? _values);
    nextValues[key] = value;
    _values
      ..clear()
      ..addAll(nextValues);
    if (stored != null) _persist();
  }

  /// Strict operations require a real saved value, including on restricted
  /// browser profiles. Keep the legacy session-only write behaviour separate.
  Future<void> writeDurableBatch(Map<String, dynamic> values,
      {Iterable<String> removeKeys = const []}) async {
    final removals = removeKeys.toSet();
    if (removals.any(values.containsKey)) throw ArgumentError('Conflicting preference keys.');
    final nextValues = _readStoredValues(strict: true)!;
    for (final key in removals) {
      nextValues.remove(key);
    }
    nextValues.addAll(values);
    web.window.localStorage.setItem(_containerName, json.encode(nextValues));
    final stored = _readStoredValues(strict: true)!;
    for (final entry in values.entries) {
      if (json.encode(stored[entry.key]) != json.encode(entry.value) ||
          !stored.containsKey(entry.key)) {
        throw StateError('The preference could not be verified in browser storage.');
      }
    }
    if (removals.any(stored.containsKey)) {
      throw StateError('Removed preferences could not be verified in browser storage.');
    }
    _values
      ..clear()
      ..addAll(nextValues);
  }

  Future<void> remove(String key) async {
    final stored = _readStoredValues();
    final nextValues = Map<String, dynamic>.from(stored ?? _values);
    nextValues.remove(key);
    _values
      ..clear()
      ..addAll(nextValues);
    if (stored != null) _persist();
  }

  Map<String, dynamic>? _readStoredValues({bool strict = false}) {
    try {
      final raw = web.window.localStorage.getItem(_containerName);
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      final decoded = json.decode(raw);
      return decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    } catch (_) {
      if (strict) rethrow;
      return null;
    }
  }

  void _persist() {
    try {
      web.window.localStorage.setItem(_containerName, json.encode(_values));
    } catch (_) {
      // Safari private browsing or storage policy can deny persistence. Keep
      // the current session usable with the in-memory values above.
    }
  }
}
