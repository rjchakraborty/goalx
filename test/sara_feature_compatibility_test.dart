import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/modules/ai_chatbot/models/chatbot_action.dart';
import 'package:goal_x/modules/ai_chatbot/models/sara_tool_contract.dart';
import 'package:goal_x/modules/ai_chatbot/services/sara_app_help.dart';
import 'support/sara_compatibility.dart';

void main() {
  final contract = SaraCompatibility.load(Directory.current);
  test('every current app source has a reviewed Sara compatibility mapping',
      () {
    expect(contract.validate(), isEmpty,
        reason: 'Review the impacted feature in docs/SARA_COMPATIBILITY.md; '
            'do not refresh fingerprints without reviewing the mappings.');
  });
  test('all live tools, actions and destinations are inventoried exactly', () {
    void exact(String key, Iterable<String> actual) {
      final declared = (contract.manifest[key] as List).cast<String>();
      expect(declared.length, declared.toSet().length,
          reason: '$key duplicates');
      expect(declared, unorderedEquals(actual), reason: '$key mapping drift');
    }

    exact('tools', SaraToolName.values.map((tool) => tool.wireName));
    exact(
        'actions',
        ChatbotActionType.values.map(
            (type) => ChatbotAction(type: type, payload: const {}).typeName));
    exact('destinations', SaraAppDestination.values.map((value) => value.name));
  });
  test('every shipped help document has a working platform-correct query', () {
    final cases = (contract.manifest['helpCases'] as List).cast<Map>();
    final source = File('lib/modules/ai_chatbot/services/sara_app_help.dart')
        .readAsStringSync();
    final ids = RegExp(r"_HelpDocument\('([^']+)'")
        .allMatches(source)
        .map((match) => match[1]!)
        .toList();
    expect(cases.map((row) => row['id']), unorderedEquals(ids));
    for (final row in cases) {
      final hits = SaraAppHelp.retrieve(row['query'] as String,
          isWeb: row['isWeb'] as bool);
      expect(hits.map((hit) => hit['source']),
          contains('goalx-help/${row['id']}@${SaraAppHelp.version}'),
          reason: '${row['query']}');
      expect(hits.length, lessThanOrEqualTo(2));
      expect(utf8.encode(jsonEncode(hits)).length, lessThanOrEqualTo(1100));
    }
  });
  test('both phone smoke launchers require compatibility before app mutation',
      () {
    for (final platform in ['android', 'ios']) {
      final source =
          File('scripts/run_maestro_$platform.sh').readAsStringSync();
      final main = source.substring(source.indexOf('main() {'));
      final gate = main
          .indexOf(r'bash "$ROOT/scripts/test_sara_compatibility.sh" --smoke');
      expect(gate, greaterThanOrEqualTo(0));
      final build = main.indexOf(
          platform == 'android' ? 'build_and_snapshot' : 'flutter build');
      expect(build, greaterThan(gate));
      expect(main.substring(gate, build), contains('exit 1'));
    }
  });

  group('compatibility gate fails closed', () {
    late Directory root;
    late SaraCompatibility fixture;
    setUp(() {
      root = Directory.systemTemp.createTempSync('sara-compatibility-');
      Directory('${root.path}/lib').createSync();
      File('${root.path}/lib/feature.dart')
          .writeAsStringSync('original feature');
      File('${root.path}/regression.dart').writeAsStringSync('test');
      File('${root.path}/smoke.yaml').writeAsStringSync('flow');
      fixture = SaraCompatibility(root, {
        'version': 1,
        'inventory': [
          {
            'root': 'lib',
            'extensions': ['.dart']
          }
        ],
        'features': [
          {
            'id': 'feature',
            'boundary': 'reviewed goal operation',
            'review': 'reviewed',
            'sources': ['lib/feature.dart'],
            'reviewedSourceSha256': '',
            'tests': ['regression.dart'],
            'smokeFlows': ['smoke.yaml'],
            'nativeChecks': ['one Apply and restart'],
          }
        ],
      });
      fixture.features.single['reviewedSourceSha256'] =
          fixture.fingerprint(['lib/feature.dart']);
    });
    tearDown(() => root.deleteSync(recursive: true));
    test('accepts an unchanged reviewed mapping',
        () => expect(fixture.validate(), isEmpty));
    test('detects changed behavior even when public names stay the same', () {
      File('${root.path}/lib/feature.dart')
          .writeAsStringSync('changed business rule');
      expect(fixture.validate().join(), contains('app source changed'));
    });
    test('detects a new app feature without an AI mapping', () {
      File('${root.path}/lib/new_feature.dart')
          .writeAsStringSync('new feature');
      expect(fixture.validate().join(), contains('Unmapped app source'));
    });
    test('detects removed sources and stale test/flow links', () {
      File('${root.path}/lib/feature.dart').deleteSync();
      File('${root.path}/regression.dart').deleteSync();
      File('${root.path}/smoke.yaml').deleteSync();
      final findings = fixture.validate().join();
      expect(findings, contains('missing/unsafe source'));
      expect(findings, contains('missing tests file'));
      expect(findings, contains('missing smokeFlows file'));
    });
    test('rejects multiply owned and unsafe source paths', () {
      fixture.features.single['sources'] = [
        'lib/feature.dart',
        'lib/feature.dart',
        '../outside.dart'
      ];
      final findings = fixture.validate().join();
      expect(findings, contains('Multiply mapped source'));
      expect(findings, contains('missing/unsafe source'));
    });
    test('rejects an unowned or unknown tool mapping', () {
      fixture.manifest['tools'] = ['get_goal'];
      expect(fixture.validate().join(), contains('Unowned tools mappings'));
      fixture.features.single['tools'] = ['delete_everything'];
      expect(fixture.validate().join(), contains('unknown tools mapping'));
      fixture.features.single['tools'] = ['get_goal'];
      expect(fixture.validate(), isEmpty);
    });
  });
}
