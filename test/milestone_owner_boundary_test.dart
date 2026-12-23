import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    as fln;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/data/local/hive/adapters/user_profile_adapter.dart';
import 'package:goal_x/data/local/hive/hive_box_names.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/user_profile.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/storage/storage_manager.dart';
import 'package:goal_x/widgets/app_message_host.dart';
import 'package:hive/hive.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  const notificationChannel =
      MethodChannel('dexterous.com/flutter/local_notifications');
  late Directory directory;
  late FinanceOwnerGuard guard;
  String? authUid;

  Future<void> drainStorageQueue() async {
    await Future<void>.delayed(Duration.zero);
    await GetStorage().queue.add<void>(() async {});
    await Future<void>.delayed(Duration.zero);
  }

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('goalx-milestone-owner-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (_) async => directory.path);
    await GetStorage.init();
    if (!Hive.isAdapterRegistered(UserProfileAdapter.typeIdValue)) {
      Hive.registerAdapter(UserProfileAdapter());
    }
  });

  setUp(() async {
    await binding.runAsync(() async {
      Get.testMode = true;
      await GetStorage().erase();
      await drainStorageQueue();
      Hive.init(directory.path);
      final stateBox = await Hive.openBox<Map>(HiveBoxNames.financeOwnerState);
      final archiveBox =
          await Hive.openBox<Map>(HiveBoxNames.financeOwnerArchive);
      final profileBox =
          await Hive.openBox<UserProfile>(HiveBoxNames.userProfiles);
      final dataBoxes = <FinanceOwnerDataBox>[
        FinanceOwnerDataBox.fromBox(HiveBoxNames.userProfiles, profileBox),
      ];
      for (final name in const [
        HiveBoxNames.savingsGoals,
        HiveBoxNames.accounts,
        HiveBoxNames.transactions,
        HiveBoxNames.conversations,
        HiveBoxNames.ledgerMutations,
        HiveBoxNames.syncOutbox,
        HiveBoxNames.accountBalanceEvents,
        HiveBoxNames.goalOccurrences,
        HiveBoxNames.reviewedActionReceipts,
      ]) {
        dataBoxes.add(FinanceOwnerDataBox.fromBox(
          name,
          await Hive.openBox<Map>(name),
        ));
      }
      authUid = 'owner-a';
      await profileBox.put(
        1,
        UserProfile(
          firebaseUid: authUid!,
          name: 'Test owner',
          preferredCurrency: 'INR',
          createdAt: DateTime.utc(2026),
        ),
      );
      guard = FinanceOwnerGuard.forTesting(
        store: FinanceOwnerStore(
          stateBox: stateBox,
          archiveBox: archiveBox,
          dataBoxes: dataBoxes,
        ),
        currentAuthUid: () => authUid,
      );
      await guard.initializeWithResolvedAuth(authUid);
      await StorageManager().writeData('notifications_enabled', true);
      await StorageManager()
          .writeData('notifications_milestones_enabled', true);
    });
  });

  tearDown(() async {
    await binding.runAsync(() async {
      Get.reset();
      await GetStorage().erase();
      await drainStorageQueue();
      await Hive.deleteFromDisk();
    });
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    await directory.delete(recursive: true);
  });

  testWidgets('delayed initialization cannot recreate a deleted owner marker',
      (tester) async {
    await _pumpMessageHost(tester);
    final goal = _goal('goal-a');
    await tester.runAsync(() async {
      final initialized = Completer<void>();
      final service = _ControlledNotificationService(
        ownerGuard: guard,
        initialization: initialized,
      );
      await _seedUnrelatedSettings();
      final unrelatedBefore = _unrelatedSettings();
      final pending = service.showMilestoneAlert(
        goal,
        25,
        ownerUid: 'owner-a',
        ownerEpoch: guard.sessionEpoch,
      );
      await service.initializationStarted.future;
      await guard.beginTransition();
      authUid = null;
      await guard.reconcileAfterAuth(null);
      await guard.discardArchivedOwner('owner-a');
      await StorageManager().removeData('goal_milestone_${goal.uuid}');

      initialized.complete();
      await pending;

      expect(GetStorage().read<int>('goal_milestone_${goal.uuid}'), isNull);
      expect(guard.isActiveFor('owner-a'), isFalse);
      expect(service.capabilityCalls, 0);
      expect(_unrelatedSettings(), unrelatedBefore);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('old callback stays stale after the same owner signs in again',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final service = _ControlledNotificationService(ownerGuard: guard);
      final oldEpoch = guard.sessionEpoch;
      await guard.beginTransition();
      authUid = null;
      await guard.reconcileAfterAuth(null);
      await guard.beginTransition();
      authUid = 'owner-a';
      await guard.reconcileAfterAuth(authUid);
      expect(guard.isActiveFor('owner-a'), isTrue);
      expect(guard.sessionEpoch, isNot(oldEpoch));

      await service.showMilestoneAlert(
        _goal('goal-a'),
        25,
        ownerUid: 'owner-a',
        ownerEpoch: oldEpoch,
      );

      expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
      expect(service.initializationCalls, 0);
      expect(service.capabilityCalls, 0);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('admitted milestone settles before owner cleanup can proceed',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final capability = Completer<void>();
      final service = _ControlledNotificationService(
        ownerGuard: guard,
        capability: capability,
      );
      await _seedUnrelatedSettings();
      final unrelatedBefore = _unrelatedSettings();
      final pending = service.showMilestoneAlert(
        _goal('goal-a'),
        25,
        ownerUid: 'owner-a',
        ownerEpoch: guard.sessionEpoch,
      );
      await service.capabilityStarted.future;
      var transitionFinished = false;
      final transition = guard.beginTransition().then((_) {
        transitionFinished = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(guard.isTransitioning, isTrue);
      expect(transitionFinished, isFalse);
      expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);

      capability.complete();
      await pending;
      await transition;
      expect(transitionFinished, isTrue);
      expect(GetStorage().read<int>('goal_milestone_goal-a'), 25);

      authUid = null;
      await guard.reconcileAfterAuth(null);
      await guard.discardArchivedOwner('owner-a');
      await StorageManager().removeData('goal_milestone_goal-a');
      await drainStorageQueue();
      expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
      expect(_unrelatedSettings(), unrelatedBefore);
    });
    await tester.pumpAndSettle();
  });

  testWidgets(
      'cancelled owner transition retains markers and permits fresh work',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      await StorageManager().writeData('goal_milestone_goal-a', 25);
      await _seedUnrelatedSettings();
      final unrelatedBefore = _unrelatedSettings();
      final oldEpoch = guard.sessionEpoch;
      final service = _ControlledNotificationService(ownerGuard: guard);
      await guard.beginTransition();
      await guard.reconcileAfterAuth('owner-a');

      await service.showMilestoneAlert(
        _goal('goal-a'),
        50,
        ownerUid: 'owner-a',
        ownerEpoch: oldEpoch,
      );
      expect(GetStorage().read<int>('goal_milestone_goal-a'), 25);
      expect(service.capabilityCalls, 0);
      await service.showMilestoneAlert(
        _goal('goal-a'),
        50,
        ownerUid: 'owner-a',
        ownerEpoch: guard.sessionEpoch,
      );
      expect(GetStorage().read<int>('goal_milestone_goal-a'), 50);
      expect(service.capabilityCalls, 1);
      expect(_unrelatedSettings(), unrelatedBefore);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('rejected transition keeps existing milestone and preferences',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      await StorageManager().writeData('goal_milestone_goal-a', 25);
      await _seedUnrelatedSettings();
      final unrelatedBefore = _unrelatedSettings();
      final oldEpoch = guard.sessionEpoch;
      await expectLater(
        guard.beginTransition(beforeArchive: () async {
          throw StateError('Final sync rejected');
        }),
        throwsStateError,
      );
      expect(guard.isActiveFor('owner-a'), isTrue);
      final service = _ControlledNotificationService(ownerGuard: guard);
      await service.showMilestoneAlert(
        _goal('goal-a'),
        50,
        ownerUid: 'owner-a',
        ownerEpoch: oldEpoch,
      );
      expect(GetStorage().read<int>('goal_milestone_goal-a'), 25);
      expect(service.capabilityCalls, 0);
      expect(_unrelatedSettings(), unrelatedBefore);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('external auth change during capability lookup rejects the write',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final capability = Completer<void>();
      final service = _ControlledNotificationService(
        ownerGuard: guard,
        capability: capability,
      );
      await _seedUnrelatedSettings();
      final unrelatedBefore = _unrelatedSettings();
      final pending = service.showMilestoneAlert(
        _goal('goal-a'),
        25,
        ownerUid: 'owner-a',
        ownerEpoch: guard.sessionEpoch,
      );
      await service.capabilityStarted.future;
      authUid = 'owner-b';
      capability.complete();
      await pending;
      expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
      expect(_unrelatedSettings(), unrelatedBefore);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('current owner records progress once without lowering a marker',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final service = _ControlledNotificationService(ownerGuard: guard);
      final epoch = guard.sessionEpoch;
      for (final milestone in [25, 25, 10]) {
        await service.showMilestoneAlert(
          _goal('goal-a'),
          milestone,
          ownerUid: 'owner-a',
          ownerEpoch: epoch,
        );
      }
      expect(GetStorage().read<int>('goal_milestone_goal-a'), 25);
      expect(service.capabilityCalls, 1);
    });
    await tester.pumpAndSettle();
  });

  testWidgets('owner transition waits for the admitted platform show call',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousNotificationPlatform = _registeredNotificationPlatform();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      fln.AndroidFlutterLocalNotificationsPlugin.registerWith();
      final showStarted = Completer<void>();
      final releaseShow = Completer<void>();
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(notificationChannel, (call) async {
        calls.add(call);
        if (!showStarted.isCompleted) showStarted.complete();
        await releaseShow.future;
        return null;
      });
      try {
        final service = _ControlledNotificationService(
          ownerGuard: guard,
          canNotify: true,
        );
        await _seedUnrelatedSettings();
        final unrelatedBefore = _unrelatedSettings();
        final pending = service.showMilestoneAlert(
          _goal('goal-a'),
          25,
          ownerUid: 'owner-a',
          ownerEpoch: guard.sessionEpoch,
        );
        await showStarted.future.timeout(const Duration(seconds: 10));
        expect(calls, hasLength(1));
        expect(calls.single.method, 'show');
        expect(calls.single.arguments['title'], 'Milestone reached');
        expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
        var transitionFinished = false;
        final transition = guard.beginTransition().then((_) {
          transitionFinished = true;
        });
        await Future<void>.delayed(Duration.zero);
        expect(guard.isTransitioning, isTrue);
        expect(transitionFinished, isFalse);

        releaseShow.complete();
        await pending;
        await transition;
        expect(transitionFinished, isTrue);
        expect(GetStorage().read<int>('goal_milestone_goal-a'), 25);
        expect(_unrelatedSettings(), unrelatedBefore);
      } finally {
        if (!releaseShow.isCompleted) releaseShow.complete();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(notificationChannel, null);
        debugDefaultTargetPlatformOverride = previousPlatform;
        if (previousNotificationPlatform != null) {
          fln.FlutterLocalNotificationsPlatform.instance =
              previousNotificationPlatform;
          expect(fln.FlutterLocalNotificationsPlatform.instance,
              same(previousNotificationPlatform));
        }
      }
    });
    await tester.pumpAndSettle();
  });

  testWidgets('auth change during platform show prevents the milestone write',
      (tester) async {
    await _pumpMessageHost(tester);
    await tester.runAsync(() async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousNotificationPlatform = _registeredNotificationPlatform();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      fln.AndroidFlutterLocalNotificationsPlugin.registerWith();
      final showStarted = Completer<void>();
      final releaseShow = Completer<void>();
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(notificationChannel, (call) async {
        calls.add(call);
        if (!showStarted.isCompleted) showStarted.complete();
        await releaseShow.future;
        return null;
      });
      try {
        final service = _ControlledNotificationService(
          ownerGuard: guard,
          canNotify: true,
        );
        await _seedUnrelatedSettings();
        final unrelatedBefore = _unrelatedSettings();
        final pending = service.showMilestoneAlert(
          _goal('goal-a'),
          25,
          ownerUid: 'owner-a',
          ownerEpoch: guard.sessionEpoch,
        );
        await showStarted.future.timeout(const Duration(seconds: 10));
        expect(calls, hasLength(1));
        expect(calls.single.method, 'show');
        expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
        authUid = 'owner-b';
        releaseShow.complete();
        await pending;

        expect(GetStorage().read<int>('goal_milestone_goal-a'), isNull);
        expect(_unrelatedSettings(), unrelatedBefore);
      } finally {
        if (!releaseShow.isCompleted) releaseShow.complete();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(notificationChannel, null);
        debugDefaultTargetPlatformOverride = previousPlatform;
        if (previousNotificationPlatform != null) {
          fln.FlutterLocalNotificationsPlatform.instance =
              previousNotificationPlatform;
          expect(fln.FlutterLocalNotificationsPlatform.instance,
              same(previousNotificationPlatform));
        }
      }
    });
    await tester.pumpAndSettle();
  });
}

fln.FlutterLocalNotificationsPlatform? _registeredNotificationPlatform() {
  try {
    final platform = fln.FlutterLocalNotificationsPlatform.instance;
    debugPrint('Notification platform before test: ${platform.runtimeType}');
    return platform;
  } catch (_) {
    // The plugin's late registry is unset in a fresh test-file worker and has
    // no unregister API. Registration then remains local to this worker only.
    debugPrint('Notification platform before test: unregistered');
    return null;
  }
}

Future<void> _seedUnrelatedSettings() async {
  await StorageManager().writeData('goal_milestone_goal-b', 75);
  await StorageManager()
      .writeData('notifications_goal_reminders_enabled', false);
  await StorageManager().writeData('selected_currency', 'INR');
}

Map<String, dynamic> _unrelatedSettings() => {
      for (final key in const [
        'goal_milestone_goal-b',
        'notifications_enabled',
        'notifications_goal_reminders_enabled',
        'notifications_milestones_enabled',
        'selected_currency',
      ])
        key: GetStorage().read<dynamic>(key),
    };

SavingsGoal _goal(String uuid) => SavingsGoal(
      uuid: uuid,
      title: 'Test saving goal',
      type: GoalType.emergency.name,
      targetAmount: 100,
      targetDate: DateTime.utc(2026, 12),
      priority: Priority.high.name,
      created_at: DateTime.utc(2026),
    );

Future<void> _pumpMessageHost(WidgetTester tester) async {
  await tester.pumpWidget(GetMaterialApp(
    builder: (context, child) =>
        AppMessageHost(child: child ?? const SizedBox.shrink()),
    home: const Scaffold(body: Text('Savings')),
  ));
  await tester.pump();
}

class _ControlledNotificationService extends NotificationService {
  _ControlledNotificationService({
    required FinanceOwnerGuard ownerGuard,
    this.initialization,
    this.capability,
    this.canNotify = false,
  }) : super(ownerGuard: ownerGuard);

  final Completer<void>? initialization;
  final Completer<void>? capability;
  final bool canNotify;
  final initializationStarted = Completer<void>();
  final capabilityStarted = Completer<void>();
  int initializationCalls = 0;
  int capabilityCalls = 0;

  @override
  Future<bool> ensureInitialized() async {
    initializationCalls++;
    if (!initializationStarted.isCompleted) initializationStarted.complete();
    await initialization?.future;
    return true;
  }

  @override
  Future<NotificationCapabilityStatus> capabilityStatus() async {
    capabilityCalls++;
    if (!capabilityStarted.isCompleted) capabilityStarted.complete();
    await capability?.future;
    return NotificationCapabilityStatus(
      supported: true,
      appAllowed: canNotify,
      channelAllowed: canNotify,
      isAndroid: true,
    );
  }
}
