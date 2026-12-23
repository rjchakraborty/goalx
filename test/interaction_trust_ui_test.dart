import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/home_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/controllers/user_profile_controller.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/currency.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/accounts_screen.dart';

void main() {
  setUp(() {
    Get.testMode = true;
  });

  tearDown(Get.reset);

  testWidgets(
      'account form validates, copy-saves, and blocks duplicate submits',
      (tester) async {
    final original = _account(name: 'Original account')..id = 7;
    final accountController = _FakeAccountController()
      ..accounts.assignAll([original])
      ..saveGate = Completer<void>();
    _registerControllers(accountController);

    await tester.pumpWidget(
      GetMaterialApp(
        initialRoute: '/',
        getPages: [
          GetPage(
            name: '/',
            page: () => AccountDetailsScreen(account: original),
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Edit account'));
    await tester.pump();

    final nameField = find.byType(TextFormField).first;
    await tester.enterText(nameField, '');
    await tester.tap(find.byTooltip('Save account'));
    await tester.pump();

    expect(find.text('Enter an account name'), findsOneWidget);
    expect(accountController.updateCalls, 0);

    await tester.enterText(nameField, 'Renamed account');
    await tester.tap(find.byTooltip('Save account'));
    await tester.tap(find.byTooltip('Save account'));
    await tester.pump();

    expect(accountController.updateCalls, 1);
    expect(original.name, 'Original account');
    expect(accountController.lastUpdated, isNot(same(original)));
    expect(accountController.lastUpdated?.name, 'Renamed account');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    accountController.saveGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(original.name, 'Original account');
    expect(find.text('Renamed account'), findsOneWidget);
    expect(find.byTooltip('Edit account'), findsOneWidget);
  });

  testWidgets('archived accounts are visible and can be unarchived',
      (tester) async {
    final active = _account(name: 'Everyday account')..id = 1;
    final archived = _account(name: 'Old account', archived: true)..id = 2;
    final accountController = _FakeAccountController()
      ..accounts.assignAll([active])
      ..archivedAccounts.assignAll([archived]);
    _registerControllers(accountController, includeTransactions: false);

    await tester.pumpWidget(
      const GetMaterialApp(
        home: Scaffold(body: AccountsScreen()),
      ),
    );
    await tester.pump();

    expect(find.byType(SegmentedButton<int>), findsNothing);
    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close filters'));
    await tester.pumpAndSettle();

    expect(find.text('Old account'), findsOneWidget);
    await tester.tap(find.byTooltip('Unarchive Old account'));
    await tester.pump();

    expect(accountController.unarchiveCalls, 1);
    expect(find.text('No Archived Accounts'), findsOneWidget);
    // Flush GetStorage's zero-delay initialization timer in an isolated run.
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('failed account save keeps the original model and edit state',
      (tester) async {
    final original = _account(name: 'Stable account')..id = 9;
    final accountController = _FakeAccountController()
      ..accounts.assignAll([original])
      ..failUpdate = true;
    _registerControllers(accountController);

    await tester.pumpWidget(
      GetMaterialApp(
        initialRoute: '/',
        getPages: [
          GetPage(
            name: '/',
            page: () => AccountDetailsScreen(account: original),
          ),
        ],
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Edit account'));
    await tester.pump();
    await tester.enterText(
        find.byType(TextFormField).first, 'Attempted account');
    await tester.tap(find.byTooltip('Save account'));
    await tester.pump();
    await tester.pump();

    expect(original.name, 'Stable account');
    expect(accountController.accounts.single.name, 'Stable account');
    expect(accountController.lastUpdated, isNot(same(original)));
    expect(find.byTooltip('Save account'), findsOneWidget);
    expect(find.text('Attempted account'), findsOneWidget);
  });
}

void _registerControllers(
  _FakeAccountController accountController, {
  bool includeTransactions = true,
}) {
  final homeController = _FakeHomeController();
  homeController.selectedCurrency.value = Currency(
    name: 'Indian Rupee',
    symbol: '₹',
    exchangeRateToUSD: 1,
  );
  Get.put<HomeController>(homeController);
  Get.put<AccountController>(accountController);
  Get.put<UserProfileController>(_FakeUserProfileController());
  if (includeTransactions) {
    Get.put<TransactionController>(_FakeTransactionController());
  }
}

Account _account({required String name, bool archived = false}) {
  return Account(
    uuid: 'account-${name.replaceAll(' ', '-').toLowerCase()}',
    name: name,
    accountType: AccountType.bankSavings.name,
    currentBalance: 1000,
    archived: archived,
    created_at: DateTime.utc(2026, 7, 14),
    updated_at: DateTime.utc(2026, 7, 14),
  );
}

class _FakeAccountController extends AccountController {
  int updateCalls = 0;
  int unarchiveCalls = 0;
  Account? lastUpdated;
  Completer<void>? saveGate;
  bool failUpdate = false;

  @override
  // Test fake intentionally skips controller startup side effects.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchAccounts() async {}

  @override
  Future<void> updateAccount(Account account) async {
    updateCalls++;
    lastUpdated = account;
    await saveGate?.future;
    if (failUpdate) throw StateError('simulated save failure');
    final index = accounts.indexWhere((item) => item.uuid == account.uuid);
    if (index >= 0) accounts[index] = account;
  }

  @override
  Future<Account> unarchiveAccount(Account account) async {
    unarchiveCalls++;
    archivedAccounts.removeWhere((item) => item.uuid == account.uuid);
    final active = _account(name: account.name)..id = account.id;
    accounts.add(active);
    return active;
  }
}

class _FakeTransactionController extends TransactionController {
  @override
  // Test fake intentionally skips controller startup side effects.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}

  @override
  Future<void> fetchTransactionsForAccount(int accountId) async {}
}

class _FakeHomeController extends HomeController {
  @override
  // Test fake intentionally skips controller startup side effects.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}

class _FakeUserProfileController extends UserProfileController {
  @override
  // This widget test only needs the initial finance-sync state.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() {}
}
