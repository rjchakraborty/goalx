import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/widgets/app_message_host.dart';

const _targetKey = 'goal_milestone_test_target';
const _seed = <String, dynamic>{
  _targetKey: 25,
  'goal_milestone_other_owner': 75,
  'theme_mode': 'dark',
  'notifications_enabled': false,
  'notifications_goal_reminders_enabled': true,
  'notifications_milestones_enabled': true,
  'unrelated': <String, dynamic>{'number': 123, 'text': 'preserve — exact'},
};

class _Fixture {
  _Fixture(this.directory, this.name, this.storage);

  final Directory directory;
  final String name;
  final GetStorage storage;

  File get primary => File('${directory.path}/$name.gs');
  File get backup => File('${directory.path}/$name.bak');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  const errorBound = Duration(seconds: 5);
  late Directory root;
  late _Fixture defaultFixture;

  Future<void> seedFiles(
      Directory directory, String name, Map<String, dynamic> values) async {
    await directory.create(recursive: true);
    for (final suffix in ['gs', 'bak']) {
      await File('${directory.path}/$name.$suffix')
          .writeAsString(jsonEncode(values), flush: true);
    }
  }

  Future<_Fixture> fixture(String name) async {
    final directory = Directory('${root.path}/$name');
    await seedFiles(directory, name, _seed);
    final storage = GetStorage(name, directory.path);
    await storage.initStorage;
    return _Fixture(directory, name, storage);
  }

  Future<void> exactFiles(
      _Fixture fixture, Map<String, dynamic> expected) async {
    final primary = await fixture.primary.readAsBytes();
    expect(await fixture.backup.readAsBytes(), primary);
    expect(jsonDecode(utf8.decode(primary)), expected);
  }

  setUpAll(() async {
    root = await Directory.systemTemp
        .createTemp('goalx_key_value_store_durability_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async => root.path);
    await seedFiles(root, 'GetStorage', _seed);
    await GoalXKeyValueStore.initialize();
    defaultFixture = _Fixture(root, 'GetStorage', GetStorage());
  });

  tearDown(() {
    AppMessageController.instance.reset();
  });

  tearDownAll(() async {
    await defaultFixture.storage.queue.add<void>(() async {});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await root.delete(recursive: true);
  });

  test('remove waits for its queued primary and backup persistence', () async {
    final f = await fixture('queued_remove');
    final gate = Completer<void>();
    final blocker = f.storage.queue.add<void>(() => gate.future);
    var completed = false;
    final removal = f.storage.remove(_targetKey).then((_) => completed = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      expect(jsonDecode(await f.primary.readAsString()), contains(_targetKey));
      expect(jsonDecode(await f.backup.readAsString()), contains(_targetKey));
    } finally {
      gate.complete();
      await blocker;
      await removal;
      await f.storage.queue.add<void>(() async {});
    }
    await exactFiles(f, Map<String, dynamic>.from(_seed)..remove(_targetKey));
  });

  test('coalesced removal and writes preserve unrelated typed values',
      () async {
    final f = await fixture('coalesced');
    await Future.wait([
      f.storage.remove(_targetKey),
      f.storage.write('new_integer', 42),
      f.storage.write('new_boolean', true),
    ]);
    await exactFiles(
        f,
        Map<String, dynamic>.from(_seed)
          ..remove(_targetKey)
          ..addAll({'new_integer': 42, 'new_boolean': true}));
  });

  test('ordered write burst cannot restore a removed milestone in backup',
      () async {
    final f = await fixture('write_burst');
    final jobs = <Future<void>>[];
    for (var i = 0; i < 20; i++) {
      jobs.add(f.storage.write('sequence', i));
      if (i == 10) jobs.add(f.storage.remove(_targetKey));
      await Future<void>.delayed(Duration.zero);
    }
    await Future.wait(jobs);
    await exactFiles(
        f,
        Map<String, dynamic>.from(_seed)
          ..remove(_targetKey)
          ..['sequence'] = 19);
  });

  test('backup IO failure propagates and a later save repairs both files',
      () async {
    final f = await fixture('backup_failure');
    await f.backup.delete();
    final blocked = await Directory(f.backup.path).create();
    await expectLater(
        f.storage.remove(_targetKey), throwsA(isA<FileSystemException>()));
    expect(jsonDecode(await f.primary.readAsString()),
        isNot(contains(_targetKey)));
    await blocked.delete();
    await f.storage.save();
    await exactFiles(f, Map<String, dynamic>.from(_seed)..remove(_targetKey));
  });

  test('native primary creation failure reaches initialization and writes',
      () async {
    final directory = await Directory('${root.path}/primary_failure').create();
    await Directory('${directory.path}/blocked.gs').create();
    final storage = GetStorage('blocked', directory.path);
    await expectLater(storage.initStorage, throwsA(isA<FileSystemException>()));
    await expectLater(
        storage.write('unrelated', 1), throwsA(isA<FileSystemException>()));
  });

  test('a backup-only milestone is removed from both physical stores',
      () async {
    final f = await fixture('backup_only');
    await f.storage.remove(_targetKey);
    await f.backup.writeAsString(jsonEncode(_seed), flush: true);
    expect(f.storage.read(_targetKey), isNull);
    await f.storage.remove(_targetKey);
    await exactFiles(f, Map<String, dynamic>.from(_seed)..remove(_targetKey));
  });

  test('fresh backup recovery awaits the repaired primary and backup',
      () async {
    const name = 'fresh_recovery';
    final directory = await Directory('${root.path}/$name').create();
    final expected = Map<String, dynamic>.from(_seed)..remove(_targetKey);
    await File('${directory.path}/$name.gs')
        .writeAsString('{corrupt', flush: true);
    await File('${directory.path}/$name.bak')
        .writeAsString(jsonEncode(expected), flush: true);
    final storage = GetStorage(name, directory.path);
    await storage.initStorage;
    expect(storage.read(_targetKey), isNull);
    await exactFiles(_Fixture(directory, name, storage), expected);
  });

  test('native key value adapter awaits exact removal from both stores',
      () async {
    final adapter = GoalXKeyValueStore();
    await adapter.write(_targetKey, 25);
    final expected = Map<String, dynamic>.from(
        jsonDecode(await defaultFixture.primary.readAsString()) as Map)
      ..remove(_targetKey);
    await adapter.remove(_targetKey);
    expect(adapter.read(_targetKey), isNull);
    await exactFiles(defaultFixture, expected);
  });

  test('JSON Error propagates and a subsequent valid write recovers the queue',
      () async {
    final f = await fixture('error_recovery');
    await expectLater(f.storage.write('bad', Object()).timeout(errorBound),
        throwsA(isA<JsonUnsupportedObjectError>()));
    await f.storage.write('bad', 'recovered').timeout(errorBound);
    await f.storage.remove(_targetKey).timeout(errorBound);
    await exactFiles(
        f,
        Map<String, dynamic>.from(_seed)
          ..remove(_targetKey)
          ..['bad'] = 'recovered');
  });

  test('coalesced callers receive JSON Error without poisoning later jobs',
      () async {
    final f = await fixture('coalesced_error');
    final first = f.storage.write('bad', Object());
    final second = f.storage.write('new_integer', 7);
    await Future.wait([
      expectLater(first.timeout(errorBound),
          throwsA(isA<JsonUnsupportedObjectError>())),
      expectLater(second.timeout(errorBound),
          throwsA(isA<JsonUnsupportedObjectError>())),
    ]);
    await f.storage.remove('bad').timeout(errorBound);
    await exactFiles(f, Map<String, dynamic>.from(_seed)..['new_integer'] = 7);
  });

  test('void preference setters handle real backup failure and remain usable',
      () async {
    final manager = StorageManager();
    final before = Map<String, dynamic>.from(
        jsonDecode(await defaultFixture.primary.readAsString()) as Map);
    await defaultFixture.backup.delete();
    final blocked = await Directory(defaultFixture.backup.path).create();
    final currency = StorageManager.supportedCurrencies.first;
    final operations = <void Function()>[
      () => manager.setAiSuggestionsEnabled(true),
      () => manager.setThemeMode(ThemeMode.light),
      () => manager.setCurrency(currency, showNotification: false),
    ];
    try {
      for (final operation in operations) {
        AppMessageController.instance.reset();
        final reported = Completer<void>();
        void listener() {
          if (AppMessageController.instance.current.value?.title ==
                  'Setting not saved' &&
              !reported.isCompleted) {
            reported.complete();
          }
        }

        AppMessageController.instance.current.addListener(listener);
        try {
          operation();
          await reported.future.timeout(errorBound);
          expect(AppMessageController.instance.current.value?.message,
              'This change applies for this session. Please try again.');
        } finally {
          AppMessageController.instance.current.removeListener(listener);
        }
      }
      expect(manager.isAiSuggestionsEnabled(), isTrue);
      expect(manager.getThemeMode(), ThemeMode.light);
      expect(jsonDecode(manager.readData<String>('selected_currency')!)['name'],
          currency.name);
    } finally {
      await blocked.delete();
      await defaultFixture.storage.save();
    }
    final expected = Map<String, dynamic>.from(before)
      ..['ai_suggestions_enabled'] = true
      ..['theme_mode'] = 'light'
      ..['selected_currency'] = jsonEncode(currency.toJson());
    await exactFiles(defaultFixture, expected);
  });

  test('shared goal preferences await a complete batch and preserve unrelated values', () async {
    final manager = StorageManager();
    final before = Map<String, dynamic>.from(
        jsonDecode(await defaultFixture.primary.readAsString()) as Map);
    final gate = Completer<void>();
    final blocker = defaultFixture.storage.queue.add<void>(() => gate.future);
    var completed = false;
    final currency = StorageManager.supportedCurrencies.firstWhere((c) => c.name == 'INR');
    final write = manager.persistGoalPreferences(currency: currency,
        smartSuggestions: false, notificationsEnabled: false,
        goalRemindersEnabled: true, milestonesEnabled: false)
        .then((_) => completed = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(completed, false);
      expect(jsonDecode(await defaultFixture.primary.readAsString()), before);
    } finally {
      gate.complete(); await blocker;
    }
    await write;
    await exactFiles(defaultFixture, {...before,
      'selected_currency': jsonEncode(currency.toJson()),
      'ai_suggestions_enabled': false, 'notifications_enabled': false,
      'notifications_goal_reminders_enabled': true,
      'notifications_milestones_enabled': false,
    });
    expect(completed, true);
  });

  test('shared preference rollback restores exact values and absent keys', () async {
    final manager = StorageManager();
    await defaultFixture.storage.remove('notifications_milestones_enabled');
    final before = Map<String, dynamic>.from(
        jsonDecode(await defaultFixture.primary.readAsString()) as Map);
    final preferences = manager.goalPreferenceValues();
    await manager.persistGoalPreferences(smartSuggestions: true,
        notificationsEnabled: true, milestonesEnabled: true);
    await manager.restoreGoalPreferenceValues(preferences);
    await exactFiles(defaultFixture, before);
    await expectLater(manager.restoreGoalPreferenceValues({'unrelated': true}),
        throwsArgumentError);
  });

  test('shared preferences reject an empty change and propagate real backup failure', () async {
    final manager = StorageManager();
    await expectLater(manager.persistGoalPreferences(), throwsArgumentError);
    await defaultFixture.backup.delete();
    final blocked = await Directory(defaultFixture.backup.path).create();
    try {
      await expectLater(manager.persistGoalPreferences(smartSuggestions: true)
          .timeout(errorBound), throwsA(isA<FileSystemException>()));
    } finally {
      await blocked.delete();
      await defaultFixture.storage.save();
    }
    await manager.persistGoalPreferences(smartSuggestions: false);
    expect(manager.isAiSuggestionsEnabled(), false);
    expect(await defaultFixture.backup.readAsBytes(),
        await defaultFixture.primary.readAsBytes());
  });
}
