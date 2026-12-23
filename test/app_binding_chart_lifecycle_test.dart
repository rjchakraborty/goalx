import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/binding/app_binding.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/archived_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/firebase/firebase_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/modules/ai_chatbot/controllers/conversation_list_controller.dart';
import 'package:goal_x/modules/billing/controllers/credit_controller.dart';
import 'package:goal_x/services/app_refresh_service.dart';
import 'package:goal_x/services/finance_owner_guard.dart';
import 'package:goal_x/services/flow_log_store_io.dart';
import 'package:goal_x/services/intent_handler_service.dart';
import 'package:goal_x/services/ledger_service.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/services/recurring_goal_service.dart';
import 'package:goal_x/services/sync_outbox_service.dart';
import 'package:goal_x/storage/key_value_store.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory directory;
  late AccountTransaction first;
  final db = DBHelper.mInstance;

  setUpAll(() async {
    FinanceOwnerGuard.enableUnitTestBypass();
    directory = await Directory.systemTemp.createTemp('chart_route_lifecycle_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => directory.path);
    await GoalXKeyValueStore.initialize();
    await GetStorage().write(
        'selected_currency',
        jsonEncode(Currency(
          name: 'USD',
          symbol: '\$',
          exchangeRateToUSD: 1,
        ).toJson()));
    final account = Account(
        uuid: 'route-account',
        name: 'Recorded account',
        accountType: AccountType.bankSavings.name,
        currentBalance: 100);
    await db.putAccount(account);
    final goal = SavingsGoal(
        uuid: 'route-goal',
        title: 'Recorded goal',
        type: GoalType.custom.name,
        priority: Priority.medium.name,
        targetAmount: 1000,
        targetDate: DateTime(2030));
    await db.putGoal(goal);
    final now = DateTime.now();
    for (var day = 1; day <= 3; day++) {
      final tx = AccountTransaction(
          uuid: 'route-record-$day',
          accountId: account.id,
          accountUuid: account.uuid,
          goalUuid: goal.uuid,
          amount: 2,
          type: TransactionType.credit.name,
          date: DateTime(now.year, now.month, day));
      await db.putTransaction(tx);
      if (day == 1) first = tx;
    }
  });

  tearDownAll(() async {
    await Hive.close();
    await writeFlowBreadcrumb(
        '{"flow":"test.chart_route_lifecycle","stage":"cleanup"}');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  testWidgets(
      'AppBinding retains chart controllers after the startup route is removed',
      (tester) async {
    Get.testMode = true;
    Get.put<FirebaseController>(_NoFirebase(), permanent: true);
    Get.put<UserProfileController>(_NoProfileSync(), permanent: true);
    Get.put<GoalController>(_NoGoals(), permanent: true);
    Get.put<AppRefreshService>(AppRefreshService(), permanent: true);
    Get.put<LedgerService>(LedgerService(), permanent: true);
    // These services are unrelated to the chart. Register only their factories
    // so the actual binding cannot initialize Firebase or notification plugins.
    Get.lazyPut<IntentHandlerService>(
        () => throw StateError('Unexpected intent service'));
    Get.lazyPut<NotificationService>(
        () => throw StateError('Unexpected notification service'));
    Get.lazyPut<SyncOutboxService>(
        () => throw StateError('Unexpected outbox service'));
    Get.lazyPut<RecurringGoalService>(
        () => throw StateError('Unexpected recurring service'));
    Get.lazyPut<CreditController>(
        () => throw StateError('Unexpected allowance service'));
    Get.lazyPut<ConversationListController>(
        () => throw StateError('Unexpected chat service'));
    Get.lazyPut<ArchivedController>(
        () => throw StateError('Unexpected archive controller'));
    Get.put<AccountController>(AccountController(), permanent: true);

    Route<dynamic>? startupRoute;
    TransactionController? startupTransactions;
    HomeController? startupHome;
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() async {
      Get.delete<HomeController>(force: true);
      Get.delete<TransactionController>(force: true);
      await tester.pumpWidget(const SizedBox.shrink());
      Get.reset();
    });
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
            () async => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.pumpWidget(GetMaterialApp(
      initialBinding: AppBinding(),
      initialRoute: '/startup',
      getPages: [
        GetPage(
            name: '/startup',
            page: () => Builder(builder: (context) {
                  startupRoute = ModalRoute.of(context);
                  startupTransactions ??= TransactionController.to;
                  startupHome ??= HomeController.to;
                  return Scaffold(
                      body: TextButton(
                          onPressed: () => Get.toNamed('/dashboard'),
                          child: const Text('Open Dashboard')));
                })),
        GetPage(
            name: '/dashboard',
            page: () => const Scaffold(body: _SubscribedProbe())),
      ],
    ));
    await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 100)));
    await settle();
    await tester.tap(find.text('Open Dashboard'));
    await settle();
    final dashboard = tester.state(find.byType(_SubscribedProbe));
    expect(find.text('6.00 USD'), findsOneWidget);

    // Remove the real GetPageRoute while the pushed Dashboard remains mounted.
    // No explicit Get.delete, fake controller publication, or chart refilter.
    Get.key.currentState!.removeRoute(startupRoute!);
    await settle();
    final currentTransactions = TransactionController.to;
    final currentHome = HomeController.to;
    final edited = AccountTransaction.fromJson(first.toJson())..amount = 3;
    await tester.runAsync(() async {
      await db.putTransaction(edited);
      await currentTransactions.fetchTransactions();
    });
    currentHome.selectedCurrency.value =
        Currency(name: 'EUR', symbol: '€', exchangeRateToUSD: 1);
    await settle();
    expect(find.text('7.00 EUR'), findsOneWidget);
    expect(identical(startupTransactions, currentTransactions), isTrue);
    expect(identical(startupHome, currentHome), isTrue);
    expect(identical(dashboard, tester.state(find.byType(_SubscribedProbe))),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}

class _SubscribedProbe extends StatefulWidget {
  const _SubscribedProbe();
  @override
  State<_SubscribedProbe> createState() => _SubscribedProbeState();
}

class _SubscribedProbeState extends State<_SubscribedProbe> {
  late final TransactionController transactions;
  late final HomeController home;
  @override
  void initState() {
    super.initState();
    transactions = TransactionController.to;
    home = HomeController.to;
  }

  @override
  Widget build(BuildContext context) => Obx(() => Text(
      '${transactions.transactions.fold<double>(0, (a, b) => a + b.amount).toStringAsFixed(2)} ${home.selectedCurrency.value?.name}'));
}

class _NoFirebase extends FirebaseController {
  @override
  // This component test does not initialize the Firebase platform.
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _NoProfileSync extends UserProfileController {
  @override
  // This component test reads only its temporary local ledger.
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
}

class _NoGoals extends GoalController {
  @override
  // Goal cards are unrelated to the controller lifetime under test.
  // ignore: must_call_super
  void onInit() {}
  @override
  void onClose() {}
  @override
  Future<List<SavingsGoal>> fetchGoals() async => const [];
}
