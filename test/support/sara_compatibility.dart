import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

const saraCompatibilityManifest =
    'test/contracts/sara_feature_compatibility.json';

/// Product QA contract, shared by regression tests and phone smoke preflight.
/// Fingerprints require an explicit compatibility review, not automatic blessing.
class SaraCompatibility {
  SaraCompatibility(this.root, this.manifest);
  final Directory root;
  final Map<String, dynamic> manifest;

  static SaraCompatibility load(Directory root) => SaraCompatibility(
      root,
      jsonDecode(File('${root.path}/$saraCompatibilityManifest')
          .readAsStringSync()) as Map<String, dynamic>);

  List<Map<String, dynamic>> get features =>
      (manifest['features'] as List).cast<Map<String, dynamic>>();

  File file(String path) => File('${root.path}/$path');

  String fingerprint(Iterable<String> paths) {
    final sorted = paths.toList()..sort();
    return sha256
        .convert(utf8.encode(sorted
            .map((path) =>
                '$path\u0000${sha256.convert(file(path).readAsBytesSync())}\n')
            .join()))
        .toString();
  }

  Set<String> inventory() {
    final result = <String>{
      ...(manifest['configurationSources'] as List? ?? []).cast<String>()
    };
    for (final scope in (manifest['inventory'] as List).cast<Map>()) {
      final directory = Directory('${root.path}/${scope['root']}');
      if (!directory.existsSync()) {
        throw FormatException('Missing inventory root: ${scope['root']}');
      }
      final extensions = (scope['extensions'] as List).cast<String>();
      for (final entry
          in directory.listSync(recursive: true, followLinks: false)) {
        if (entry is File && extensions.any(entry.path.endsWith)) {
          result.add(
              entry.path.substring(root.path.length + 1).replaceAll('\\', '/'));
        }
      }
    }
    return result;
  }

  List<String> validate() {
    final errors = <String>[];
    if (manifest['version'] != 1) {
      errors.add('Unsupported compatibility manifest version');
    }
    final owned = <String>{};
    final ids = <String>{};
    final mapped = {
      for (final key in ['tools', 'actions', 'destinations']) key: <String>{}
    };
    for (final feature in features) {
      final id = feature['id'] as String;
      if (!ids.add(id)) errors.add('Duplicate feature: $id');
      for (final key in ['review', 'boundary']) {
        if ((feature[key] as String? ?? '').trim().isEmpty) {
          errors.add('$id: missing $key');
        }
      }
      final sources = (feature['sources'] as List).cast<String>();
      if (sources.isEmpty) errors.add('$id: no app sources');
      var allPresent = true;
      for (final path in sources) {
        if (!owned.add(path)) errors.add('Multiply mapped source: $path');
        if (!_safe(path) || !file(path).existsSync()) {
          errors.add('$id: missing/unsafe source: $path');
          allPresent = false;
        }
      }
      if (allPresent) {
        final actual = fingerprint(sources);
        if (actual != feature['reviewedSourceSha256']) {
          errors.add(
              '$id: app source changed; review tools, fields, help, navigation, '
              'tests and native checks. Current fingerprint: $actual');
        }
      }
      for (final key in ['tests', 'smokeFlows']) {
        final paths = (feature[key] as List).cast<String>();
        if (paths.isEmpty) errors.add('$id: no $key mapping');
        for (final path in paths) {
          if (!_safe(path) || !file(path).existsSync()) {
            errors.add('$id: missing $key file: $path');
          }
        }
      }
      if ((feature['nativeChecks'] as List).isEmpty) {
        errors.add('$id: no native acceptance checks');
      }
      for (final key in mapped.keys) {
        final names = (feature[key] as List? ?? []).cast<String>();
        mapped[key]!.addAll(names);
        final allowed = (manifest[key] as List? ?? []).cast<String>();
        for (final name in names) {
          if (!allowed.contains(name)) {
            errors.add('$id: unknown $key mapping: $name');
          }
        }
      }
    }
    for (final key in mapped.keys) {
      final missing = (manifest[key] as List? ?? [])
          .cast<String>()
          .toSet()
          .difference(mapped[key]!);
      if (missing.isNotEmpty) {
        errors.add('Unowned $key mappings: ${missing.join(', ')}');
      }
    }
    final current = inventory();
    for (final path in current.difference(owned)) {
      errors.add(
          'Unmapped app source: $path. Add an explicit feature/Sara boundary.');
    }
    for (final path in owned.difference(current)) {
      errors.add('Mapped source outside inventory: $path');
    }
    return errors;
  }

  List<String> get tests => (<String>{
        'test/sara_feature_compatibility_test.dart',
        for (final feature in features)
          ...(feature['tests'] as List).cast<String>(),
      }.toList()
        ..sort());

  static bool _safe(String path) =>
      !path.startsWith('/') &&
      !path.split('/').contains('..') &&
      !path.contains('\\');
}
