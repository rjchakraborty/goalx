import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/main.dart';
import 'package:goal_x/models/account.dart';

const currentAccountCase = 'AC-01: Create Bank account with current fields';

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String state,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 45));
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (ready()) return;
    if (find.text("GoalX couldn't start.").evaluate().isNotEmpty) {
      fail('Production bootstrap failed before $state');
    }
  }
  fail('Timed out waiting for $state');
}

Finder _field(String label) {
  final decorator = find.byWidgetPredicate(
    (widget) =>
        widget is InputDecorator && widget.decoration.labelText == label,
  );
  return find.ancestor(of: decorator, matching: find.byType(TextFormField));
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(currentAccountCase, (tester) async {
    final semantics = tester.ensureSemantics();
    var semanticsDisposed = false;
    addTearDown(() {
      if (!semanticsDisposed) semantics.dispose();
    });
    final runId = DateTime.now().microsecondsSinceEpoch.toString();
    final accountName = 'QA Bank $runId';

    // Use the production bootstrap. Never clear an existing user's local data.
    await tester.pumpWidget(const GoalXBootstrap());
    await _waitFor(
      tester,
      () =>
          find.text('Continue as Guest').evaluate().isNotEmpty ||
          find.text('Dashboard').evaluate().isNotEmpty,
      'authentication route',
    );
    expect(
      FirebaseAuth.instance.currentUser,
      isNull,
      reason: 'Run only on a fresh, isolated disposable device.',
    );
    expect(await DBHelper.mInstance.getAllAccounts(), isEmpty);
    expect(await DBHelper.mInstance.getAllGoals(), isEmpty);
    expect(await DBHelper.mInstance.getAllTransactions(), isEmpty);
    expect(find.text('Continue as Guest'), findsOneWidget);

    await tester.tap(find.text('Continue as Guest'));
    await _waitFor(
      tester,
      () => find.text('Dashboard').evaluate().isNotEmpty,
      'guest dashboard',
    );
    expect(FirebaseAuth.instance.currentUser?.isAnonymous, isTrue);
    if (defaultTargetPlatform == TargetPlatform.android) {
      await binding.convertFlutterSurfaceToImage();
      await tester.pump();
    }
    await binding.takeScreenshot('ac01-dashboard-$runId');

    final accountsTab = find.bySemanticsLabel('Accounts');
    expect(accountsTab, findsOneWidget);
    await tester.tap(accountsTab);
    await _waitFor(
      tester,
      () => find.byTooltip('Add account').evaluate().isNotEmpty,
      'Accounts create action',
    );
    await binding.takeScreenshot('ac01-accounts-before-$runId');
    await tester.tap(find.byTooltip('Add account'));
    await _waitFor(
      tester,
      () => find.text('What are you tracking?').evaluate().isNotEmpty,
      'account creation form',
    );

    final typeField = find.byType(DropdownButtonFormField<AccountType>);
    expect(typeField, findsOneWidget);
    await tester.tap(typeField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bank account').last);
    await tester.pumpAndSettle();

    final nicknameField = _field('Nickname');
    final balanceField = _field('Available balance');
    expect(nicknameField, findsOneWidget);
    expect(balanceField, findsOneWidget);
    await tester.enterText(nicknameField, accountName);
    await tester.enterText(balanceField, '25k');
    await tester.pumpAndSettle();
    await binding.takeScreenshot('ac01-account-form-$runId');

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    final submit = find.bySemanticsIdentifier('account-create-submit');
    await tester.dragUntilVisible(
      submit,
      find.byType(ListView),
      const Offset(0, -300),
      maxIteration: 10,
    );
    expect(submit, findsOneWidget);
    await binding.takeScreenshot('ac01-account-submit-visible-$runId');
    await tester.tap(submit);
    final accountRow = find.byWidgetPredicate(
      (widget) => widget is Text && widget.data == accountName,
    );
    await _waitFor(
      tester,
      () =>
          find.byTooltip('Add account').evaluate().isNotEmpty &&
          accountRow.evaluate().isNotEmpty,
      'created account in Accounts',
    );
    expect(accountRow, findsOneWidget);
    await binding.takeScreenshot('ac01-account-saved-$runId');

    final matches = AccountController.to.accounts
        .where((account) => account.name == accountName)
        .toList();
    expect(matches, hasLength(1));
    final account = matches.single;
    expect(account.accountType, AccountType.bankSavings.name);
    expect(account.currentBalance, 25000);
    expect(account.archived, isFalse);
    expect(account.deletedAt, isNull);
    final stored = await DBHelper.mInstance.getAccountByUuid(account.uuid);
    expect(stored, isNotNull);
    expect(stored!.id, greaterThan(0));
    expect(stored.name, accountName);
    expect(stored.accountType, AccountType.bankSavings.name);
    expect(stored.currentBalance, 25000);
    semantics.dispose();
    semanticsDisposed = true;
  });
}
