import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/models/goal_occurrence.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/services/goal_preferences_service.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/settings_screen.dart';
import 'package:goal_x/services/goal_schedule_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/widgets/app_message_host.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  Future<void> eraseStorageAndDrainWrites() async {
    // The native store now waits for real primary and backup file IO.
    await binding.runAsync(() => GetStorage().erase());
  }

  setUpAll(() async {
    storageDirectory = await Directory.systemTemp.createTemp(
      'goalx_notification_settings_test_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async {
      return storageDirectory.path;
    });
    await GetStorage.init();
  });

  setUp(() async {
    Get.testMode = true;
    await eraseStorageAndDrainWrites();
  });

  tearDown(() async {
    Get.reset();
    await eraseStorageAndDrainWrites();
  });

  tearDownAll(() async {
    await eraseStorageAndDrainWrites();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });

  test('recurring reminder plan is stable, bounded, and privacy-safe', () {
    final goal = _recurringGoal(
      frequency: RecurrenceFrequency.monthly,
      anchor: DateTime(2026, 7, 20),
    );
    final now = DateTime(2026, 7, 20, 8);

    final first =
        NotificationService.recurringReminderPlanForTesting(goal, now);
    final second =
        NotificationService.recurringReminderPlanForTesting(goal, now);

    expect(first, hasLength(3));
    expect(first.map((item) => item.id), second.map((item) => item.id));
    expect(first.map((item) => item.id).toSet(), hasLength(first.length));
    expect(first.map((item) => item.when).toSet(), hasLength(first.length));
    for (final reminder in first) {
      expect(reminder.payload, startsWith('goalx://goal/${goal.uuid}/'));
      expect(reminder.body, isNot(contains(goal.title!)));
      expect(reminder.body, isNot(contains('30000')));
      expect(reminder.body, contains('No money moves automatically'));
    }

    goal.remindersMuted = true;
    expect(
      NotificationService.recurringReminderPlanForTesting(goal, now),
      isEmpty,
    );
  });

  test('daily recurrence removes same-time reminder duplicates', () {
    final goal = _recurringGoal(
      frequency: RecurrenceFrequency.daily,
      anchor: DateTime(2026, 7, 20),
    );

    final reminders = NotificationService.recurringReminderPlanForTesting(
      goal,
      DateTime(2026, 7, 20, 8),
    );

    expect(reminders, hasLength(2));
    expect(
      reminders.map((item) => item.when).toSet(),
      hasLength(reminders.length),
    );
  });

  test('closed current cycle schedules reminders only for the next open cycle',
      () {
    final goal = _recurringGoal(
      frequency: RecurrenceFrequency.monthly,
      anchor: DateTime(2026, 7, 20),
    );
    final now = DateTime(2026, 7, 20, 8);
    final current = GoalScheduleService.currentWindow(goal, now)!;
    final next = GoalScheduleService.nextWindow(goal, now)!;
    final closedCurrent = GoalScheduleService.occurrenceForWindow(goal, current)
      ..status = GoalOccurrenceStatus.fulfilled.name
      ..fulfilledAmount = goal.effectiveCycleTarget
      ..fulfilledAt = now;

    final reminders = NotificationService.recurringReminderPlanForTesting(
      goal,
      now,
      occurrences: [closedCurrent],
    );

    expect(reminders, hasLength(2));
    expect(
      reminders.every(
        (reminder) => reminder.payload.contains(next.occurrenceUuid),
      ),
      isTrue,
    );
    expect(
      reminders.any(
        (reminder) => reminder.payload.contains(current.occurrenceUuid),
      ),
      isFalse,
    );
  });

  test('goal notification payloads resolve only valid GoalX goal links', () {
    const goalUuid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const occurrenceUuid = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

    expect(
      NotificationService.goalUuidFromPayloadForTesting(
        'goalx://goal/$goalUuid/occurrence/$occurrenceUuid',
      ),
      goalUuid,
    );
    expect(
      NotificationService.goalUuidFromPayloadForTesting(
        'goalx://goal/$goalUuid/target',
      ),
      goalUuid,
    );
    expect(
      NotificationService.goalUuidFromPayloadForTesting(
        'goalx://goal/not-a-uuid/target',
      ),
      isNull,
    );
    expect(
      NotificationService.goalUuidFromPayloadForTesting(
        'https://goal/$goalUuid/target',
      ),
      isNull,
    );
  });

  test('reconciliation removes only GoalX goal reminders', () {
    const deletedGoalUuid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    final ids = NotificationService.goalReminderRequestIdsForTesting(
      const [
        (
          id: 11,
          payload: 'goalx://goal/$deletedGoalUuid/target',
        ),
        (
          id: 12,
          payload: 'goalx://goal/$deletedGoalUuid/pulse',
        ),
        (id: 13, payload: 'goalx://account/something'),
        (id: 14, payload: 'other-app://goal/something'),
        (id: 15, payload: null),
      ],
    );

    expect(ids, [11, 12]);
  });

  testWidgets('mounted Settings observes preferences saved from chat',
      (tester) async {
    Get.put<NotificationService>(_FakeNotificationService());
    await _pumpSettings(tester);
    final currency = StorageManager.supportedCurrencies
        .firstWhere((value) => value.name == 'INR');
    var completed = false;
    final currencyWrite = GoalPreferencesService.instance
        .setDisplayCurrency(currency)
        .whenComplete(() => completed = true);
    await _settleFileWork(tester, () => completed);
    await currencyWrite;
    await tester.pump();
    final dropdown = tester.widget<DropdownButton<Currency>>(
        find.byType(DropdownButton<Currency>));
    expect(dropdown.value?.name, 'INR');
    completed = false;
    final suggestionWrite = GoalPreferencesService.instance
        .setSmartSuggestions(false)
        .whenComplete(() => completed = true);
    await _settleFileWork(tester, () => completed);
    await suggestionWrite;
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Smart suggestions'), 300,
        scrollable: find.byType(Scrollable).first);
    final row = find.ancestor(
        of: find.text('Smart suggestions'),
        matching: find.byType(SwitchListTile));
    expect(tester.widget<SwitchListTile>(row).value, false);
    completed = false;
    final notificationWrite = GoalPreferencesService.instance
        .setNotifications(const GoalNotificationPreferences(
            enabled: true, goalReminders: false, milestones: false))
        .whenComplete(() => completed = true);
    await _settleFileWork(tester, () => completed);
    await notificationWrite;
    await tester.pump();
    await tester.scrollUntilVisible(find.text('Enable notifications'), -250,
        scrollable: find.byType(Scrollable).first);
    for (final entry in {
      'Enable notifications': true,
      'Goal reminders': false,
      'Milestone alerts': false,
    }.entries) {
      await tester.scrollUntilVisible(find.text(entry.key), 150,
          scrollable: find.byType(Scrollable).first);
      final tile = find.ancestor(of: find.text(entry.key),
          matching: find.byType(SwitchListTile));
      expect(tester.widget<SwitchListTile>(tile).value, entry.value);
    }
    await tester.scrollUntilVisible(find.text('App Version'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('App Version'), findsOneWidget);
    expect(find.text('Send Feedback'), findsOneWidget);
    expect(find.text('Build Mode'), findsNothing);
    expect(find.text('Beta Version'), findsNothing);
    expect(find.text('Thank you for testing! Report issues via feedback.'),
        findsNothing);
  });

  testWidgets('notification switches serialize an in-flight update',
      (tester) async {
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final service = _FakeNotificationService(rescheduleGate: gate);
    Get.put<NotificationService>(service);

    await _pumpSettings(tester);
    final enableNotifications = find.text('Enable notifications');
    await tester.scrollUntilVisible(
      enableNotifications,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(enableNotifications);
    await _settleFileWork(tester, () => service.rescheduleStarted.isCompleted);

    expect(service.rescheduleCalls, 1);
    await tester.tap(enableNotifications);
    await tester.pump();
    expect(service.rescheduleCalls, 1);

    gate.complete();
    await _settleFileWork(tester, () => service.rescheduleFinished.isCompleted);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      StorageManager().readData<bool>('notifications_enabled'),
      isTrue,
    );
  });

  testWidgets('failed notification update restores the previous preference',
      (tester) async {
    final service = _FakeNotificationService(failReschedule: true);
    Get.put<NotificationService>(service);

    await _pumpSettings(tester);
    final previousPreferences = StorageManager().goalPreferenceValues();
    final enableNotifications = find.text('Enable notifications');
    await tester.scrollUntilVisible(
      enableNotifications,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(enableNotifications);
    await _settleFileWork(
        tester, () => service.cancellationFinished.isCompleted);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(StorageManager().goalPreferenceValues(), previousPreferences);
    expect(StorageManager().readData<bool>('notifications_enabled') ?? false,
        isFalse);
    expect(find.text('Change not saved'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets(
      'disabled master keeps child preferences but shows effective off state',
      (tester) async {
    final service = _FakeNotificationService();
    Get.put<NotificationService>(service);
    await tester.runAsync(() async {
      await StorageManager().writeData('notifications_enabled', false);
      await StorageManager()
          .writeData('notifications_goal_reminders_enabled', true);
      await StorageManager()
          .writeData('notifications_milestones_enabled', true);
    });

    await _pumpSettings(tester);
    await tester.scrollUntilVisible(
      find.text('Enable notifications'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    SwitchListTile childTile(String title) => tester.widget<SwitchListTile>(
          find.ancestor(
            of: find.text(title),
            matching: find.byType(SwitchListTile),
          ),
        );

    expect(childTile('Goal reminders').value, isFalse);
    expect(childTile('Goal reminders').onChanged, isNull);
    expect(childTile('Milestone alerts').value, isFalse);
    expect(childTile('Milestone alerts').onChanged, isNull);
    final goalReminderTitle = tester.widget<Text>(find.text('Goal reminders'));
    expect(
      goalReminderTitle.style?.color,
      Theme.of(tester.element(find.text('Goal reminders')))
          .colorScheme
          .onSurface,
    );
    expect(
      StorageManager().readData<bool>('notifications_goal_reminders_enabled'),
      isTrue,
    );
    expect(
      StorageManager().readData<bool>('notifications_milestones_enabled'),
      isTrue,
    );

    await tester.tap(find.text('Enable notifications'));
    await _settleFileWork(tester, () => service.rescheduleFinished.isCompleted);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(childTile('Goal reminders').value, isTrue);
    expect(childTile('Goal reminders').onChanged, isNotNull);
    expect(childTile('Milestone alerts').value, isTrue);
    expect(childTile('Milestone alerts').onChanged, isNotNull);
    expect(
      StorageManager().readData<bool>('notifications_goal_reminders_enabled'),
      isTrue,
    );
    expect(
      StorageManager().readData<bool>('notifications_milestones_enabled'),
      isTrue,
    );
  });
}

SavingsGoal _recurringGoal({
  required RecurrenceFrequency frequency,
  required DateTime anchor,
}) =>
    SavingsGoal(
      uuid: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      title: 'Home loan',
      type: GoalType.loanPrepayment.name,
      targetAmount: 0,
      targetDate: null,
      priority: Priority.high.name,
      goalMode: GoalMode.recurringObligation.name,
      cycleTargetAmount: 30000,
      recurrenceFrequency: frequency.name,
      recurrenceAnchorDate: anchor,
      recurrenceEndType: RecurrenceEndType.ongoing.name,
      created_at: DateTime(2026, 7, 1),
    );

Future<void> _pumpSettings(WidgetTester tester) async {
  await tester.pumpWidget(
    GetMaterialApp(
      builder: (context, child) => AppMessageHost(
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: SettingsScreen()),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _settleFileWork(
    WidgetTester tester, bool Function() completed) async {
  final elapsed = Stopwatch()..start();
  do {
    // Native file completions need real time; their widget continuations run
    // in the test clock. Advance both until the observable operation settles.
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
    if (completed()) return;
    // These writes await both primary and backup fsync. Keep the I/O deadline
    // separate from simulated widget time, and accept a completed late pump.
    if (elapsed.elapsed > const Duration(seconds: 15)) {
      fail('Notification preference file work did not finish after '
          '${elapsed.elapsedMilliseconds}ms.');
    }
  } while (!completed());
}

class _FakeNotificationService extends NotificationService {
  _FakeNotificationService({
    this.rescheduleGate,
    this.failReschedule = false,
  });

  final Completer<void>? rescheduleGate;
  final bool failReschedule;
  int rescheduleCalls = 0;
  final rescheduleStarted = Completer<void>();
  final rescheduleFinished = Completer<void>();
  final cancellationFinished = Completer<void>();

  @override
  // Test fake intentionally skips platform plugin initialization.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<bool> requestPermissions() async => true;

  @override
  Future<NotificationCapabilityStatus> capabilityStatus() async {
    return const NotificationCapabilityStatus(
      supported: true,
      appAllowed: true,
      channelAllowed: true,
      isAndroid: true,
    );
  }

  @override
  Future<void> cancelAllNotifications({bool throwOnFailure = false}) async {
    if (!cancellationFinished.isCompleted) cancellationFinished.complete();
  }

  @override
  Future<void> rescheduleAllGoalReminders({
    bool throwOnFailure = false,
  }) async {
    rescheduleCalls++;
    if (!rescheduleStarted.isCompleted) rescheduleStarted.complete();
    await rescheduleGate?.future;
    if (failReschedule) {
      throw StateError('simulated scheduling failure');
    }
    if (!rescheduleFinished.isCompleted) rescheduleFinished.complete();
  }
}
