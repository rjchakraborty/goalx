import 'package:goal_x/widgets/goalx_avatar_art.dart';
import 'support/avatar_art.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/screens/accounts_screen.dart';
import 'package:goal_x/screens/dashboard_screen.dart';
import 'package:goal_x/screens/home_screen.dart';
import 'package:goal_x/screens/plan_screen.dart';
import 'package:goal_x/screens/settings_screen.dart';
import 'package:goal_x/services/notification_service.dart';
import 'package:goal_x/storage/storage_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  setUpAll(() async {
    storageDirectory = await Directory.systemTemp.createTemp(
      'goalx_home_chrome_test_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async {
      return storageDirectory.path;
    });
    await GetStorage.init();
  });

  setUp(() {
    Get.testMode = true;
    // These layout cases only read preferences. Reset their in-memory fixture
    // without scheduling GetStorage's unawaited disk/backup flush at teardown.
    GetStorage().listenable.value.clear();
    // A saved preference also prevents locale detection from writing a new
    // default while the Settings layout is built.
    GetStorage().writeInMemory('selected_currency',
        jsonEncode(StorageManager.supportedCurrencies.first.toJson()));
  });

  tearDown(() {
    Get.reset();
    GetStorage().listenable.value.clear();
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    await storageDirectory.delete(recursive: true);
  });

  testWidgets('hidden Accounts motion pauses and resumes its mounted phase',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    _registerDependencies();
    AccountController.to.accounts.clear();
    UserProfileController.to.initialFinanceSyncState.value =
        InitialFinanceSyncState.idle;
    await tester.pumpWidget(const GetMaterialApp(home: HomeScreen()));
    await precacheAvatarArt(tester);
    await tester.pump();
    final art = find.byKey(const ValueKey('goalx-avatar-accounts'),
        skipOffstage: false);
    AnimationController animation() =>
        (tester.widget<CustomPaint>(art).painter! as GoalXAvatarPainter)
            .animation as AnimationController;
    expect(art, findsOneWidget);
    expect(animation().value, 0);
    expect(animation().isAnimating, isFalse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(animation().value, 0);
    await tester.tap(find.bySemanticsLabel('Accounts'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final phase = animation().value;
    expect(phase, inExclusiveRange(0, 1));
    await tester.tap(find.bySemanticsLabel('Plan'));
    await tester.pump();
    final paused = animation().value;
    expect(animation().isAnimating, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(animation().value, paused);
    await tester.tap(find.bySemanticsLabel('Accounts'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(animation().value, greaterThan(paused));
    await tester.pumpAndSettle();
    expect(animation().value, 1);
    expect(animation().isAnimating, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  for (final configuration in [
    (size: const Size(402, 874), textScale: 1.0, label: 'portrait'),
    (size: const Size(402, 874), textScale: 1.3, label: 'enlarged portrait'),
  ]) {
    testWidgets(
      'mobile chrome keeps tab scrollports and final actions clear in ${configuration.label}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = configuration.size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);

        _registerDependencies();
        await tester.pumpWidget(
          GetMaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: configuration.size,
                textScaler: TextScaler.linear(configuration.textScale),
              ),
              child: const HomeScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        final fab = find.byType(FloatingActionButton);
        expect(fab, findsOneWidget);
        final fabTop = tester.getTopLeft(fab).dy;

        final dashboardScroll = find.descendant(
          of: find.byType(DashboardScreen),
          matching: find.byType(SingleChildScrollView),
        );
        expect(dashboardScroll, findsWidgets);
        expect(tester.getRect(dashboardScroll.first).bottom, lessThan(fabTop));

        await tester.tap(find.bySemanticsLabel('Accounts'));
        await tester.pumpAndSettle();
        final accountList = find.descendant(
          of: find.byType(AccountsScreen),
          matching: find.byType(ListView),
        );
        expect(accountList, findsOneWidget);
        expect(tester.getRect(accountList).bottom, lessThan(fabTop));
        await tester.fling(accountList, const Offset(0, -2400), 2400);
        await tester.pumpAndSettle();
        final finalAccount = find.text('Account 8');
        expect(finalAccount, findsOneWidget);
        final finalAccountCard = find.ancestor(
          of: finalAccount,
          matching: find.byType(Card),
        );
        expect(finalAccountCard, findsOneWidget);
        expect(tester.getRect(finalAccountCard).bottom, lessThan(fabTop));

        await tester.tap(find.bySemanticsLabel('Plan'));
        await tester.pumpAndSettle();
        final planList = find.descendant(
          of: find.byType(PlanScreen),
          matching: find.byType(ListView),
        );
        expect(planList, findsOneWidget);
        expect(tester.getRect(planList).bottom, lessThan(fabTop));
        expect(find.text('Payday Split Ritual'), findsOneWidget);

        await tester.tap(find.byTooltip('Profile'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('profile-open-settings')));
        await tester.pumpAndSettle();
        final settingsList = find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(ListView),
        );
        expect(settingsList, findsOneWidget);
        await tester.fling(settingsList, const Offset(0, -6000), 3000);
        await tester.pumpAndSettle();
        final feedback = find.text('Send Feedback');
        expect(feedback, findsOneWidget);
        final aboutCard = find.ancestor(
          of: feedback,
          matching: find.byType(Card),
        );
        expect(aboutCard, findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'mobile navigation remains tappable after keyboard inset restoration',
    (tester) async {
      const size = Size(402, 874);
      const bottomSystemInset = 34.0;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      _registerDependencies();
      final media = ValueNotifier(
        const MediaQueryData(
          size: size,
          viewPadding: EdgeInsets.only(bottom: bottomSystemInset),
          padding: EdgeInsets.only(bottom: bottomSystemInset),
        ),
      );
      addTearDown(media.dispose);
      await tester.pumpWidget(
        ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          builder: (context, data, child) => GetMaterialApp(
            home: MediaQuery(data: data, child: const HomeScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Accounts'));
      await tester.pumpAndSettle();
      media.value = const MediaQueryData(
        size: size,
        viewPadding: EdgeInsets.only(bottom: bottomSystemInset),
        viewInsets: EdgeInsets.only(bottom: 300),
      );
      await tester.pumpAndSettle();
      final keyboardClearance = tester.widget<Padding>(
        find.byKey(const ValueKey('home-tab-content-clearance')),
      );
      expect(
        keyboardClearance.padding.resolve(TextDirection.ltr).bottom,
        0,
      );
      expect(find.byType(FloatingActionButton), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Account 8');
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.descendant(
            of: find.byType(Card), matching: find.text('Account 8')),
        findsOneWidget,
      );
      expect(find.text('Account 7'), findsNothing);
      expect(find.bySemanticsIdentifier('search-no-results'), findsNothing);
      expect(tester.takeException(), isNull);
      media.value = const MediaQueryData(
        size: size,
        viewPadding: EdgeInsets.only(bottom: bottomSystemInset),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsOneWidget);

      final planTab = find.bySemanticsLabel('Plan');
      expect(planTab, findsOneWidget);
      expect(
        tester.getRect(planTab).bottom,
        lessThanOrEqualTo(size.height - bottomSystemInset),
      );
      await tester.tap(planTab);
      await tester.pumpAndSettle();
      expect(find.byType(PlanScreen), findsOneWidget);
      expect(find.text('Payday Split Ritual'), findsOneWidget);

      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('profile-open-settings')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Appearance'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final configuration in [
    (size: const Size(800, 1000), label: 'tablet'),
    (size: const Size(1200, 900), label: 'desktop'),
  ]) {
    testWidgets('${configuration.label} keeps its adaptive navigation area',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = configuration.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      _registerDependencies();
      await tester.pumpWidget(
        GetMaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: configuration.size),
            child: const HomeScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byType(BottomAppBar), findsNothing);
      final contentClearance = tester.widget<Padding>(
        find.byKey(const ValueKey('home-tab-content-clearance')),
      );
      expect(contentClearance.padding.resolve(TextDirection.ltr).bottom, 0);
      if (configuration.label == 'tablet') {
        expect(find.byType(NavigationRail), findsOneWidget);
      } else {
        expect(
          find.byKey(const ValueKey('desktop-profile-action')),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
}

void _registerDependencies() {
  final home = _HomeControllerStub();
  home.selectedCurrency.value = Currency(
    name: 'Indian Rupee',
    symbol: '₹',
    exchangeRateToUSD: 1,
  );
  final accounts = _AccountControllerStub()
    ..accounts.assignAll(
      List.generate(
        8,
        (index) => Account(
          uuid: 'home-chrome-account-${index + 1}',
          name: 'Account ${index + 1}',
          accountType: AccountType.bankSavings.name,
          currentBalance: 1000 + index.toDouble(),
          created_at: DateTime.utc(2026, 10, index + 1),
          updated_at: DateTime.utc(2026, 10, index + 1),
        ),
      ),
    );

  Get.put<HomeController>(home);
  Get.put<GoalController>(_GoalControllerStub());
  Get.put<TransactionController>(_TransactionControllerStub());
  Get.put<UserProfileController>(_UserProfileControllerStub());
  Get.put<AccountController>(accounts);
  Get.put<NotificationService>(_NotificationServiceStub());
}

class _GoalControllerStub extends GoalController {
  @override
  // Test fake intentionally skips persistence startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<SavingsGoal>> fetchGoals() async => goals;
}

class _TransactionControllerStub extends TransactionController {
  @override
  // Test fake intentionally skips persistence startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<List<AccountTransaction>> fetchTransactions() async => transactions;
}

class _HomeControllerStub extends HomeController {
  @override
  // Test fake intentionally skips persistence startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _UserProfileControllerStub extends UserProfileController {
  @override
  // Test fake intentionally skips Firebase startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _AccountControllerStub extends AccountController {
  @override
  // Test fake intentionally skips persistence startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {}
}

class _NotificationServiceStub extends NotificationService {
  @override
  // Test fake intentionally skips platform startup.
  // ignore: must_call_super
  void onInit() {}

  @override
  Future<NotificationCapabilityStatus> capabilityStatus() async {
    return const NotificationCapabilityStatus(
      supported: true,
      appAllowed: true,
      channelAllowed: true,
      isAndroid: true,
    );
  }
}
