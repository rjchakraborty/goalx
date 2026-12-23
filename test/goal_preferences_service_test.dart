import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/services/goal_preferences_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/storage/storage_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;
  late GoalPreferencesService preferences;
  late StorageManager storage;
  const enabled = GoalNotificationPreferences(
      enabled: true, goalReminders: true, milestones: true);

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('goal_preferences_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await GetStorage.init();
    preferences = GoalPreferencesService.instance;
    storage = StorageManager();
  });
  setUp(() async {
    Get.testMode = true;
    await GetStorage().erase();
    await GetStorage().write('unrelated', {'balance': 2500});
  });
  tearDown(() async {
    Get.reset();
    await GetStorage().erase();
  });
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  Future<Map<String, dynamic>> disk() async {
    final primary = await File('${directory.path}/GetStorage.gs').readAsString();
    expect(await File('${directory.path}/GetStorage.bak').readAsString(), primary);
    return Map<String, dynamic>.from(jsonDecode(primary));
  }

  test('currency and suggestions await both files and preserve financial data', () async {
    final currency = StorageManager.supportedCurrencies.last;
    await preferences.setDisplayCurrency(currency, expected: {});
    await preferences.setSmartSuggestions(false,
        expected: storage.goalPreferenceValues());
    final saved = await disk();
    expect(jsonDecode(saved['selected_currency']), currency.toJson());
    expect(saved['ai_suggestions_enabled'], false);
    expect(saved['unrelated'], {'balance': 2500});
  });

  test('stale review and inactive context fail before writes', () async {
    await expectLater(preferences.setSmartSuggestions(false,
        expected: {'ai_suggestions_enabled': true}), throwsStateError);
    await expectLater(preferences.setSmartSuggestions(false,
        isCurrent: () => false), throwsStateError);
    expect(await disk(), {'unrelated': {'balance': 2500}});
  });

  test('permission denial saves effective off and cancels reminders', () async {
    final notifications = _Notifications(granted: false);
    Get.put<NotificationService>(notifications);
    expect(await preferences.setNotifications(enabled),
        GoalNotificationApplyOutcome.permissionDenied);
    expect((await disk())['notifications_enabled'], false);
    expect(notifications.cancelCalls, 1);
    expect(notifications.scheduleCalls, 0);
  });

  test('context changes while permission is pending never write or schedule', () async {
    final gate = Completer<bool>();
    final notifications = _Notifications(permission: gate);
    Get.put<NotificationService>(notifications);
    var current = true;
    final operation = preferences.setNotifications(enabled,
        isCurrent: () => current);
    final rejected = expectLater(operation, throwsA(isA<GoalPreferenceWriteFailure>()
        .having((error) => error.restored, 'restored', false)));
    await notifications.permissionStarted.future;
    current = false;
    gate.complete(true);
    await rejected;
    expect(await disk(), {'unrelated': {'balance': 2500}});
    expect(notifications.cancelCalls + notifications.scheduleCalls, 0);
  });

  test('chat permission denial preserves exact saved settings without scheduling', () async {
    final notifications = _Notifications(granted: false);
    Get.put<NotificationService>(notifications);
    final before = await disk();
    expect(await preferences.setNotifications(enabled, preserveOnPermissionDenied: true),
        GoalNotificationApplyOutcome.permissionDenied);
    expect(await disk(), before);
    expect(notifications.cancelCalls + notifications.scheduleCalls, 0);
  });

  test('serialized second operation checks its review after first completes', () async {
    final gate = Completer<bool>();
    final notifications = _Notifications(permission: gate);
    Get.put<NotificationService>(notifications);
    final first = preferences.setNotifications(enabled);
    await notifications.permissionStarted.future;
    final stale = expectLater(preferences.setSmartSuggestions(false, expected: {}),
        throwsStateError);
    gate.complete(true);
    await first;
    await stale;
    expect((await disk()).containsKey('ai_suggestions_enabled'), false);
    await preferences.setSmartSuggestions(false);
    expect((await disk())['ai_suggestions_enabled'], false);
  });

  test('schedule failure restores exact absence and old effective schedule', () async {
    final notifications = _Notifications(failSchedule: true);
    Get.put<NotificationService>(notifications);
    await expectLater(preferences.setNotifications(enabled),
        throwsA(isA<GoalPreferenceWriteFailure>()
            .having((error) => error.restored, 'restored', true)));
    expect(await disk(), {'unrelated': {'balance': 2500}});
    expect(notifications.scheduleCalls, 1);
    expect(notifications.cancelCalls, 1);
  });

  test('rollback refuses to overwrite concurrent preference changes', () async {
    final notifications = _Notifications(beforeScheduleFailure: () async {
      await storage.persistGoalPreferences(smartSuggestions: false);
    });
    Get.put<NotificationService>(notifications);
    await expectLater(preferences.setNotifications(enabled),
        throwsA(isA<GoalPreferenceWriteFailure>()
            .having((error) => error.restored, 'restored', false)));
    expect((await disk())['ai_suggestions_enabled'], false);
    expect(notifications.cancelCalls, 0);
  });
}

class _Notifications extends NotificationService {
  _Notifications({this.granted = true, this.permission,
    this.failSchedule = false, this.beforeScheduleFailure});
  final bool granted;
  final Completer<bool>? permission;
  final bool failSchedule;
  final Future<void> Function()? beforeScheduleFailure;
  final permissionStarted = Completer<void>();
  int scheduleCalls = 0;
  int cancelCalls = 0;

  @override
  // This unit double isolates OS permission; disk persistence is real.
  // ignore: must_call_super
  void onInit() {}
  @override
  Future<bool> requestPermissions() async {
    if (!permissionStarted.isCompleted) permissionStarted.complete();
    return permission?.future ?? granted;
  }
  @override
  Future<NotificationCapabilityStatus> capabilityStatus() async =>
      NotificationCapabilityStatus(supported: true, appAllowed: granted,
          channelAllowed: true, isAndroid: true);
  @override
  Future<void> cancelAllNotifications({bool throwOnFailure = false}) async {
    cancelCalls++;
  }
  @override
  Future<void> rescheduleAllGoalReminders({bool throwOnFailure = false}) async {
    scheduleCalls++;
    await beforeScheduleFailure?.call();
    if (failSchedule || beforeScheduleFailure != null) {
      throw StateError('Test scheduling failure');
    }
  }
}
