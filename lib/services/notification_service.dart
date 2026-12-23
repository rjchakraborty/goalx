import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    as fln;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:get/get.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:url_launcher/url_launcher.dart';

import '../models/account.dart';
import '../models/goal_occurrence.dart';
import '../models/savings_goal.dart';
import '../database/DBHelper.dart';
import 'account_maturity_service.dart';
import 'finance_owner_guard.dart';
import 'goal_schedule_service.dart';
import '../storage/storage_manager.dart';
import '../utils/common_utils.dart';

class NotificationCapabilityStatus {
  const NotificationCapabilityStatus({
    required this.supported,
    required this.appAllowed,
    required this.channelAllowed,
    required this.isAndroid,
  });

  final bool supported;
  final bool appAllowed;
  final bool channelAllowed;
  final bool isAndroid;

  bool get canNotify => supported && appAllowed && channelAllowed;

  String get message {
    if (!supported) return 'Notifications are not available on this platform.';
    if (!appAllowed) {
      return 'Notifications are blocked in device settings.';
    }
    if (!channelAllowed) {
      return 'The Goal reminders channel is blocked in device settings.';
    }
    if (isAndroid) {
      return 'Allowed. Android may deliver reminders around the chosen time '
          'during Battery Saver or manufacturer power restrictions.';
    }
    return 'Allowed. Focus and Scheduled Summary can still delay alerts.';
  }
}

class NotificationService extends GetxService {
  NotificationService({FinanceOwnerGuard? ownerGuard})
      : _ownerGuard = ownerGuard ?? FinanceOwnerGuard.instance;

  static NotificationService get to => Get.find();

  static const String _channelId = 'goalx_goal_reminders';
  static const String _channelName = 'Goal reminders';
  static const int _iosPendingRequestSoftLimit = 60;

  final FinanceOwnerGuard _ownerGuard;
  final fln.FlutterLocalNotificationsPlugin _plugin =
      fln.FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _isBulkRescheduling = false;
  Future<void> _goalReminderReconcileQueue = Future<void>.value();
  String? _configuredTimeZone;
  bool? _lastKnownPermission;
  final RxnString pendingGoalUuid = RxnString();

  static const MethodChannel _systemSettingsChannel =
      MethodChannel('com.goal.finance/intent_handler');

  bool get _isEnabled {
    final enabled = StorageManager().readData<bool>('notifications_enabled');
    return enabled ?? false;
  }

  bool get _goalRemindersEnabled {
    final enabled =
        StorageManager().readData<bool>('notifications_goal_reminders_enabled');
    return enabled ?? true;
  }

  bool get _milestonesEnabled {
    final enabled =
        StorageManager().readData<bool>('notifications_milestones_enabled');
    return enabled ?? true;
  }

  @override
  void onInit() {
    super.onInit();
    ensureInitialized();
  }

  Future<bool> ensureInitialized() async {
    if (_initialized) return true;

    if (kIsWeb) {
      _initialized = true;
      return true;
    }

    try {
      const androidSettings =
          fln.AndroidInitializationSettings('@mipmap/ic_launcher_monochrome');
      const darwinSettings = fln.DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      const linuxSettings =
          fln.LinuxInitializationSettings(defaultActionName: 'Open');

      const settings = fln.InitializationSettings(
        android: androidSettings,
        iOS: darwinSettings,
        macOS: darwinSettings,
        linux: linuxSettings,
      );

      final didInitialize = await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: (response) {
          _captureGoalPayload(response.payload);
        },
      );
      // On iOS the plugin returns false when initialization deliberately
      // skips the OS permission request. Its native setup still completed;
      // permission is requested only when the user enables notifications.
      if (didInitialize == false && !Platform.isIOS) {
        CommonUtils.printLog('NotificationService plugin init returned false');
        return false;
      }

      if (!await _configureTimeZone()) return false;
      await _createAndroidChannelIfNeeded();

      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp == true) {
        _captureGoalPayload(launchDetails?.notificationResponse?.payload);
      }

      _initialized = true;
      return true;
    } catch (e) {
      CommonUtils.printLog('NotificationService init failed: $e');
      return false;
    }
  }

  void _captureGoalPayload(String? payload) {
    final goalUuid = _goalUuidFromPayload(payload);
    if (goalUuid != null) pendingGoalUuid.value = goalUuid;
  }

  String? takePendingGoalUuid() {
    final value = pendingGoalUuid.value;
    pendingGoalUuid.value = null;
    return value;
  }

  static String? _goalUuidFromPayload(String? payload) {
    final uri = payload == null ? null : Uri.tryParse(payload);
    if (uri == null ||
        uri.scheme != 'goalx' ||
        uri.host != 'goal' ||
        uri.pathSegments.isEmpty) {
      return null;
    }
    final candidate = uri.pathSegments.first;
    return RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    ).hasMatch(candidate)
        ? candidate
        : null;
  }

  @visibleForTesting
  static String? goalUuidFromPayloadForTesting(String? payload) =>
      _goalUuidFromPayload(payload);

  Future<bool> _configureTimeZone() async {
    try {
      tz_data.initializeTimeZones();
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
      _configuredTimeZone = info.identifier;
      return true;
    } catch (e) {
      CommonUtils.printLog('NotificationService timezone setup failed: $e');
      return false;
    }
  }

  Future<void> _createAndroidChannelIfNeeded() async {
    if (!Platform.isAndroid) return;
    try {
      const channel = fln.AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: 'Reminders about your GoalX savings goals',
        importance: fln.Importance.defaultImportance,
      );
      final android = _plugin.resolvePlatformSpecificImplementation<
          fln.AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(channel);
    } catch (e) {
      CommonUtils.printLog('NotificationService create channel failed: $e');
    }
  }

  Future<bool> requestPermissions() async {
    if (!await ensureInitialized() || kIsWeb) return false;
    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            fln.AndroidFlutterLocalNotificationsPlugin>();
        final allowed = await android?.requestNotificationsPermission();
        _lastKnownPermission = allowed ?? false;
        return allowed ?? false;
      }

      final ios = _plugin.resolvePlatformSpecificImplementation<
          fln.IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        final allowed = await ios.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        _lastKnownPermission = allowed ?? false;
        return allowed ?? false;
      }

      final mac = _plugin.resolvePlatformSpecificImplementation<
          fln.MacOSFlutterLocalNotificationsPlugin>();
      if (mac != null) {
        final allowed = await mac.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        _lastKnownPermission = allowed ?? false;
        return allowed ?? false;
      }
      return false;
    } catch (e) {
      CommonUtils.printLog('NotificationService permission request failed: $e');
      return false;
    }
  }

  Future<NotificationCapabilityStatus> capabilityStatus() async {
    if (kIsWeb || !await ensureInitialized()) {
      return const NotificationCapabilityStatus(
        supported: false,
        appAllowed: false,
        channelAllowed: false,
        isAndroid: false,
      );
    }

    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            fln.AndroidFlutterLocalNotificationsPlugin>();
        final appAllowed = await android?.areNotificationsEnabled() ?? false;
        final channels = await android?.getNotificationChannels();
        final matchingChannel = channels?.where(
          (channel) => channel.id == _channelId,
        );
        final channelAllowed = matchingChannel == null ||
            matchingChannel.isEmpty ||
            matchingChannel.first.importance != fln.Importance.none;
        _lastKnownPermission = appAllowed && channelAllowed;
        return NotificationCapabilityStatus(
          supported: true,
          appAllowed: appAllowed,
          channelAllowed: channelAllowed,
          isAndroid: true,
        );
      }

      final ios = _plugin.resolvePlatformSpecificImplementation<
          fln.IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        final permissions = await ios.checkPermissions();
        final allowed = permissions?.isEnabled ?? false;
        _lastKnownPermission = allowed;
        return NotificationCapabilityStatus(
          supported: true,
          appAllowed: allowed,
          channelAllowed: true,
          isAndroid: false,
        );
      }

      final mac = _plugin.resolvePlatformSpecificImplementation<
          fln.MacOSFlutterLocalNotificationsPlugin>();
      if (mac != null) {
        final permissions = await mac.checkPermissions();
        final allowed = permissions?.isEnabled ?? false;
        _lastKnownPermission = allowed;
        return NotificationCapabilityStatus(
          supported: true,
          appAllowed: allowed,
          channelAllowed: true,
          isAndroid: false,
        );
      }
    } catch (e) {
      CommonUtils.printLog('NotificationService status check failed: $e');
    }

    return const NotificationCapabilityStatus(
      supported: false,
      appAllowed: false,
      channelAllowed: false,
      isAndroid: false,
    );
  }

  Future<bool> openSystemNotificationSettings({bool channel = false}) async {
    if (kIsWeb) return false;
    try {
      if (Platform.isIOS || Platform.isMacOS) {
        return await launchUrl(
          Uri.parse('app-settings:'),
          mode: LaunchMode.externalApplication,
        );
      }
      return await _systemSettingsChannel.invokeMethod<bool>(
            'openNotificationSettings',
            <String, String?>{
              'channelId': channel ? _channelId : null,
            },
          ) ??
          false;
    } catch (e) {
      CommonUtils.printLog('Unable to open notification settings: $e');
      return false;
    }
  }

  Future<void> handleAppResumed() async {
    if (kIsWeb || !await ensureInitialized()) return;

    final previousZone = _configuredTimeZone;
    final previousPermission = _lastKnownPermission;
    final zoneReady = await _configureTimeZone();
    final status = await capabilityStatus();
    final zoneChanged = zoneReady &&
        previousZone != null &&
        previousZone != _configuredTimeZone;
    final permissionRestored = previousPermission == false && status.canNotify;
    var recurringWindowNeedsRefresh = false;
    if (_isEnabled &&
        _goalRemindersEnabled &&
        status.canNotify &&
        !zoneChanged &&
        !permissionRestored) {
      try {
        final goals = await DBHelper.mInstance.getAllGoals();
        recurringWindowNeedsRefresh = goals.any(
          (goal) =>
              goal.isRecurring &&
              !goal.archived &&
              !goal.completed &&
              !goal.remindersMuted,
        );
      } catch (e) {
        CommonUtils.printLog(
            'Unable to inspect recurring reminders on resume: $e');
      }
    }

    if (_isEnabled &&
        (zoneChanged || permissionRestored || recurringWindowNeedsRefresh)) {
      await rescheduleAllGoalReminders();
    }
  }

  static int _stableNotificationId(String identity, int slot) {
    // Stable across devices and local Hive key changes.
    var hash = 0x811c9dc5;
    for (final codeUnit in identity.codeUnits) {
      hash = ((hash ^ codeUnit) * 0x01000193) & 0x7fffffff;
    }
    return ((hash % 200000000) * 10) + slot;
  }

  static int _goalNotificationId(SavingsGoal goal, int slot) =>
      _stableNotificationId(goal.uuid, slot);

  static int _occurrenceNotificationId(
    SavingsGoal goal,
    GoalCycleWindow window,
    int slot,
  ) =>
      _stableNotificationId('${goal.uuid}:${window.occurrenceUuid}', slot);

  static int _accountMaturityNotificationId(Account account, int slot) =>
      _stableNotificationId('account:${account.uuid}:maturity', slot);

  static String _accountPayload(Account account) =>
      'goalx://account/${account.uuid}';

  static bool _isAccountReminderPayload(String? payload) {
    final uri = payload == null ? null : Uri.tryParse(payload);
    return uri != null &&
        uri.scheme == 'goalx' &&
        uri.host == 'account' &&
        uri.pathSegments.isNotEmpty;
  }

  static String _goalPayloadPrefix(SavingsGoal goal) =>
      'goalx://goal/${goal.uuid}/';

  static String _goalPayload(SavingsGoal goal, String suffix) =>
      '${_goalPayloadPrefix(goal)}$suffix';

  static bool _isGoalReminderPayload(String? payload) {
    final uri = payload == null ? null : Uri.tryParse(payload);
    return uri != null &&
        uri.scheme == 'goalx' &&
        uri.host == 'goal' &&
        uri.pathSegments.isNotEmpty;
  }

  static List<int> _goalReminderRequestIds(
    Iterable<({int id, String? payload})> requests,
  ) =>
      requests
          .where((request) => _isGoalReminderPayload(request.payload))
          .map((request) => request.id)
          .toList(growable: false);

  @visibleForTesting
  static List<int> goalReminderRequestIdsForTesting(
    Iterable<({int id, String? payload})> requests,
  ) =>
      _goalReminderRequestIds(requests);

  Future<void> cancelGoalNotifications(
    SavingsGoal goal, {
    bool throwOnFailure = false,
  }) async {
    if (!await ensureInitialized()) {
      if (throwOnFailure) {
        throw StateError('Notification service is unavailable.');
      }
      return;
    }
    if (kIsWeb) return;

    try {
      await _plugin.cancel(_goalNotificationId(goal, 1));
      await _plugin.cancel(_goalNotificationId(goal, 2));
      await _plugin.cancel(_goalNotificationId(goal, 4));
      final payloadPrefix = _goalPayloadPrefix(goal);
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (request.payload?.startsWith(payloadPrefix) ?? false) {
          await _plugin.cancel(request.id);
        }
      }
    } catch (e) {
      CommonUtils.printLog('Failed to cancel goal notifications: $e');
      if (throwOnFailure) rethrow;
    }
  }

  Future<void> scheduleGoalReminder(
    SavingsGoal goal, {
    bool throwOnFailure = false,
  }) async {
    if (!await ensureInitialized()) {
      if (throwOnFailure) {
        throw StateError('Notification service is unavailable.');
      }
      return;
    }
    if (kIsWeb) return;
    if (goal.archived ||
        goal.completed ||
        goal.remindersMuted ||
        !_isEnabled ||
        !_goalRemindersEnabled) {
      if (!_isBulkRescheduling) {
        await cancelGoalNotifications(
          goal,
          throwOnFailure: throwOnFailure,
        );
      }
      return;
    }

    if (!_isBulkRescheduling) {
      await cancelGoalNotifications(
        goal,
        throwOnFailure: throwOnFailure,
      );
    }

    if (!(await capabilityStatus()).canNotify) {
      if (throwOnFailure) {
        throw StateError('Notifications are blocked in device settings.');
      }
      return;
    }

    if (Platform.isIOS && !_isBulkRescheduling) {
      final pending = await _plugin.pendingNotificationRequests();
      if (pending.length >= _iosPendingRequestSoftLimit) {
        await rescheduleAllGoalReminders(throwOnFailure: throwOnFailure);
        return;
      }
    }

    final now = DateTime.now();
    if (goal.isRecurring) {
      final occurrences = await DBHelper.mInstance.getGoalOccurrences(
        goal.uuid,
      );
      await _scheduleRecurringGoalReminders(
        goal,
        now: now,
        occurrences: occurrences,
        throwOnFailure: throwOnFailure,
      );
      return;
    }

    final targetDate = goal.targetDate;
    if (targetDate != null) {
      final target = targetDate.toLocal();
      final scheduleCandidates = <_ScheduledReminder>[
        _ScheduledReminder(
          id: _goalNotificationId(goal, 1),
          when: DateTime(target.year, target.month, target.day, 9)
              .subtract(const Duration(days: 7)),
          body: 'A goal check-in is coming up. Open GoalX to review your plan.',
          payload: _goalPayload(goal, 'target'),
        ),
        _ScheduledReminder(
          id: _goalNotificationId(goal, 2),
          when: DateTime(target.year, target.month, target.day, 9)
              .subtract(const Duration(days: 1)),
          body: 'A goal is due tomorrow. Open GoalX to review your plan.',
          payload: _goalPayload(goal, 'target'),
        ),
      ];

      for (final reminder in scheduleCandidates) {
        if (reminder.when.isBefore(now)) {
          continue;
        }
        await _scheduleOne(
          id: reminder.id,
          when: reminder.when,
          title: 'Goal reminder',
          body: reminder.body,
          payload: reminder.payload,
          throwOnFailure: throwOnFailure,
        );
      }
    }

    await _scheduleGoalPulseReminder(
      goal,
      throwOnFailure: throwOnFailure,
    );
  }

  Future<void> _scheduleRecurringGoalReminders(
    SavingsGoal goal, {
    required DateTime now,
    required Iterable<GoalOccurrence> occurrences,
    bool throwOnFailure = false,
  }) async {
    final reminders = _recurringReminderCandidates(
      goal,
      now,
      occurrences: occurrences,
    );
    for (final reminder in reminders) {
      if (Platform.isIOS) {
        final pending = await _plugin.pendingNotificationRequests();
        if (pending.length >= _iosPendingRequestSoftLimit) return;
      }
      await _scheduleOne(
        id: reminder.id,
        when: reminder.when,
        title: 'Recurring goal reminder',
        body: reminder.body,
        payload: reminder.payload,
        throwOnFailure: throwOnFailure,
      );
    }
  }

  static List<_ScheduledReminder> _recurringReminderCandidates(
    SavingsGoal goal,
    DateTime now, {
    Iterable<GoalOccurrence> occurrences = const [],
  }) {
    if (!goal.isRecurring ||
        goal.archived ||
        goal.completed ||
        goal.remindersMuted ||
        GoalScheduleService.validate(goal) != null) {
      return const [];
    }

    final current = GoalScheduleService.currentWindow(goal, now);
    if (current == null) return const [];
    final next = GoalScheduleService.nextWindow(goal, now);
    final windows = <GoalCycleWindow>[current, if (next != null) next];
    final closedOccurrenceUuids = occurrences
        .where(
            (occurrence) => occurrence.deletedAt == null && occurrence.isClosed)
        .map((occurrence) => occurrence.uuid)
        .toSet();
    final remindersByTime = <int, _ScheduledReminder>{};

    for (final window in windows) {
      if (closedOccurrenceUuids.contains(window.occurrenceUuid)) continue;
      final dueAt = DateTime(
        window.dueDate.year,
        window.dueDate.month,
        window.dueDate.day,
        9,
      );
      final payload = _goalPayload(
        goal,
        'occurrence/${window.occurrenceUuid}',
      );
      final candidates = <_ScheduledReminder>[
        _ScheduledReminder(
          id: _occurrenceNotificationId(goal, window, 1),
          when: dueAt.subtract(const Duration(days: 1)),
          body: 'A recurring goal check-in is due tomorrow. '
              'Open GoalX to review your plan. No money moves automatically.',
          payload: payload,
        ),
        _ScheduledReminder(
          id: _occurrenceNotificationId(goal, window, 2),
          when: dueAt,
          body: 'A recurring goal cycle is due today. '
              'Open GoalX to review your plan. No money moves automatically.',
          payload: payload,
        ),
      ];

      for (final reminder in candidates) {
        if (reminder.when.isBefore(now)) continue;
        // Daily schedules can make the current due-time and the next cycle's
        // preparation reminder identical. One notification is enough.
        remindersByTime.putIfAbsent(
          reminder.when.millisecondsSinceEpoch,
          () => reminder,
        );
      }
    }

    final reminders = remindersByTime.values.toList()
      ..sort((a, b) => a.when.compareTo(b.when));
    return reminders;
  }

  @visibleForTesting
  static List<({int id, DateTime when, String body, String payload})>
      recurringReminderPlanForTesting(
    SavingsGoal goal,
    DateTime now, {
    Iterable<GoalOccurrence> occurrences = const [],
  }) =>
          _recurringReminderCandidates(
            goal,
            now,
            occurrences: occurrences,
          )
              .map(
                (item) => (
                  id: item.id,
                  when: item.when,
                  body: item.body,
                  payload: item.payload!,
                ),
              )
              .toList(growable: false);

  Future<void> _scheduleGoalPulseReminder(
    SavingsGoal goal, {
    bool throwOnFailure = false,
  }) async {
    final id = _goalNotificationId(goal, 4);
    await _plugin.cancel(id);
    final day = goal.checkInDay;
    if (day == null ||
        goal.monthlyCommitment == null ||
        goal.pulsePaused ||
        goal.isRecurring ||
        goal.remindersMuted ||
        goal.archived ||
        goal.completed) {
      return;
    }

    final now = DateTime.now();
    var next = DateTime(now.year, now.month, day, 9);
    if (!next.isAfter(now)) next = DateTime(now.year, now.month + 1, day, 9);
    await _scheduleOne(
      id: id,
      when: next,
      title: 'Goal Pulse check-in',
      body: 'Review this month’s progress in GoalX. '
          'No money moves automatically.',
      payload: _goalPayload(goal, 'pulse'),
      matchDateTimeComponents: fln.DateTimeComponents.dayOfMonthAndTime,
      throwOnFailure: throwOnFailure,
    );
  }

  Future<void> showMilestoneAlert(
    SavingsGoal goal,
    int milestonePercent, {
    required String ownerUid,
    required int ownerEpoch,
  }) async {
    bool isCurrentSession() =>
        _ownerGuard.isActiveFor(ownerUid) &&
        _ownerGuard.sessionEpoch == ownerEpoch;

    if (!isCurrentSession()) return;
    // Initialization may outlive sign-out; it must not hold the owner lease.
    if (!await ensureInitialized()) return;
    if (!isCurrentSession()) return;

    try {
      await _ownerGuard.runOwned(ownerUid, () async {
        if (_ownerGuard.sessionEpoch != ownerEpoch) return;
        if (!_isEnabled || !_milestonesEnabled || kIsWeb) return;
        if (goal.archived || goal.completed || goal.remindersMuted) return;

        final key = 'goal_milestone_${goal.uuid}';
        final last = StorageManager().readData<int>(key) ?? 0;
        if (milestonePercent <= last) return;
        final body =
            'Nice work — one of your goals reached $milestonePercent%.';

        final status = await capabilityStatus();
        _ownerGuard.assertOwner(ownerUid);
        if (!status.canNotify) {
          if (Get.context != null) {
            CommonUtils.showCommonToast('Milestone reached', body);
            await StorageManager().writeData(key, milestonePercent);
          }
          return;
        }

        await _plugin.show(
          _goalNotificationId(goal, 3),
          'Milestone reached',
          body,
          _notificationDetails(),
        );
        _ownerGuard.assertOwner(ownerUid);
        await StorageManager().writeData(key, milestonePercent);
      });
    } catch (e) {
      CommonUtils.printLog('Failed to show milestone notification: $e');
    }
  }

  Future<void> _scheduleOne({
    required int id,
    required DateTime when,
    required String title,
    required String body,
    String? payload,
    fln.DateTimeComponents? matchDateTimeComponents,
    bool throwOnFailure = false,
  }) async {
    try {
      final tzWhen = tz.TZDateTime.from(when.toLocal(), tz.local);
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        tzWhen,
        _notificationDetails(),
        androidScheduleMode: fln.AndroidScheduleMode.inexactAllowWhileIdle,
        payload: payload,
        matchDateTimeComponents: matchDateTimeComponents,
      );
    } catch (e) {
      CommonUtils.printLog('Failed to schedule notification: $e');
      if (throwOnFailure) rethrow;
    }
  }

  fln.NotificationDetails _notificationDetails() {
    final android = fln.AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: 'Goal reminders and milestone alerts',
      importance: fln.Importance.defaultImportance,
      priority: fln.Priority.defaultPriority,
    );
    const ios = fln.DarwinNotificationDetails();
    const mac = fln.DarwinNotificationDetails();
    return fln.NotificationDetails(android: android, iOS: ios, macOS: mac);
  }

  Future<void> cancelAllNotifications({bool throwOnFailure = false}) async {
    if (!await ensureInitialized()) {
      if (throwOnFailure) {
        throw StateError('Notification service is unavailable.');
      }
      return;
    }
    if (kIsWeb) return;
    try {
      await _plugin.cancelAll();
    } catch (e) {
      CommonUtils.printLog('Failed to cancel all notifications: $e');
      if (throwOnFailure) rethrow;
    }
  }

  Future<void> rescheduleAllGoalReminders({
    bool throwOnFailure = false,
  }) {
    final operation = _goalReminderReconcileQueue.then(
      (_) => _performGoalReminderReconciliation(
        throwOnFailure: throwOnFailure,
      ),
    );
    _goalReminderReconcileQueue = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  Future<void> _performGoalReminderReconciliation({
    required bool throwOnFailure,
  }) async {
    if (!await ensureInitialized()) {
      if (throwOnFailure) {
        throw StateError('Notification service is unavailable.');
      }
      return;
    }
    if (kIsWeb) return;

    try {
      final goals = await DBHelper.mInstance.getAllGoals();
      final now = DateTime.now();
      _isBulkRescheduling = true;

      // Reconcile from the platform's pending queue, not just today's local
      // rows. This removes reminders left by a deleted, archived, restored, or
      // remotely muted goal while preserving unrelated app notifications.
      final pendingBefore = await _plugin.pendingNotificationRequests();
      final staleGoalRequestIds = _goalReminderRequestIds(
        pendingBefore.map((request) => (
              id: request.id,
              payload: request.payload,
            )),
      );
      for (final id in staleGoalRequestIds) {
        await _plugin.cancel(id);
      }

      if (Platform.isIOS) {
        goals.sort((a, b) {
          final aDate = _nextReminderDate(a, now);
          final bDate = _nextReminderDate(b, now);
          return aDate.compareTo(bDate);
        });
      }

      try {
        for (final goal in goals) {
          if (Platform.isIOS) {
            final pending = await _plugin.pendingNotificationRequests();
            if (pending.length >= _iosPendingRequestSoftLimit) break;
          }
          await scheduleGoalReminder(
            goal,
            throwOnFailure: throwOnFailure,
          );
        }
        await reconcileAccountMaturityReminders(
          throwOnFailure: throwOnFailure,
        );
      } finally {
        _isBulkRescheduling = false;
      }
    } catch (e) {
      _isBulkRescheduling = false;
      CommonUtils.printLog('Failed to reschedule all goal reminders: $e');
      if (throwOnFailure) rethrow;
    }
  }

  /// Schedules 30-day and 7-day local maturity reminders for active accounts
  /// with a future [Account.maturityDate], cleaning up stale account alerts.
  Future<void> reconcileAccountMaturityReminders({
    bool throwOnFailure = false,
  }) async {
    if (!await ensureInitialized()) {
      if (throwOnFailure) {
        throw StateError('Notification service is unavailable.');
      }
      return;
    }
    if (kIsWeb) return;

    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (_isAccountReminderPayload(request.payload)) {
          await _plugin.cancel(request.id);
        }
      }

      if (!_isEnabled || !_goalRemindersEnabled) return;
      if (!(await capabilityStatus()).canNotify) {
        if (throwOnFailure) {
          throw StateError('Notifications are blocked in device settings.');
        }
        return;
      }

      final accounts = await DBHelper.mInstance.getAllAccounts();
      final now = DateTime.now();
      final activeWithMaturity = accounts
          .where((a) =>
              a.deletedAt == null && !a.archived && a.maturityDate != null)
          .toList()
        ..sort((a, b) => a.maturityDate!.compareTo(b.maturityDate!));

      for (final account in activeWithMaturity) {
        if (Platform.isIOS) {
          final currentPending = await _plugin.pendingNotificationRequests();
          if (currentPending.length >= _iosPendingRequestSoftLimit) break;
        }
        final reminders = AccountMaturityService.reminderDates(
          account.maturityDate!,
          now,
        );
        for (var i = 0; i < reminders.length; i++) {
          final reminder = reminders[i];
          await _scheduleOne(
            id: _accountMaturityNotificationId(account, i + 1),
            when: reminder.when,
            title: 'Account maturity upcoming',
            body:
                '${account.name} matures in ${reminder.daysBefore} days. Review where to deploy it next.',
            payload: _accountPayload(account),
            throwOnFailure: throwOnFailure,
          );
        }
      }
    } catch (e) {
      CommonUtils.printLog('Failed to reconcile account maturity reminders: $e');
      if (throwOnFailure) rethrow;
    }
  }

  static DateTime _nextReminderDate(SavingsGoal goal, DateTime now) {
    if (goal.isRecurring) {
      return GoalScheduleService.currentWindow(goal, now)?.dueDate ??
          DateTime(9999);
    }
    return goal.targetDate ?? DateTime(9999);
  }
}

class _ScheduledReminder {
  const _ScheduledReminder({
    required this.id,
    required this.when,
    required this.body,
    this.payload,
  });

  final int id;
  final DateTime when;
  final String body;
  final String? payload;
}
