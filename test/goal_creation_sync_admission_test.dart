import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/data/local/hive/hive_initializer.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:hive/hive.dart';

class _Goals extends GoalController {
  @override
  // Skip unrelated startup; persistence and refresh use production code.
  // ignore: must_call_super
  void onInit() {}
}

class _Transactions extends TransactionController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

// Hold the real admission queue without making any Firebase success claim.
// The outbox entry is written to real Hive by inherited markDirty().
class _HeldUpload extends SyncOutboxService {
  final started = Completer<void>();
  final release = Completer<void>();
  Future<void>? pending;

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<void> drainAfterCurrent() {
    return pending ??= FinanceOwnerGuard.instance.detachedFinancial(() =>
        FinanceOwnerGuard.instance.runFinancial(() async {
          started.complete();
          await release.future;
        }));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;

  setUpAll(() async {
    Get.testMode = true;
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('goal-create-admission-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
  });

  tearDownAll(() async {
    Get.reset();
    await Hive.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  test('goal creation and presentation finish before queued upload admission',
      () async {
    final db = DBHelper.mInstance;
    await db.clearFinanceData();
    final goals = Get.put<GoalController>(_Goals());
    Get.put<TransactionController>(_Transactions());
    final upload = Get.put<SyncOutboxService>(_HeldUpload()) as _HeldUpload;
    final goal = SavingsGoal(
      uuid: 'local-first-goal',
      title: 'Local first',
      type: 'custom',
      priority: 'medium',
      targetAmount: 20,
      targetDate: DateTime(2030),
    );
    var completed = false;
    final creation = goals.addGoal(goal).then((_) => completed = true);
    try {
      await upload.started.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(completed, isTrue,
          reason: 'Local creation waited behind the queued cloud upload');
      expect(goals.goals.single.uuid, goal.uuid);
      expect(goals.dashboardGoals.single.uuid, goal.uuid);
      expect(goals.goalAddedCount.value, 1);
      expect(HiveInitializer.instance.goalBox.values.single.uuid, goal.uuid);
      expect(HiveInitializer.instance.syncOutboxBox.values.single['uuid'],
          goal.uuid);
    } finally {
      upload.release.complete();
      await upload.pending;
      await creation;
    }
    expect((await db.getAllGoals()).single.uuid, goal.uuid);
  });
}
