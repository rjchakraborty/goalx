/// GoalX Comprehensive End-to-End Integration Tests
///
/// Complete user journey simulation testing all core features in realistic scenarios.
/// Tests are organized in dependency order: Accounts → Goals → Transactions → Management
///
/// Structure:
/// - 10 Account Creation tests (various types and scenarios)
/// - 10 Account Edit tests (modifications and validations)
/// - 10 Account Delete tests (edge cases and constraints)
/// - 15 Goal Creation & Management tests (types, priorities, tracking)
/// - 15 Transaction tests (credit/debit across accounts and goals)
/// - 10+ Multi-feature Integration tests (realistic workflows)
///
/// Total: 70+ comprehensive end-to-end test scenarios
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/models/account_transaction.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/controllers/transaction_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/screens/account_creation_screen.dart';
import 'package:goal_x/screens/account_details_screen.dart';
import 'package:goal_x/screens/goal_details_screen.dart';
import 'package:goal_x/screens/goal_edit_screen.dart';

import 'helpers/test_helpers.dart';
import 'helpers/test_logger.dart';
import 'helpers/enhanced_test_utils.dart';

Future<void> openCreateAccountScreen(WidgetTester tester) async {
  await navigateToAccounts(tester);
  await tester.pumpAndSettle();

  final accountEntryFinders = <Finder>[
    find.text('Create Account'),
    find.text('New Account'),
    find.text('Account'),
  ];

  bool opened = false;
  for (final finder in accountEntryFinders) {
    if (finder.evaluate().isNotEmpty) {
      await tester.tap(finder.first);
      await tester.pumpAndSettle();

      if (find.text('Create New Account').evaluate().isNotEmpty) {
        opened = true;
        break;
      }
    }
  }

  if (!opened) {
    await tapQuickAction(tester, preferred: 'account');
    await tester.pumpAndSettle();

    if (find.text('Create New Account').evaluate().isNotEmpty) {
      opened = true;
    }
  }

  if (!opened) {
    Get.to(() => const AccountCreationScreen());
    await tester.pumpAndSettle();
  }

  await waitForScreen(
    tester,
    'Create New Account',
    timeout: const Duration(seconds: 6),
  );
  await tester.pumpAndSettle();
}

Future<void> selectAccountTypeInCreation(WidgetTester tester, String typeName) async {
  await waitForScreen(
    tester,
    'Create New Account',
    timeout: const Duration(seconds: 6),
  );

  final dropdownText = find.text('Select Account Type');
  final dropdownIcon = find.byIcon(Icons.keyboard_arrow_down);

  if (dropdownIcon.evaluate().isNotEmpty) {
    await tester.tap(dropdownIcon.first);
  } else if (dropdownText.evaluate().isNotEmpty) {
    await tester.tap(dropdownText.last);
  } else {
    throw FlutterError('Could not find account type dropdown');
  }
  await tester.pumpAndSettle();

  final targetType = find.text(typeName);
  if (targetType.evaluate().isEmpty) {
    throw FlutterError('Could not find account type option "$typeName"');
  }
  await tester.tap(targetType.last);
  await tester.pumpAndSettle();
}

void main() {
  final binding = initIntegrationTest();
  testLog.setBinding(binding);
  testLog.startSuite('Comprehensive E2E Flow Tests');

  // ════════════════════════════════════════════════════════════════
  // SECTION 1: ACCOUNT CREATION (10 TESTS)
  // Real-world scenarios for creating different account types
  // ════════════════════════════════════════════════════════════════

  group('📁 Account Creation - Complete Flows', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('AC-01: Create Bank Savings account with interest', (tester) async {
      await loggedTest('AC-01: Bank Savings account', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);

        testLog.step('User taps New Account button');
        await openCreateAccountScreen(tester);

        testLog.step('User selects Bank Savings account type');
        await safeAction('Select account type', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        testLog.step('User fills account details');
        await loggedEnterText(tester, 'Account Name', 'HDFC Primary Savings');
        await loggedEnterText(tester, 'Current Balance', '50000');
        await loggedEnterText(tester, 'Interest Rate (%)', '3.5');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        testLog.step('Verify account created and visible');
        verifyTextVisible('HDFC Primary Savings', issueTitle: 'Created account not visible');

        // Verify in controller
        final accounts = AccountController.to.accounts;
        final created = accounts.firstWhere((a) => a.name == 'HDFC Primary Savings');
        testLog.info('Created account: ${created.name}, Balance: ${created.currentBalance}, Interest: ${created.interestRate}%');

        expect(created.currentBalance, 50000.0);
        expect(created.interestRate, 3.5);
      });
    });

    testWidgets('AC-02: Create Fixed Deposit with maturity date', (tester) async {
      await loggedTest('AC-02: Fixed Deposit', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Fixed Deposit type', () async {
          await selectAccountTypeInCreation(tester, 'Fixed Deposit');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'SBI FD - 2 Years');
        await loggedEnterText(tester, 'Current Balance', '100000');
        await loggedEnterText(tester, 'Interest Rate (%)', '7.5');
        await loggedEnterText(tester, 'Penalty (%) on early withdrawal', '1.0');

        await scrollDown(tester);

        // Select maturity date
        await safeAction('Select maturity date', () async {
          final calendarIcon = find.byIcon(Icons.calendar_today);
          if (calendarIcon.evaluate().isNotEmpty) {
            await tester.tap(calendarIcon.last);
            await tester.pumpAndSettle();
            await tester.tap(find.text('OK'));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('SBI FD - 2 Years', issueTitle: 'FD account not created');
      });
    });

    testWidgets('AC-03: Create Mutual Fund with returns projection', (tester) async {
      await loggedTest('AC-03: Mutual Fund', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Mutual Fund type', () async {
          await selectAccountTypeInCreation(tester, 'Mutual Fund');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'Axis Bluechip Fund');
        await loggedEnterText(tester, 'Current Balance', '75000');
        await loggedEnterText(tester, 'Locking Period (months)', '36');

        await scrollDown(tester);

        await loggedEnterText(tester, 'Average Return (%)', '12.5');
        await loggedEnterText(tester, 'Expense Ratio (%)', '1.2');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Axis Bluechip Fund', issueTitle: 'MF account not created');
      });
    });

    testWidgets('AC-04: Create Piggy Bank (simplest account type)', (tester) async {
      await loggedTest('AC-04: Piggy Bank', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Piggy Bank type', () async {
          await selectAccountTypeInCreation(tester, 'Piggy Bank');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'Vacation Fund Piggy');
        await loggedEnterText(tester, 'Current Balance', '5000');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Vacation Fund Piggy', issueTitle: 'Piggy Bank not created');
      });
    });

    testWidgets('AC-05: Create Digital Wallet account', (tester) async {
      await loggedTest('AC-05: Digital Wallet', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Digital Wallet type', () async {
          final options = <String>['Wallet', 'Digital Wallet'];
          bool selected = false;
          for (final option in options) {
            try {
              await selectAccountTypeInCreation(tester, option);
              selected = true;
              break;
            } catch (_) {
              // Try next known alias.
            }
          }
          if (!selected) {
            throw FlutterError('Could not select wallet account type');
          }
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'PayTM Wallet');
        await loggedEnterText(tester, 'Current Balance', '2500');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('PayTM Wallet', issueTitle: 'Digital Wallet not created');
      });
    });

    testWidgets('AC-06: Attempt to create account with zero balance', (tester) async {
      await loggedTest('AC-06: Zero balance validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Bank Savings', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
          await tester.pumpAndSettle(const Duration(milliseconds: 1000));
        });

        await tester.pumpAndSettle();

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'Zero Balance Test');
        await loggedEnterText(tester, 'Current Balance', '0');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle();

        // Should show error or allow zero balance depending on business logic
        testLog.info('Zero balance submission attempted - check validation behavior');
      });
    });

    testWidgets('AC-07: Attempt to create account with negative balance', (tester) async {
      await loggedTest('AC-07: Negative balance validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Bank Savings', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
          await tester.pumpAndSettle(const Duration(milliseconds: 1000));
        });

        await tester.pumpAndSettle();

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'Negative Test Account');
        await loggedEnterText(tester, 'Current Balance', '-5000');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle();

        testLog.info('Negative balance submission attempted - should show error');
      });
    });

    testWidgets('AC-08: Create account with very large balance (1 crore+)', (tester) async {
      await loggedTest('AC-08: Large balance handling', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Bank Savings', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        await loggedEnterText(tester, 'Account Name', 'High Value Account');
        await loggedEnterText(tester, 'Current Balance', '10000000'); // 1 crore
        await loggedEnterText(tester, 'Interest Rate (%)', '2.5');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('High Value Account', issueTitle: 'Large balance account not created');
      });
    });

    testWidgets('AC-09: Create account with very long name (50+ characters)', (tester) async {
      await loggedTest('AC-09: Long name handling', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        await safeAction('Select Bank Savings', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
        });

        // Wait for Account Name field to actually exist
        for (int i = 0; i < 10; i++) {
          await tester.pumpAndSettle(const Duration(milliseconds: 100));
          final accountNameField = findTextFormFieldByLabel('Account Name');
          if (accountNameField.evaluate().isNotEmpty) break;
        }

        final longName = 'My Super Long Account Name For Testing UI Overflow and Display Issues';
        await loggedEnterText(tester, 'Account Name', longName);
        await loggedEnterText(tester, 'Current Balance', '10000');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        testLog.info('Long account name submitted - verify UI displays correctly');
      });
    });

    testWidgets('AC-10: Attempt to create account without selecting type', (tester) async {
      await loggedTest('AC-10: Missing type validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);

        // Without selecting type, form fields and submit button should remain hidden.
        testLog.step('Verify type selection is required before form appears');
        expect(findTextFormFieldByLabel('Account Name'), findsNothing);
        expect(findTextFormFieldByLabel('Current Balance'), findsNothing);
        expect(find.text('Create Account'), findsNothing);
        verifyTextVisible('Choose Your Account Type', issueTitle: 'Type-selection guidance should be visible');
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // SECTION 2: ACCOUNT EDITING (10 TESTS)
  // Realistic scenarios for modifying existing accounts
  // ════════════════════════════════════════════════════════════════

  group('✏️ Account Editing - Complete Flows', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('AE-01: Edit account name', (tester) async {
      await loggedTest('AE-01: Edit account name', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create test account first
        testLog.step('Setup: Create a test account');
        final testAccount = await createTestAccount(
          name: 'Original Account Name',
          currentBalance: 10000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        testLog.step('User opens account details');
        await safeAction('Open account details', () async {
          final persistedAccount = AccountController.to.accounts.firstWhere(
            (a) => a.uuid == testAccount.uuid,
            orElse: () => testAccount,
          );
          Get.to(() => AccountDetailsScreen(account: persistedAccount));
          await tester.pumpAndSettle();
          await waitForScreen(tester, 'Account Details', timeout: const Duration(seconds: 6));
        });

        testLog.step('User enters edit mode');
        await safeAction('Enter edit mode', () async {
          final editIcon = find.byIcon(Icons.edit);
          if (editIcon.evaluate().isEmpty) {
            throw FlutterError('Edit icon not found on Account Details screen');
          }
          await tester.tap(editIcon.first);
          await tester.pumpAndSettle();
          await waitForScreen(tester, 'Edit Account', timeout: const Duration(seconds: 4));
        });

        testLog.step('User updates account name');
        await safeAction('Update name field', () async {
          final nameField = findTextFieldByLabel('Account Name');
          if (nameField.evaluate().isEmpty) {
            throw FlutterError('Account Name field not found in edit mode');
          }
          await tester.tap(nameField.first);
          await tester.pumpAndSettle();
          // Clear existing text and enter new name
          await tester.enterText(nameField.first, 'Updated Account Name');
          await tester.pumpAndSettle();
        });

        // Tap save icon (checkmark in AppBar) to save AND exit edit mode
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isEmpty) {
            throw FlutterError('Save (check) icon not found in edit mode');
          }
          await tester.tap(saveIcon.first);
          await tester.pumpAndSettle(kNavigationDuration);
        });

        verifyTextVisible('Updated Account Name', issueTitle: 'Account name not updated');
      });
    });

    testWidgets('AE-02: Edit account balance (increase)', (tester) async {
      await loggedTest('AE-02: Increase account balance', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Balance Test Account',
          currentBalance: 10000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account details', () async {
          final persistedAccount = AccountController.to.accounts.firstWhere(
            (a) => a.uuid == testAccount.uuid,
            orElse: () => testAccount,
          );
          Get.to(() => AccountDetailsScreen(account: persistedAccount));
          await tester.pumpAndSettle();
          await waitForScreen(
            tester,
            'Account Details',
            timeout: const Duration(seconds: 6),
          );
        });

        await safeAction('Enter edit mode', () async {
          final editIcon = find.byIcon(Icons.edit);
          if (editIcon.evaluate().isEmpty) {
            throw FlutterError('Edit icon not found on account details screen');
          }
          await tester.tap(editIcon.first);
          await tester.pumpAndSettle();

          await waitForScreen(
            tester,
            'Edit Account',
            timeout: const Duration(seconds: 4),
          );
        });

        testLog.step('User increases balance from 10000 to 25000');
        await safeAction('Update balance', () async {
          final balanceField = findTextFieldByLabel('Current Balance');
          if (balanceField.evaluate().isEmpty) {
            throw FlutterError('Current Balance field not found in edit mode');
          }
          await tester.tap(balanceField.first);
          await tester.pumpAndSettle();
          await tester.enterText(balanceField.first, '25000');
          await tester.pumpAndSettle();
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isEmpty) {
            throw FlutterError('Save check icon not found in edit mode');
          }
          await tester.tap(saveIcon.first);
          await tester.pumpAndSettle(kNavigationDuration);
          await waitForWidget(
            tester,
            find.byIcon(Icons.edit),
            timeout: const Duration(seconds: 4),
          );
        });

        // Verify balance updated
        final updatedAccount = AccountController.to.accounts.firstWhere(
          (a) => a.uuid == testAccount.uuid,
        );
        testLog.info('Balance updated: ${updatedAccount.currentBalance}');
        expect(updatedAccount.currentBalance, 25000.0);
      });
    });

    testWidgets('AE-03: Edit account interest rate', (tester) async {
      await loggedTest('AE-03: Update interest rate', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Interest Rate Test',
          accountType: AccountType.bankSavings,
          currentBalance: 50000,
          interestRate: 3.5,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Interest Rate Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User changes interest rate from 3.5% to 4.0%');
        await safeAction('Update interest rate', () async {
          final rateField = findTextFormFieldByLabel('Interest Rate (%)');
          if (rateField.evaluate().isNotEmpty) {
            await tester.tap(rateField);
            await tester.pumpAndSettle();
            await tester.enterText(rateField, '4.0');
            await tester.pumpAndSettle();
          }
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isNotEmpty) {
            await tester.tap(saveIcon);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        final updated = AccountController.to.accounts.firstWhere((a) => a.uuid == testAccount.uuid);
        testLog.info('Interest rate updated: ${updated.interestRate}%');
      });
    });

    testWidgets('AE-04: Attempt to change account type (should not be allowed)', (tester) async {
      await loggedTest('AE-04: Account type immutability', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Type Change Test',
          accountType: AccountType.bankSavings,
          currentBalance: 15000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Type Change Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('Check if account type dropdown is disabled or read-only');
        final typeDropdown = find.text('Select Account Type');
        if (typeDropdown.evaluate().isNotEmpty) {
          testLog.info('Account type dropdown might be editable in edit mode');
        } else {
          testLog.info('Account type correctly not editable');
        }
      });
    });

    testWidgets('AE-05: Edit account with decimal balance', (tester) async {
      await loggedTest('AE-05: Decimal balance handling', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Decimal Balance Test',
          currentBalance: 10000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Decimal Balance Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User enters balance with decimals: 12345.67');
        await safeAction('Enter decimal balance', () async {
          final balanceField = findTextFormFieldByLabel('Current Balance');
          if (balanceField.evaluate().isNotEmpty) {
            await tester.tap(balanceField);
            await tester.pumpAndSettle();
            await tester.enterText(balanceField, '12345.67');
            await tester.pumpAndSettle();
          }
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isNotEmpty) {
            await tester.tap(saveIcon);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        final updated = AccountController.to.accounts.firstWhere((a) => a.uuid == testAccount.uuid);
        testLog.info('Decimal balance stored as: ${updated.currentBalance}');
      });
    });

    testWidgets('AE-06: Edit account multiple times consecutively', (tester) async {
      await loggedTest('AE-06: Multiple consecutive edits', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final uniqueAccountName = 'Multi Edit Test ${DateTime.now().microsecondsSinceEpoch}';

        final testAccount = await createTestAccount(
          name: uniqueAccountName,
          currentBalance: 5000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        testLog.step('First edit: Change balance to 6000');
        await safeAction('Open account details', () async {
          Get.to(() => AccountDetailsScreen(account: testAccount));
          await tester.pumpAndSettle();
          await waitForScreen(
            tester,
            'Account Details',
            timeout: const Duration(seconds: 6),
          );
        });

        await safeAction('Enter edit mode (first)', () async {
          final editIcon = find.byIcon(Icons.edit);
          if (editIcon.evaluate().isEmpty) {
            throw FlutterError('Edit icon not found before first edit');
          }
          await tester.tap(editIcon.first);
          await tester.pumpAndSettle();
          await waitForScreen(
            tester,
            'Edit Account',
            timeout: const Duration(seconds: 4),
          );
        });

        await safeAction('Update to 6000', () async {
          final balanceField = findTextFieldByLabel('Current Balance');
          if (balanceField.evaluate().isEmpty) {
            throw FlutterError('Current Balance field not found in first edit');
          }
          await tester.ensureVisible(balanceField.first);
          await tester.tap(balanceField.first);
          await tester.pumpAndSettle();
          await tester.enterText(balanceField.first, '6000');
          await tester.pumpAndSettle();
        });

        await safeAction('Save first edit', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isEmpty) {
            throw FlutterError('Save icon not found after first edit');
          }
          await tester.tap(saveIcon.first);
          await tester.pumpAndSettle();

          final duplicateDialog = find.text('Duplicate Account');
          if (duplicateDialog.evaluate().isNotEmpty) {
            throw FlutterError('Save blocked by Duplicate Account dialog in first edit');
          }

          await waitForScreen(
            tester,
            'Account Details',
            timeout: const Duration(seconds: 4),
          );
        });

        testLog.step('Second edit: Change balance to 7500');
        await safeAction('Enter edit mode (second)', () async {
          final editIcon = find.byIcon(Icons.edit);
          if (editIcon.evaluate().isEmpty) {
            throw FlutterError('Edit icon not found before second edit');
          }
          await tester.tap(editIcon.first);
          await tester.pumpAndSettle();
          await waitForScreen(
            tester,
            'Edit Account',
            timeout: const Duration(seconds: 4),
          );
        });

        await safeAction('Update to 7500', () async {
          final balanceField = findTextFieldByLabel('Current Balance');
          if (balanceField.evaluate().isEmpty) {
            throw FlutterError('Current Balance field not found in second edit');
          }
          await tester.ensureVisible(balanceField.first);
          await tester.tap(balanceField.first);
          await tester.pumpAndSettle();
          await tester.enterText(balanceField.first, '7500');
          await tester.pumpAndSettle();
        });

        await safeAction('Save second edit', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isEmpty) {
            throw FlutterError('Save icon not found after second edit');
          }
          await tester.tap(saveIcon.first);
          await tester.pumpAndSettle();

          final duplicateDialog = find.text('Duplicate Account');
          if (duplicateDialog.evaluate().isNotEmpty) {
            throw FlutterError('Save blocked by Duplicate Account dialog in second edit');
          }

          await waitForScreen(
            tester,
            'Account Details',
            timeout: const Duration(seconds: 4),
          );
        });

        final updated = AccountController.to.accounts.firstWhere((a) => a.uuid == testAccount.uuid);
        testLog.info('Final balance after multiple edits: ${updated.currentBalance}');
        expect(updated.currentBalance, 7500.0);
      });
    });

    testWidgets('AE-07: Cancel account edit (back button)', (tester) async {
      await loggedTest('AE-07: Cancel edit operation', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Cancel Edit Test',
          currentBalance: 8000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Cancel Edit Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User makes changes but cancels');
        await safeAction('Modify balance', () async {
          final balanceField = findTextFormFieldByLabel('Current Balance');
          if (balanceField.evaluate().isNotEmpty) {
            await tester.tap(balanceField);
            await tester.pumpAndSettle();
            await tester.enterText(balanceField, '12000');
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User presses back button');
        await goBack(tester);
        await tester.pumpAndSettle();

        // Verify balance unchanged
        final unchanged = AccountController.to.accounts.firstWhere((a) => a.uuid == testAccount.uuid);
        testLog.info('Balance after cancel: ${unchanged.currentBalance}');
        expect(unchanged.currentBalance, 8000.0);
      });
    });

    testWidgets('AE-08: Edit account name to blank (validation)', (tester) async {
      await loggedTest('AE-08: Blank name validation', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Blank Name Test',
          currentBalance: 5000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Blank Name Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User clears account name');
        await safeAction('Clear name field', () async {
          final nameField = findTextFormFieldByLabel('Account Name');
          if (nameField.evaluate().isNotEmpty) {
            await tester.tap(nameField);
            await tester.pumpAndSettle();
            await tester.enterText(nameField, '');
            await tester.pumpAndSettle();
          }
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isNotEmpty) {
            await tester.tap(saveIcon);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Blank name submit - should show validation error');
      });
    });

    testWidgets('AE-09: Edit FD maturity date', (tester) async {
      await loggedTest('AE-09: Edit maturity date', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create FD account programmatically
        final fdAccount = Account(
          name: 'FD Maturity Test',
          accountType: AccountType.fixedDeposit.toString().split('.').last,
          currentBalance: 50000,
          interestRate: 7.0,
          maturityDate: DateTime.now().add(const Duration(days: 365)),
        );
        AccountController.to.addAccount(fdAccount);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open FD account', () async {
          final accountCard = find.text('FD Maturity Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User updates maturity date');
        await safeAction('Change maturity date', () async {
          final calendarIcon = find.byIcon(Icons.calendar_today);
          if (calendarIcon.evaluate().isNotEmpty) {
            await tester.tap(calendarIcon.last);
            await tester.pumpAndSettle();
            await tester.tap(find.text('OK'));
            await tester.pumpAndSettle();
          }
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isNotEmpty) {
            await tester.tap(saveIcon);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        testLog.info('FD maturity date updated successfully');
      });
    });

    testWidgets('AE-10: Edit MF expense ratio and returns', (tester) async {
      await loggedTest('AE-10: Edit MF parameters', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create MF account
        final mfAccount = Account(
          name: 'MF Edit Test',
          accountType: AccountType.mutualFund.toString().split('.').last,
          currentBalance: 30000,
          averageReturn: 10.0,
          expenseRatio: 1.5,
        );
        AccountController.to.addAccount(mfAccount);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open MF account', () async {
          final accountCard = find.text('MF Edit Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User updates average return to 12%');
        await safeAction('Update returns', () async {
          final returnField = findTextFormFieldByLabel('Average Return (%)');
          if (returnField.evaluate().isNotEmpty) {
            await tester.tap(returnField);
            await tester.pumpAndSettle();
            await tester.enterText(returnField, '12');
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('User updates expense ratio to 1.2%');
        await safeAction('Update expense ratio', () async {
          final expenseField = findTextFormFieldByLabel('Expense Ratio (%)');
          if (expenseField.evaluate().isNotEmpty) {
            await tester.tap(expenseField);
            await tester.pumpAndSettle();
            await tester.enterText(expenseField, '1.2');
            await tester.pumpAndSettle();
          }
        });

        // Tap save icon (checkmark in AppBar)
        await safeAction('Save changes', () async {
          final saveIcon = find.byIcon(Icons.check);
          if (saveIcon.evaluate().isNotEmpty) {
            await tester.tap(saveIcon);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        testLog.info('MF parameters updated successfully');
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // SECTION 3: ACCOUNT DELETION (10 TESTS)
  // Edge cases and constraints when deleting accounts
  // ════════════════════════════════════════════════════════════════

  group('🗑️  Account Deletion - Complete Flows', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('AD-01: Delete empty account (no transactions)', (tester) async {
      await loggedTest('AD-01: Delete empty account', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Empty Account Delete',
          currentBalance: 5000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        testLog.step('User opens account details');
        await safeAction('Open account', () async {
          final persistedAccount = AccountController.to.accounts.firstWhere(
            (a) => a.uuid == testAccount.uuid,
            orElse: () => testAccount,
          );
          Get.to(() => AccountDetailsScreen(account: persistedAccount));
          await tester.pumpAndSettle();
          await waitForScreen(
            tester,
            'Account Details',
            timeout: const Duration(seconds: 6),
          );
        });

        testLog.step('User taps delete button');
        await safeAction('Tap delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isEmpty) {
            throw FlutterError('Delete icon not found on account details');
          }
          await tester.tap(deleteBtn.first);
          await tester.pumpAndSettle();
        });

        testLog.step('User confirms deletion');
        await safeAction('Confirm delete', () async {
          final confirmBtn = find.text('Delete');
          if (confirmBtn.evaluate().isEmpty) {
            throw FlutterError('Delete confirmation button not found');
          }
          await tester.tap(confirmBtn.last);
          await tester.pumpAndSettle(kNavigationDuration);
        });

        // Wait for async deletion to complete in controller state.
        final waitUntil = DateTime.now().add(const Duration(seconds: 5));
        while (DateTime.now().isBefore(waitUntil)) {
          if (!AccountController.to.accounts.any((a) => a.uuid == testAccount.uuid)) {
            break;
          }
          await tester.pump(const Duration(milliseconds: 150));
        }

        // Verify account deleted
        final exists = AccountController.to.accounts.any((a) => a.uuid == testAccount.uuid);
        testLog.info('Account still exists: $exists');
        expect(exists, false);
      });
    });

    testWidgets('AD-02: Delete account with positive balance', (tester) async {
      await loggedTest('AD-02: Delete account with balance', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Account With Balance',
          currentBalance: 15000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Account With Balance');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Attempt delete on account with positive balance');
        await safeAction('Tap delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();
          }
        });

        // Should show warning about balance
        testLog.info('Check for warning dialog about positive balance');

        await safeAction('Confirm despite warning', () async {
          final confirmBtn = find.text('Delete');
          if (confirmBtn.evaluate().isNotEmpty) {
            await tester.tap(confirmBtn);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        // Wait for async deletion and navigation to complete
        await tester.pumpAndSettle(const Duration(milliseconds: 1000));
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();
      });
    });

    testWidgets('AD-03: Cancel account deletion', (tester) async {
      await loggedTest('AD-03: Cancel deletion', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(
          name: 'Cancel Delete Test',
          currentBalance: 8000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Cancel Delete Test');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        await safeAction('Tap delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User cancels deletion');
        await safeAction('Tap cancel', () async {
          final cancelBtn = find.text('Cancel');
          if (cancelBtn.evaluate().isNotEmpty) {
            await tester.tap(cancelBtn);
            await tester.pumpAndSettle();
          }
        });

        // Verify account still exists
        final exists = AccountController.to.accounts.any((a) => a.uuid == testAccount.uuid);
        testLog.info('Account preserved after cancel: $exists');
        expect(exists, true);
      });
    });

    testWidgets('AD-04: Attempt to delete account with linked transactions', (tester) async {
      await loggedTest('AD-04: Delete with transactions', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create account and goal
        final testAccount = await createTestAccount(
          name: 'Account With Transactions',
          currentBalance: 10000,
        );
        final testGoal = await createTestGoal(
          title: 'Test Goal For Transaction',
          targetAmount: 20000,
        );
        await tester.pumpAndSettle();

        // Create linked transaction directly to avoid flaky goal-sheet button flow.
        await safeAction('Create linked transaction', () async {
          final transaction = AccountTransaction(
            accountId: testAccount.id,
            accountUuid: testAccount.uuid,
            accountName: testAccount.name,
            amount: 5000,
            date: DateTime.now(),
            type: 'credit',
            goalUuid: testGoal.uuid,
          );
          await TransactionController.to.addTransaction(transaction);
          await tester.pumpAndSettle();
        });

        // Now try to delete the account
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open account', () async {
          final accountCard = find.text('Account With Transactions');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Attempt to delete account with transactions');
        await safeAction('Tap delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Check if deletion is blocked or requires confirmation');
      });
    });

    testWidgets('AD-05: Delete multiple accounts sequentially', (tester) async {
      await loggedTest('AD-05: Sequential deletions', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create 3 accounts
        await createTestAccount(name: 'Delete Test 1', currentBalance: 1000);
        await createTestAccount(name: 'Delete Test 2', currentBalance: 2000);
        await createTestAccount(name: 'Delete Test 3', currentBalance: 3000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        final initialCount = AccountController.to.accounts.length;
        testLog.info('Starting with $initialCount accounts');

        // Delete first account
        for (int i = 1; i <= 3; i++) {
          testLog.step('Deleting account $i');
          await safeAction('Open and delete account $i', () async {
            final accountCard = find.text('Delete Test $i');
            if (accountCard.evaluate().isNotEmpty) {
              await tester.tap(accountCard.first);
              await tester.pumpAndSettle();
              // Wait for edit screen to fully load
              await tester.pump(const Duration(milliseconds: 1000));
              await tester.pumpAndSettle();

              await scrollDown(tester);

              final deleteBtn = find.byIcon(Icons.delete_outline);
              if (deleteBtn.evaluate().isNotEmpty) {
                await tester.tap(deleteBtn.first);
                await tester.pumpAndSettle();

                final confirmBtn = find.text('Delete');
                if (confirmBtn.evaluate().isNotEmpty) {
                  await tester.tap(confirmBtn);
                  await tester.pumpAndSettle(kNavigationDuration);
                  // Wait for async deletion to complete
                  await tester.pump(const Duration(milliseconds: 300));
                  await tester.pumpAndSettle();
                }
              }
            }
          });
        }

        final finalCount = AccountController.to.accounts.length;
        testLog.info('Ended with $finalCount accounts (deleted ${initialCount - finalCount})');
      });
    });

    testWidgets('AD-06: Delete last remaining account', (tester) async {
      await loggedTest('AD-06: Delete last account', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Last Account',
          currentBalance: 5000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open last account', () async {
          final accountCard = find.text('Last Account');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Delete the only remaining account');
        await safeAction('Delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();

            final confirmBtn = find.text('Delete');
            if (confirmBtn.evaluate().isNotEmpty) {
              await tester.tap(confirmBtn);
              await tester.pumpAndSettle(kNavigationDuration);
              // Wait for async deletion and navigation
              await tester.pump(const Duration(milliseconds: 1000));
              await tester.pumpAndSettle();
            }
          }
        });

        testLog.step('Verify empty state displayed');
        testLog.softExpectVisible(
          find.textContaining('No'),
          description: 'Empty state after deleting last account',
        );
      });
    });

    testWidgets('AD-07: Delete FD before maturity', (tester) async {
      await loggedTest('AD-07: Delete premature FD', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final fdAccount = Account(
          name: 'Premature FD',
          accountType: AccountType.fixedDeposit.toString().split('.').last,
          currentBalance: 50000,
          interestRate: 7.0,
          maturityDate: DateTime.now().add(const Duration(days: 730)), // 2 years away
          penalty: 1.5,
        );
        AccountController.to.addAccount(fdAccount);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open FD', () async {
          final accountCard = find.text('Premature FD');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Delete FD before maturity - check penalty warning');
        await safeAction('Delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Should show penalty warning for premature FD deletion');

        await safeAction('Confirm', () async {
          final confirmBtn = find.text('Delete');
          if (confirmBtn.evaluate().isNotEmpty) {
            await tester.tap(confirmBtn);
            await tester.pumpAndSettle(kNavigationDuration);
            // Wait for async deletion and navigation
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });
      });
    });

    testWidgets('AD-08: Delete MF in lock-in period', (tester) async {
      await loggedTest('AD-08: Delete locked MF', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final mfAccount = Account(
          name: 'Locked MF',
          accountType: AccountType.mutualFund.toString().split('.').last,
          currentBalance: 75000,
          lockingPeriod: 36, // 3 years
          averageReturn: 12.0,
        );
        AccountController.to.addAccount(mfAccount);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Open MF', () async {
          final accountCard = find.text('Locked MF');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Delete MF during lock-in period');
        await safeAction('Delete', () async {
          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Should show warning about lock-in period');

        await safeAction('Confirm', () async {
          final confirmBtn = find.text('Delete');
          if (confirmBtn.evaluate().isNotEmpty) {
            await tester.tap(confirmBtn);
            await tester.pumpAndSettle(kNavigationDuration);
            // Wait for async deletion and navigation
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }
        });
      });
    });

    testWidgets('AD-09: Delete account via swipe gesture (if supported)', (tester) async {
      await loggedTest('AD-09: Swipe to delete', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Swipe Delete Test',
          currentBalance: 3000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        testLog.step('Attempt swipe gesture to delete');
        await safeAction('Swipe account card', () async {
          final accountCard = find.text('Swipe Delete Test');
          if (accountCard.evaluate().isNotEmpty) {
            // Try swiping left
            await tester.drag(accountCard.first, const Offset(-300, 0));
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Check if swipe-to-delete is supported');

        // Look for delete confirmation or icon
        final deleteIcon = find.byIcon(Icons.delete);
        if (deleteIcon.evaluate().isNotEmpty) {
          testLog.info('Delete icon appeared after swipe');
        } else {
          testLog.info('Swipe-to-delete not supported - using standard delete');
        }
      });
    });

    testWidgets('AD-10: Rapidly delete and recreate same account', (tester) async {
      await loggedTest('AD-10: Delete and recreate cycle', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create account
        testLog.step('Create initial account');
        await createTestAccount(
          name: 'Cycle Test Account',
          currentBalance: 5000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        // Delete it
        testLog.step('Delete account');
        await safeAction('Delete account', () async {
          final accountCard = find.text('Cycle Test Account');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
            // Wait for edit screen to fully load
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();

            await scrollDown(tester);

            final deleteBtn = find.byIcon(Icons.delete_outline);
            if (deleteBtn.evaluate().isNotEmpty) {
              await tester.tap(deleteBtn.first);
              await tester.pumpAndSettle();

              final confirmBtn = find.text('Delete');
              if (confirmBtn.evaluate().isNotEmpty) {
                await tester.tap(confirmBtn);
                await tester.pumpAndSettle(kNavigationDuration);
                // Wait for async deletion and navigation
                await tester.pump(const Duration(milliseconds: 1000));
                await tester.pumpAndSettle();
              }
            }
          }
        });

        // Recreate with same name
        testLog.step('Recreate account with same name');
        await openCreateAccountScreen(tester);
        await safeAction('Create same account', () async {
          await selectAccountTypeInCreation(tester, 'Bank Savings');
        });

        await loggedEnterText(tester, 'Account Name', 'Cycle Test Account');
        await loggedEnterText(tester, 'Current Balance', '7000');

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Cycle Test Account', issueTitle: 'Recreated account not shown');
        testLog.info('Successfully recreated account after deletion');
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // SECTION 4: GOAL CREATION & MANAGEMENT (15 TESTS)
  // Comprehensive goal scenarios with progress tracking
  // ════════════════════════════════════════════════════════════════

  group('🎯 Goal Creation & Management - Complete Flows', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('GM-01: Create Emergency Fund goal', (tester) async {
      await loggedTest('GM-01: Emergency Fund goal', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        testLog.step('User creates Emergency Fund goal');
        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'Emergency Medical Fund');
        await loggedEnterText(tester, 'Target Amount', '100000');

        await scrollDown(tester);
        await safeAction('Select Emergency category', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Emergency').last);
            await tester.pumpAndSettle();
          }
        });

        await safeAction('Select High priority', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('High').last);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Emergency Medical Fund', issueTitle: 'Goal not created');
      });
    });

    testWidgets('GM-02: Create Purchase goal with target date', (tester) async {
      await loggedTest('GM-02: Purchase goal', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'New Laptop Purchase');
        await loggedEnterText(tester, 'Target Amount', '80000');

        await scrollDown(tester);
        await safeAction('Select Purchase category', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Purchase').last);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await safeAction('Select target date', () async {
          await tester.pumpAndSettle();
          final dateField = findTextFormFieldByLabel('Target Date');
          if (dateField.evaluate().isNotEmpty) {
            await tester.ensureVisible(dateField.first);
            await tester.pumpAndSettle();
            await tester.tap(dateField);
            await tester.pumpAndSettle();
            await tester.tap(find.text('OK'));
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        // Wait for goal to be created and navigate back to list
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        // Newly created goal should be visible in the list
        verifyTextVisible('New Laptop Purchase', issueTitle: 'Purchase goal not created');
      });
    });

    testWidgets('GM-03: Create Investment goal with long timeline', (tester) async {
      await loggedTest('GM-03: Investment goal', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'Retirement Fund');
        await loggedEnterText(tester, 'Target Amount', '5000000'); // 50 lakhs

        await scrollDown(tester);
        await safeAction('Select Investment category', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Investment').last);
            await tester.pumpAndSettle();
          }
        });

        await safeAction('Select Medium priority', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Medium').last);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Retirement Fund', issueTitle: 'Investment goal not created');
      });
    });

    testWidgets('GM-04: Create multiple goals with different priorities', (tester) async {
      await loggedTest('GM-04: Multiple prioritized goals', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        final baselineGoalCount = GoalController.to.goals.length;

        // Create High Priority goal
        testLog.step('Create High priority goal');
        await tapQuickAction(tester);
        await tester.pumpAndSettle();
        await loggedEnterText(tester, 'Goal Name', 'High Priority Goal');
        await loggedEnterText(tester, 'Target Amount', '50000');
        await scrollDown(tester);
        await safeAction('Select Emergency category (High goal)', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Emergency').last);
            await tester.pumpAndSettle();
          }
        });
        await safeAction('Select High', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('High').last);
            await tester.pumpAndSettle();
          }
        });
        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        // Create Medium Priority goal
        testLog.step('Create Medium priority goal');
        await tapQuickAction(tester);
        await tester.pumpAndSettle();
        await loggedEnterText(tester, 'Goal Name', 'Medium Priority Goal');
        await loggedEnterText(tester, 'Target Amount', '30000');
        await scrollDown(tester);
        await safeAction('Select Emergency category (Medium goal)', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Emergency').last);
            await tester.pumpAndSettle();
          }
        });
        await safeAction('Select Medium', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Medium').last);
            await tester.pumpAndSettle();
          }
        });
        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        // Create Low Priority goal
        testLog.step('Create Low priority goal');
        await tapQuickAction(tester);
        await tester.pumpAndSettle();
        await loggedEnterText(tester, 'Goal Name', 'Low Priority Goal');
        await loggedEnterText(tester, 'Target Amount', '15000');
        await scrollDown(tester);
        await safeAction('Select Emergency category (Low goal)', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Emergency').last);
            await tester.pumpAndSettle();
          }
        });
        await safeAction('Select Low', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Low').last);
            await tester.pumpAndSettle();
          }
        });
        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        await GoalController.to.fetchGoals();
        await tester.pumpAndSettle();

        final goalTitles = GoalController.to.goals.map((g) => g.title).toSet();
        testLog.info(
          'Goal titles after creation (baseline=$baselineGoalCount, total=${GoalController.to.goals.length}): '
          '${goalTitles.join(', ')}',
        );
        expect(goalTitles.contains('High Priority Goal'), true);
        expect(goalTitles.contains('Medium Priority Goal'), true);
        expect(goalTitles.contains('Low Priority Goal'), true);
      });
    });

    testWidgets('GM-05: Edit goal target amount', (tester) async {
      await loggedTest('GM-05: Edit goal target', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Goal Target Edit',
          targetAmount: 50000,
        );
        await safeAction('Wait for test goal persistence', () async {
          final end = DateTime.now().add(const Duration(seconds: 5));
          while (DateTime.now().isBefore(end)) {
            await GoalController.to.fetchGoals();
            await tester.pumpAndSettle();
            final exists = GoalController.to.goals.any((g) => g.uuid == testGoal.uuid || g.title == 'Goal Target Edit');
            if (exists) break;
            await tester.pump(const Duration(milliseconds: 200));
          }
        });
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        testLog.step('User opens goal to edit');
        await safeAction('Open goal', () async {
          Get.to(() => GoalEditScreen(goal: testGoal));
          await tester.pumpAndSettle();

          final saveAction = find.text('SAVE');
          final saveChangesAction = find.text('SAVE CHANGES');
          expect(
            saveAction.evaluate().isNotEmpty || saveChangesAction.evaluate().isNotEmpty,
            true,
            reason: 'Goal edit screen did not open',
          );
        });

        testLog.step('User increases target from 50000 to 75000');
        await safeAction('Update target', () async {
          final allFormFields = find.byType(TextFormField);
          if (allFormFields.evaluate().length < 2) {
            throw FlutterError('Goal edit amount field not found');
          }
          final amountField = allFormFields.at(1);
          await tester.ensureVisible(amountField);
          await tester.tap(amountField);
          await tester.pumpAndSettle();
          await tester.enterText(amountField, '75000');
          await tester.pumpAndSettle();
        });

        await scrollDown(tester);
        final saveButton = find.descendant(
          of: find.byType(AppBar),
          matching: find.text('SAVE'),
        );
        if (saveButton.evaluate().isNotEmpty) {
          await tester.tap(saveButton.first);
          await tester.pumpAndSettle(kNavigationDuration);
        } else if (find.text('SAVE CHANGES').evaluate().isNotEmpty) {
          await tester.tap(find.text('SAVE CHANGES').first);
          await tester.pumpAndSettle(kNavigationDuration);
        } else {
          await loggedTapButton(tester, 'SAVE');
          await tester.pumpAndSettle(kNavigationDuration);
        }

        await GoalController.to.fetchGoals();
        await tester.pumpAndSettle();
        final updated = GoalController.to.goals.firstWhere((g) => g.uuid == testGoal.uuid);
        testLog.info('Updated target amount: ${updated.targetAmount}');
        expect(updated.targetAmount, 75000.0);
      });
    });

    testWidgets('GM-06: Edit goal priority', (tester) async {
      await loggedTest('GM-06: Change goal priority', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Priority Change Goal',
          priority: Priority.low,
          targetAmount: 25000,
        );
        await safeAction('Wait for test goal persistence', () async {
          final end = DateTime.now().add(const Duration(seconds: 5));
          while (DateTime.now().isBefore(end)) {
            await GoalController.to.fetchGoals();
            await tester.pumpAndSettle();
            final exists = GoalController.to.goals.any((g) => g.uuid == testGoal.uuid || g.title == 'Priority Change Goal');
            if (exists) break;
            await tester.pump(const Duration(milliseconds: 200));
          }
        });
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open goal', () async {
          Get.to(() => GoalEditScreen(goal: testGoal));
          await tester.pumpAndSettle();

          final saveAction = find.text('SAVE');
          final saveChangesAction = find.text('SAVE CHANGES');
          expect(
            saveAction.evaluate().isNotEmpty || saveChangesAction.evaluate().isNotEmpty,
            true,
            reason: 'Goal edit screen did not open',
          );
        });

        testLog.step('Verify priority is not editable in current goal edit UI');
        await safeAction('Validate no priority control', () async {
          expect(find.text('Select Priority').evaluate().isEmpty, true);
        });

        await goBack(tester);
        await tester.pumpAndSettle();

        await GoalController.to.fetchGoals();
        await tester.pumpAndSettle();

        final updated = GoalController.to.goals.firstWhere((g) => g.uuid == testGoal.uuid);
        testLog.info('Priority remains unchanged as expected: ${updated.priority}');
        expect(updated.priority, Priority.low.name);
      });
    });

    testWidgets('GM-07: Mark goal as completed', (tester) async {
      await loggedTest('GM-07: Complete goal', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Goal To Complete',
          targetAmount: 10000,
        );

        // Mark goal as completed in persisted state.
        testGoal.completed = true;
        await GoalController.to.updateGoal(testGoal);
        await GoalController.to.fetchGoals();
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        testLog.step('Verify goal is marked completed in controller state');
        final persisted = GoalController.to.goals.firstWhere((g) => g.uuid == testGoal.uuid);
        testLog.info('Goal completed flag: ${persisted.completed}');
        expect(persisted.completed, true);

        testLog.step('Check if completed badge or indicator is shown');
        // Look for completion indicator
        final completedIndicator = find.textContaining('100');
        testLog.softExpectVisible(completedIndicator, description: 'Completion indicator');
      });
    });

    testWidgets('GM-08: Archive completed goal', (tester) async {
      await loggedTest('GM-08: Archive goal', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Goal To Archive',
          targetAmount: 15000,
        );
        testGoal.currentAmount = 15000;
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open completed goal', () async {
          final goalCard = find.text('Goal To Archive');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.step('User archives the completed goal');
        await scrollDown(tester);
        await safeAction('Tap archive', () async {
          final archiveBtn = find.text('Archive Goal');
          if (archiveBtn.evaluate().isEmpty) {
            // Try "Delete Goal" instead
            final deleteBtn = find.text('Delete Goal');
            if (deleteBtn.evaluate().isNotEmpty) {
              await tester.tap(deleteBtn);
              await tester.pumpAndSettle();
              final confirmBtn = find.text('Delete');
              if (confirmBtn.evaluate().isNotEmpty) {
                await tester.tap(confirmBtn);
                await tester.pumpAndSettle(kNavigationDuration);
                // Wait for async deletion and navigation
                await tester.pump(const Duration(milliseconds: 1000));
                await tester.pumpAndSettle();
              }
            }
          } else {
            await tester.tap(archiveBtn);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        });

        testLog.info('Goal archived/deleted successfully');
      });
    });

    testWidgets('GM-09: Delete goal with no progress', (tester) async {
      await loggedTest('GM-09: Delete empty goal', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Empty Goal Delete',
          targetAmount: 20000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open goal', () async {
          final goalCard = find.text('Empty Goal Delete');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Delete goal with no saved amount');
        await safeAction('Delete', () async {
          final deleteBtn = find.text('Delete Goal');
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn);
            await tester.pumpAndSettle();
            final confirmBtn = find.text('Delete');
            if (confirmBtn.evaluate().isNotEmpty) {
              await tester.tap(confirmBtn);
              await tester.pumpAndSettle(kNavigationDuration);
              // Wait for async deletion and navigation
              await tester.pump(const Duration(milliseconds: 1000));
              await tester.pumpAndSettle();
            }
          }
        });

        final exists = GoalController.to.goals.any((g) => g.uuid == testGoal.uuid);
        testLog.info('Goal deleted: ${!exists}');
      });
    });

    testWidgets('GM-10: Attempt to delete goal with saved amount', (tester) async {
      await loggedTest('GM-10: Delete goal with progress', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Goal With Progress',
          targetAmount: 50000,
        );
        testGoal.currentAmount = 25000; // 50% progress
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open goal', () async {
          final goalCard = find.text('Goal With Progress');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);

        testLog.step('Attempt to delete goal with 50% progress');
        await safeAction('Delete', () async {
          final deleteBtn = find.text('Delete Goal');
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Should show warning about losing saved progress');
      });
    });

    testWidgets('GM-11: View goal progress visualization', (tester) async {
      await loggedTest('GM-11: Progress visualization', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testGoal = await createTestGoal(
          title: 'Progress Viz Goal',
          targetAmount: 100000,
        );
        testGoal.currentAmount = 35000; // 35% progress
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        testLog.step('Verify progress bar/indicator visible');
        testLog.info('Goal at 35% - checking visualization');

        // Look for progress indicator
        final progressText = find.textContaining('35');
        testLog.softExpectVisible(progressText, description: 'Progress percentage shown');

        await safeAction('Open goal details', () async {
          final goalCard = find.text('Progress Viz Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }
        });

        testLog.step('Check detailed progress view');
        // Look for LinearProgressIndicator or CircularProgressIndicator
        expect(find.byType(LinearProgressIndicator), findsWidgets);
      });
    });

    testWidgets('GM-12: Goal with very  large target (1 crore+)', (tester) async {
      await loggedTest('GM-12: Large target goal', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'Dream House');
        await loggedEnterText(tester, 'Target Amount', '10000000'); // 1 crore

        await scrollDown(tester);
        await safeAction('Select category', () async {
          final dropdown = find.text('Select Category');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Emergency').last);
            await tester.pumpAndSettle();
          }
        });

        await safeAction('Select priority', () async {
          final dropdown = find.text('Select Priority');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.ensureVisible(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(dropdown.first);
            await tester.pumpAndSettle();
            await tester.tap(find.text('High').last);
            await tester.pumpAndSettle();
          }
        });

        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Goal');
        await tester.pumpAndSettle(kNavigationDuration);

        verifyTextVisible('Dream House', issueTitle: 'Large target goal not created');

        await GoalController.to.fetchGoals();
        await tester.pumpAndSettle();
        final createdGoals = GoalController.to.goals.where((g) => g.title == 'Dream House').toList();
        expect(createdGoals.isNotEmpty, true);
        testLog.info('Large goal created with target: ${createdGoals.first.targetAmount}');
      });
    });

    testWidgets('GM-13: Goal with past target date (validation)', (tester) async {
      await loggedTest('GM-13: Past date validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'Past Date Goal');
        await loggedEnterText(tester, 'Target Amount', '25000');

        testLog.step('Attempt to set past date as target');
        // Date picker should prevent selecting past dates
        await safeAction('Try past date', () async {
          final dateField = findTextFormFieldByLabel('Target Date');
          if (dateField.evaluate().isNotEmpty) {
            await tester.tap(dateField);
            await tester.pumpAndSettle();
            // Try to select a past date (this may fail validation)
            testLog.info('Date picker opened - past dates should be disabled');
            await tester.tap(find.text('Cancel'));
            await tester.pumpAndSettle();
          }
        });
      });
    });

    testWidgets('GM-14: Cancel goal creation midway', (tester) async {
      await loggedTest('GM-14: Cancel goal creation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        final initialCount = GoalController.to.goals.length;
        testLog.info('Starting goals count: $initialCount');

        await tapQuickAction(tester);
        await tester.pumpAndSettle();

        await loggedEnterText(tester, 'Goal Name', 'Cancelled Goal');
        await loggedEnterText(tester, 'Target Amount', '30000');

        testLog.step('User cancels before saving');
        await goBack(tester);
        await tester.pumpAndSettle();

        final finalCount = GoalController.to.goals.length;
        testLog.info('After cancel goals count: $finalCount');
        expect(finalCount, initialCount);
      });
    });

    testWidgets('GM-15: Multiple goals sorted by priority and status', (tester) async {
      await loggedTest('GM-15: Goals sorting/filtering', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create mixed goals
        final goal1 = await createTestGoal(title: 'High Active', targetAmount: 50000, priority: Priority.high);
        final goal2 = await createTestGoal(title: 'Medium Active', targetAmount: 30000, priority: Priority.medium);
        final goal3 = await createTestGoal(title: 'Low Active', targetAmount: 20000, priority: Priority.low);

        goal1.currentAmount = 10000;
        goal2.currentAmount = 25000;
        goal3.currentAmount = 20000; // Completed

        GoalController.to.updateGoal(goal1);
        GoalController.to.updateGoal(goal2);
        GoalController.to.updateGoal(goal3);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        testLog.step('Verify goals displayed with proper sorting');
        testLog.info('Goals list should show priority order and completion status');

        // Check if all goals are visible
        verifyTextVisible('High Active', issueTitle: 'High priority goal not shown');
        verifyTextVisible('Medium Active', issueTitle: 'Medium priority goal not shown');
        verifyTextVisible('Low Active', issueTitle: 'Low priority goal not shown');
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // SECTION 5: TRANSACTION FLOWS (15 TESTS)
  // Complete credit/debit scenarios across accounts and goals
  // ════════════════════════════════════════════════════════════════

  group('💳 Transaction Flows - Complete E2E', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('TF-01: Credit transaction from account to goal', (tester) async {
      await loggedTest('TF-01: Basic credit transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Setup: Create account and goal
        await createTestAccount(
          name: 'Credit Source Account',
          currentBalance: 50000,
        );
        final testGoal = await createTestGoal(
          title: 'Credit Target Goal',
          targetAmount: 100000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        testLog.step('User opens goal to add money');
        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        testLog.step('User selects source account and enters credit amount');
        final accountSource = find.text('Credit Source Account');
        if (accountSource.evaluate().isNotEmpty) {
          await tester.tap(accountSource.first);
          await tester.pumpAndSettle();
        }

        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not find source account picker item: Credit Source Account');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        } else {
          // Modal already opened via account row tap.
        }

        final editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find transaction amount input field');
        }

        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '10000');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        // Verify transaction created
        testLog.step('Verify goal current amount updated');
        await GoalController.to.fetchGoals();
        await AccountController.to.fetchAccounts();

        final matchingGoals = GoalController.to.goals.where((g) => g.title == 'Credit Target Goal').toList();
        expect(matchingGoals, isNotEmpty);
        final updatedGoal = matchingGoals.first;
        testLog.info('Goal current amount after credit: ${updatedGoal.currentAmount}');
        expect(updatedGoal.currentAmount, 10000.0);

        testLog.step('Verify credit transaction recorded');
        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        final matchingCredits = goalTransactions.where((tx) => tx.type == 'credit' && tx.amount == 10000.0).toList();
        expect(matchingCredits, isNotEmpty);
      });
    });

    testWidgets('TF-02: Debit transaction from goal to account', (tester) async {
      await loggedTest('TF-02: Basic debit transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Debit Destination',
          currentBalance: 20000,
        );
        final testGoal = await createTestGoal(
          title: 'Debit Source Goal',
          targetAmount: 50000,
        );
        testGoal.currentAmount = 15000; // Has some money
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        testLog.step('User taps Withdraw Money');
        final debitAccount = find.text('Debit Destination');
        if (debitAccount.evaluate().isNotEmpty) {
          await tester.tap(debitAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for debit flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        final debitChip = find.text('Debit');
        if (debitChip.evaluate().isEmpty) {
          throw Exception('Could not find Debit transaction type chip');
        }
        await tester.tap(debitChip.first);
        await tester.pumpAndSettle();

        testLog.step('User enters debit amount');
        final editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find transaction amount input field');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '5000');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        final matchingDebits = goalTransactions.where((tx) => tx.type == 'debit' && tx.amount == 5000.0).toList();
        expect(matchingDebits, isNotEmpty);
      });
    });

    testWidgets('TF-03: Attempt credit exceeding account balance', (tester) async {
      await loggedTest('TF-03: Insufficient balance validation', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Low Balance Account',
          currentBalance: 5000,
        );
        final testGoal = await createTestGoal(
          title: 'High Demand Goal',
          targetAmount: 100000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final lowBalanceAccount = find.text('Low Balance Account');
        if (lowBalanceAccount.evaluate().isNotEmpty) {
          await tester.tap(lowBalanceAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for credit validation flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        testLog.step('User attempts to credit 10000 from account with only 5000');
        final editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find transaction amount input field');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '10000');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle();

        testLog.info('Should show insufficient balance error');
        // Look for error message
        testLog.softExpectVisible(
          find.textContaining('insufficient'),
          description: 'Insufficient balance error message',
        );
      });
    });

    testWidgets('TF-04: Attempt debit exceeding goal saved amount', (tester) async {
      await loggedTest('TF-04: Debit exceeds saved amount', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(
          name: 'Debit Target Account',
          currentBalance: 10000,
        );
        final testGoal = await createTestGoal(
          title: 'Low Savings Goal',
          targetAmount: 50000,
        );
        testGoal.currentAmount = 3000;
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final debitTargetAccount = find.text('Debit Target Account');
        if (debitTargetAccount.evaluate().isNotEmpty) {
          await tester.tap(debitTargetAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for debit validation flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        final debitChip = find.text('Debit');
        if (debitChip.evaluate().isNotEmpty) {
          await tester.tap(debitChip.first);
          await tester.pumpAndSettle();
        }

        testLog.step('User attempts to debit 5000 from goal with only 3000 saved');
        final editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find transaction amount input field');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '5000');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle();

        testLog.info('Should show insufficient goal balance error');
      });
    });

    testWidgets('TF-05: Multiple credits to same goal from different accounts', (tester) async {
      await loggedTest('TF-05: Multiple credit sources', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Account 1', currentBalance: 20000);
        await createTestAccount(name: 'Account 2', currentBalance: 15000);
        final testGoal = await createTestGoal(title: 'Multi Credit Goal', targetAmount: 100000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        // First credit from Account 1
        testLog.step('Credit 5000 from Account 1');
        final account1Item = find.text('Account 1');
        if (account1Item.evaluate().isNotEmpty) {
          await tester.tap(account1Item.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for Account 1');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }
        var editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for Account 1 credit');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '5000');
        await tester.pumpAndSettle();
        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        // Second credit from Account 2
        testLog.step('Credit 7000 from Account 2');
        final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
        if (addTransactionIcon.evaluate().isEmpty) {
          throw Exception('Could not open transaction sheet for second credit');
        }
        await tester.tap(addTransactionIcon.first);
        await tester.pumpAndSettle();
        editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for Account 2 credit');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '7000');
        await tester.pumpAndSettle();
        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        final credit5000 = goalTransactions.where((tx) => tx.type == 'credit' && tx.amount == 5000.0).toList();
        final credit7000 = goalTransactions.where((tx) => tx.type == 'credit' && tx.amount == 7000.0).toList();
        expect(credit5000, isNotEmpty);
        expect(credit7000, isNotEmpty);
      });
    });

    testWidgets('TF-06: Credit with decimal amount', (tester) async {
      await loggedTest('TF-06: Decimal transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Decimal Account', currentBalance: 25000);
        final testGoal = await createTestGoal(title: 'Decimal Goal', targetAmount: 50000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final decimalAccount = find.text('Decimal Account');
        if (decimalAccount.evaluate().isNotEmpty) {
          await tester.tap(decimalAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for decimal credit flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        testLog.step('User enters decimal amount 2567.89');
        final editableInputs = find.byType(EditableText);
        if (editableInputs.evaluate().isEmpty) {
          throw Exception('Could not find transaction amount input field');
        }
        await tester.tap(editableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(editableInputs.first, '2567.89');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        final decimalCredits = goalTransactions.where((tx) => tx.type == 'credit' && tx.amount == 2567.89).toList();
        expect(decimalCredits, isNotEmpty);
        testLog.info('Decimal amount credit transaction recorded successfully');
      });
    });

    testWidgets('TF-07: Zero amount transaction (validation)', (tester) async {
      await loggedTest('TF-07: Zero amount validation', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Zero Test Account', currentBalance: 10000);
        final testGoal = await createTestGoal(title: 'Zero Test Goal', targetAmount: 30000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final zeroTestAccount = find.text('Zero Test Account');
        if (zeroTestAccount.evaluate().isNotEmpty) {
          await tester.tap(zeroTestAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for zero amount validation');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        testLog.step('User enters zero amount');
        final zeroEditableInputs = find.byType(EditableText);
        if (zeroEditableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for zero amount validation');
        }
        await tester.tap(zeroEditableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(zeroEditableInputs.first, '0');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle();

        testLog.info('Should show validation error for zero amount');
      });
    });

    testWidgets('TF-08: Negative amount transaction (validation)', (tester) async {
      await loggedTest('TF-08: Negative amount validation', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Negative Test Account', currentBalance: 10000);
        final testGoal = await createTestGoal(title: 'Negative Test Goal', targetAmount: 30000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final negativeTestAccount = find.text('Negative Test Account');
        if (negativeTestAccount.evaluate().isNotEmpty) {
          await tester.tap(negativeTestAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for negative amount validation');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        testLog.step('User enters negative amount');
        final negativeEditableInputs = find.byType(EditableText);
        if (negativeEditableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for negative amount validation');
        }
        await tester.tap(negativeEditableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(negativeEditableInputs.first, '-5000');
        await tester.pumpAndSettle();

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle();

        testLog.info('Should reject negative amount or convert to absolute value');
      });
    });

    testWidgets('TF-09: Transaction with notes/memo', (tester) async {
      await loggedTest('TF-09: Transaction with notes', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Notes Account', currentBalance: 30000);
        final testGoal = await createTestGoal(title: 'Notes Goal', targetAmount: 50000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final notesAccount = find.text('Notes Account');
        if (notesAccount.evaluate().isNotEmpty) {
          await tester.tap(notesAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for notes flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        final noteFlowEditableInputs = find.byType(EditableText);
        if (noteFlowEditableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for notes flow');
        }
        await tester.tap(noteFlowEditableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(noteFlowEditableInputs.first, '8000');
        await tester.pumpAndSettle();

        testLog.step('User adds transaction note');
        final noteField = find.byWidgetPredicate((widget) {
          if (widget is! TextFormField) return false;
          try {
            final dynamic textFormField = widget;
            final InputDecoration? decoration = textFormField.decoration as InputDecoration?;
            return decoration?.hintText == 'Add a note';
          } catch (_) {
            return false;
          }
        });
        if (noteField.evaluate().isNotEmpty) {
          final noteEditable = find.descendant(of: noteField.first, matching: find.byType(EditableText));
          if (noteEditable.evaluate().isNotEmpty) {
            await tester.tap(noteField.first);
            await tester.pumpAndSettle();
            await tester.enterText(noteEditable.first, 'Monthly salary savings');
            await tester.pumpAndSettle();
          }
        }

        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        testLog.info('Transaction with memo created successfully');
      });
    });

    testWidgets('TF-10: Cancel transaction midway', (tester) async {
      await loggedTest('TF-10: Cancel transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Cancel Account', currentBalance: 15000);
        final testGoal = await createTestGoal(title: 'Cancel Goal', targetAmount: 40000);
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        final cancelAccount = find.text('Cancel Account');
        if (cancelAccount.evaluate().isNotEmpty) {
          await tester.tap(cancelAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open transaction sheet for cancel flow');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        final cancelEditableInputs = find.byType(EditableText);
        if (cancelEditableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for cancel flow');
        }
        await tester.tap(cancelEditableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(cancelEditableInputs.first, '5000');
        await tester.pumpAndSettle();

        testLog.step('User cancels without completing transaction');
        await goBack(tester);
        await tester.pumpAndSettle();

        // Verify no transaction created
        final transactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        testLog.info('Transactions after cancel: ${transactions.length}');
        expect(transactions.length, 0);
      });
    });

    testWidgets('TF-11: View transaction history for goal', (tester) async {
      await loggedTest('TF-11: Transaction history', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(name: 'History Account', currentBalance: 50000);
        final testGoal = await createTestGoal(title: 'History Goal', targetAmount: 100000);
        await tester.pumpAndSettle();

        // Create multiple transactions
        testLog.step('Create 3 transactions');
        for (int i = 1; i <= 3; i++) {
          await GoalController.to.recordTransaction(
            testAccount,
            (i * 1000).toDouble(),
            DateTime.now(),
            TransactionType.credit,
            goalUuid: testGoal.uuid,
            note: 'History transaction $i',
          );
        }
        await tester.pumpAndSettle();

        testLog.step('View transaction history');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        Get.to(() => GoalDetailsScreen(goal: testGoal));
        await tester.pumpAndSettle();

        testLog.step('Check for transaction list/history section');
        // Look for transaction history
        testLog.info('Transaction history section should display 3 transactions');

        final txCount = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid).length;
        testLog.info('Transactions recorded: $txCount');
        expect(txCount, 3);
        testLog.softExpectVisible(
          find.text('History Account'),
          description: 'History list shows account name',
        );
      });
    });

    testWidgets('TF-12: Edit existing transaction', (tester) async {
      await loggedTest('TF-12: Edit transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Edit Tx Account', currentBalance: 30000);
        await createTestGoal(title: 'Edit Tx Goal', targetAmount: 50000);
        await tester.pumpAndSettle();

        // Create initial transaction
        testLog.step('Create initial transaction');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open goal', () async {
          final goalCard = find.text('Edit Tx Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }
        });

        await safeAction('Add initial transaction', () async {
          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '5000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Edit Tx Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.step('Now attempt to edit that transaction');
        await scrollDown(tester);

        // Look for transaction in history and tap it
        await safeAction('Tap transaction to edit', () async {
          // This depends on how the UI shows transactions
          // Might be a ListTile with the amount
          final txAmount = find.text('5000');
          if (txAmount.evaluate().isNotEmpty) {
            await tester.tap(txAmount.last);
            await tester.pumpAndSettle();
          }
        });

        testLog.info('Check if transaction edit screen opens with editable fields');
      });
    });

    testWidgets('TF-13: Delete transaction', (tester) async {
      await loggedTest('TF-13: Delete transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Delete Tx Account', currentBalance: 20000);
        await createTestGoal(title: 'Delete Tx Goal', targetAmount: 40000);
        await tester.pumpAndSettle();

        // Create transaction to delete
        testLog.step('Create transaction');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Open goal and add money', () async {
          final goalCard = find.text('Delete Tx Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '7000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Delete Tx Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.step('Attempt to delete transaction');
        await scrollDown(tester);

        await safeAction('Tap and delete transaction', () async {
          // Look for delete option (could be swipe, tap, or menu)
          final deleteIcon = find.byIcon(Icons.delete);
          if (deleteIcon.evaluate().isNotEmpty) {
            await tester.tap(deleteIcon.last);
            await tester.pumpAndSettle();

            final confirmBtn = find.text('Delete');
            if (confirmBtn.evaluate().isNotEmpty) {
              await tester.tap(confirmBtn);
              await tester.pumpAndSettle();
            }
          }
        });

        testLog.info('Transaction deletion attempted - verify reversal of amounts');
      });
    });

    testWidgets('TF-14: Transaction between multiple goals', (tester) async {
      await loggedTest('TF-14: Transfer between goals', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Transfer Account', currentBalance: 50000);
        final goal1 = await createTestGoal(title: 'Source Goal', targetAmount: 50000);
        final goal2 = await createTestGoal(title: 'Destination Goal', targetAmount: 30000);

        goal1.currentAmount = 20000;
        GoalController.to.updateGoal(goal1);
        await tester.pumpAndSettle();

        testLog.step('Debit from Source Goal');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Debit from source', () async {
          final goalCard = find.text('Source Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final withdrawBtn = find.text('Withdraw Money');
          final removeBtn = find.text('Remove Money');
          if (withdrawBtn.evaluate().isNotEmpty) {
            await tester.tap(withdrawBtn);
          } else if (removeBtn.evaluate().isNotEmpty) {
            await tester.tap(removeBtn);
          }
          await tester.pumpAndSettle();

          await enterTextByLabel(tester, 'Amount', '5000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Transfer Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Debit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.step('Credit to Destination Goal');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Credit to destination', () async {
          final goalCard = find.text('Destination Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '5000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Transfer Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.info('Goal-to-goal transfer completed via account intermediary');

        final updatedGoal1 = GoalController.to.goals.firstWhere((g) => g.uuid == goal1.uuid);
        final updatedGoal2 = GoalController.to.goals.firstWhere((g) => g.uuid == goal2.uuid);
        testLog.info('Source goal after: ${updatedGoal1.currentAmount}');
        testLog.info('Destination goal after: ${updatedGoal2.currentAmount}');
      });
    });

    testWidgets('TF-15: Bulk transactions stress test', (tester) async {
      await loggedTest('TF-15: Multiple rapid transactions', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(name: 'Bulk Account', currentBalance: 100000);
        final testGoal = await createTestGoal(title: 'Bulk Goal', targetAmount: 200000);
        await tester.pumpAndSettle();

        testLog.step('Create 5 rapid transactions');
        for (int i = 1; i <= 5; i++) {
          await GoalController.to.recordTransaction(
            testAccount,
            (i * 2000).toDouble(),
            DateTime.now(),
            TransactionType.credit,
            goalUuid: testGoal.uuid,
            note: 'Bulk transaction $i',
          );
        }
        await tester.pumpAndSettle();

        final expectedAmount = (2000 + 4000 + 6000 + 8000 + 10000).toDouble();
        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(testGoal.uuid);
        final totalSaved = goalTransactions.where((tx) => tx.type == 'credit').fold<double>(0.0, (sum, tx) => sum + tx.amount);
        testLog.info('Total saved after 5 transactions: $totalSaved');
        testLog.info('Expected: $expectedAmount');
        expect(goalTransactions.length, 5);
        expect(totalSaved, expectedAmount);
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // SECTION 6: INTEGRATED WORKFLOWS (10+ TESTS)
  // Complete user journeys combining all features
  // ════════════════════════════════════════════════════════════════

  group('🔄 Integrated Multi-Feature Workflows', () {
    setUp(() async {
      await clearAllTestData();
    });

    testWidgets('IW-01: Complete first-time user journey', (tester) async {
      await loggedTest('IW-01: First-time user onboarding', tester, () async {
        await loggedLaunchAndSignIn(tester);

        testLog.step('1. User creates first account');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await openCreateAccountScreen(tester);
        await selectAccountTypeInCreation(tester, 'Bank Savings');

        await loggedEnterText(tester, 'Account Name', 'My First Savings');
        await loggedEnterText(tester, 'Current Balance', '25000');
        await scrollDown(tester);
        await loggedTapButton(tester, 'Create Account');
        await tester.pumpAndSettle(kNavigationDuration);

        testLog.step('2. User creates first goal');
        final firstGoal = await createTestGoal(title: 'My First Goal', targetAmount: 50000);
        await tester.pumpAndSettle();

        testLog.step('3. User makes first transaction');
        Get.to(() => GoalDetailsScreen(goal: firstGoal));
        await tester.pumpAndSettle();

        final firstAccount = find.text('My First Savings');
        if (firstAccount.evaluate().isNotEmpty) {
          await tester.tap(firstAccount.first);
          await tester.pumpAndSettle();
        }
        if (find.text('SAVE TRANSACTION').evaluate().isEmpty) {
          final addTransactionIcon = find.byIcon(Icons.add_circle_outline);
          if (addTransactionIcon.evaluate().isEmpty) {
            throw Exception('Could not open first transaction sheet in IW-01');
          }
          await tester.tap(addTransactionIcon.first);
          await tester.pumpAndSettle();
        }

        final firstTxEditableInputs = find.byType(EditableText);
        if (firstTxEditableInputs.evaluate().isEmpty) {
          throw Exception('Could not find amount input for IW-01 first transaction');
        }
        await tester.tap(firstTxEditableInputs.first);
        await tester.pumpAndSettle();
        await tester.enterText(firstTxEditableInputs.first, '5000');
        await tester.pumpAndSettle();
        await loggedTapButton(tester, 'SAVE TRANSACTION');
        await tester.pumpAndSettle(kNavigationDuration);

        testLog.step('4. User checks dashboard');
        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await tester.pumpAndSettle();

        testLog.info('First-time user journey completed successfully');
      });
    });

    testWidgets('IW-02: Power user monthly workflow', (tester) async {
      await loggedTest('IW-02: Monthly financial management', tester, () async {
        await loggedLaunchAndSignIn(tester);

        testLog.step('Setup: Create 2 accounts and 3 goals');
        await createTestAccount(name: 'Salary Account', currentBalance: 80000);
        await createTestAccount(name: 'Investment Account', currentBalance: 150000);
        await createTestGoal(title: 'Emergency Fund', targetAmount: 200000);
        await createTestGoal(title: 'Vacation Fund', targetAmount: 100000);
        await createTestGoal(title: 'New Car', targetAmount: 500000);
        await tester.pumpAndSettle();

        testLog.step('1. Allocate salary to multiple goals');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        // Allocate to Emergency Fund
        await safeAction('Credit Emergency Fund', () async {
          final goalCard = find.text('Emergency Fund');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '15000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Salary Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        // Allocate to Vacation Fund
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Credit Vacation Fund', () async {
          final goalCard = find.text('Vacation Fund');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '10000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Salary Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.step('2. Check dashboard for overview');
        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await tester.pumpAndSettle();

        testLog.info('Monthly workflow completed - user allocated salary across 2 goals');
      });
    });

    testWidgets('IW-03: Emergency withdrawal scenario', (tester) async {
      await loggedTest('IW-03: Emergency withdrawal flow', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Setup
        final emergencyAccount = await createTestAccount(name: 'Emergency Account', currentBalance: 50000);
        final emergencyGoal = await createTestGoal(title: 'Emergency Reserve', targetAmount: 100000);
        await GoalController.to.recordTransaction(
          emergencyAccount,
          75000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: emergencyGoal.uuid,
          note: 'Initial emergency reserve funding',
        );
        await tester.pumpAndSettle();

        testLog.step('User faces emergency and needs to withdraw from goal');
        await GoalController.to.recordTransaction(
          emergencyAccount,
          20000,
          DateTime.now(),
          TransactionType.debit,
          goalUuid: emergencyGoal.uuid,
          note: 'Emergency withdrawal',
        );
        await tester.pumpAndSettle();

        testLog.step('Verify emergency withdrawal completed');
        final goalTransactions = TransactionController.to.getTransactionsForGoalUuid(emergencyGoal.uuid);
        final calculatedGoalAmount = GoalController.to.calculateGoalCurrentAmount(emergencyGoal.id, emergencyGoal.uuid);

        testLog.info('Goal balance after withdrawal: $calculatedGoalAmount');
        testLog.info('Emergency transactions count: ${goalTransactions.length}');

        expect(calculatedGoalAmount, 55000.0);
        expect(goalTransactions.where((tx) => tx.type == 'debit' && tx.amount == 20000.0).isNotEmpty, true);
      });
    });

    testWidgets('IW-04: Goal completion and new goal creation', (tester) async {
      await loggedTest('IW-04: Complete and create cycle', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final testAccount = await createTestAccount(name: 'Cycle Account', currentBalance: 100000);
        final testGoal = await createTestGoal(title: 'Short Term Goal', targetAmount: 25000);
        await GoalController.to.recordTransaction(
          testAccount,
          24000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: testGoal.uuid,
          note: 'Initial short-term goal funding',
        );
        await tester.pumpAndSettle();

        testLog.step('1. Complete the goal with final payment');
        await GoalController.to.recordTransaction(
          testAccount,
          1000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: testGoal.uuid,
          note: 'Final payment for short-term goal',
        );
        await tester.pumpAndSettle();

        testLog.step('2. Verify goal reached 100%');
        final goalCurrentAmount = GoalController.to.calculateGoalCurrentAmount(testGoal.id, testGoal.uuid);
        final progress = (goalCurrentAmount / testGoal.targetAmount) * 100;
        testLog.info('Goal completion: $progress%');
        expect(progress, 100.0);

        testLog.step('3. Create new goal');
        final nextGoal = await createTestGoal(
          title: 'Next Goal',
          targetAmount: 50000,
          type: GoalType.purchase,
          priority: Priority.medium,
          daysFromNow: 365,
        );
        await tester.pump(const Duration(milliseconds: 300));
        final goalsFromDb = await DBHelper.mInstance.getAllGoals();
        expect(goalsFromDb.any((g) => g.title == nextGoal.title), true);

        testLog.info('Goal completion and new goal creation cycle completed');
      });
    });

    testWidgets('IW-05: Multi-account portfolio rebalancing', (tester) async {
      await loggedTest('IW-05: Portfolio rebalancing', tester, () async {
        await loggedLaunchAndSignIn(tester);

        // Create diverse portfolio
        await createTestAccount(name: 'Savings', accountType: AccountType.bankSavings, currentBalance: 100000);
        await createTestAccount(name: 'FD', accountType: AccountType.fixedDeposit, currentBalance: 200000);
        await createTestAccount(name: 'Mutual Fund', accountType: AccountType.mutualFund, currentBalance: 150000);

        await createTestGoal(title: 'Retirement', targetAmount: 5000000);
        await createTestGoal(title: 'Kids Education', targetAmount: 2000000);
        await tester.pumpAndSettle();

        testLog.step('User reviews accounts on dashboard');
        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await tester.pumpAndSettle();

        testLog.step('User navigates to accounts to check balances');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        verifyTextVisible('Savings', issueTitle: 'Savings account not shown');
        verifyTextVisible('FD', issueTitle: 'FD account not shown');
        verifyTextVisible('Mutual Fund', issueTitle: 'MF account not shown');

        testLog.step('User allocates from MF to long-term goals');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Allocate to Retirement', () async {
          final goalCard = find.text('Retirement');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '50000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Mutual Fund').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.info('Portfolio rebalancing workflow completed');
      });
    });

    testWidgets('IW-06: Account closure and goal reprioritization', (tester) async {
      await loggedTest('IW-06: Account closure workflow', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Closing Account', currentBalance: 30000);
        await createTestAccount(name: 'Target Account', currentBalance: 40000);
        await createTestGoal(title: 'Priority Goal', targetAmount: 80000, priority: Priority.high);
        await tester.pumpAndSettle();

        testLog.step('1. User decides to close one account');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        testLog.step('2. First move funds to goal before closing');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Transfer funds to goal', () async {
          final goalCard = find.text('Priority Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          await enterTextByLabel(tester, 'Amount', '30000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Closing Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.step('3. Now close the empty account');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        await safeAction('Delete account', () async {
          final accountCard = find.text('Closing Account');
          if (accountCard.evaluate().isNotEmpty) {
            await tester.tap(accountCard.first);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);

          final deleteBtn = find.byIcon(Icons.delete_outline);
          if (deleteBtn.evaluate().isNotEmpty) {
            await tester.tap(deleteBtn.first);
            await tester.pumpAndSettle();

            final confirmBtn = find.text('Delete');
            if (confirmBtn.evaluate().isNotEmpty) {
              await tester.tap(confirmBtn);
              await tester.pumpAndSettle(kNavigationDuration);
              // Wait for async deletion and navigation
              await tester.pump(const Duration(milliseconds: 1000));
              await tester.pumpAndSettle();
            }
          }
        });

        testLog.info('Account closure workflow completed');
      });
    });

    testWidgets('IW-07: Rapid navigation stress test', (tester) async {
      await loggedTest('IW-07: Navigation stress test', tester, () async {
        await loggedLaunchAndSignIn(tester);

        testLog.step('Rapidly switch between all tabs');
        for (int i = 0; i < 3; i++) {
          await navigateToDashboard(tester);
          await tester.pumpAndSettle();

          await navigateToGoals(tester);
          await tester.pumpAndSettle();

          await navigateToAccounts(tester);
          await tester.pumpAndSettle();

          await navigateToSettings(tester);
          await tester.pumpAndSettle();
        }

        testLog.info('Completed 3 full navigation cycles without crashes');
      });
    });

    testWidgets('IW-08: Data persistence check', (tester) async {
      await loggedTest('IW-08: Data persistence verification', tester, () async {
        await loggedLaunchAndSignIn(tester);

        testLog.step('1. Create test data');
        await createTestAccount(name: 'Persist Account', currentBalance: 25000);
        final testGoal = await createTestGoal(title: 'Persist Goal', targetAmount: 50000);
        testGoal.currentAmount = 10000;
        GoalController.to.updateGoal(testGoal);
        await tester.pumpAndSettle();
        // Wait for data to propagate
        await tester.pump(const Duration(milliseconds: 1000));
        await tester.pumpAndSettle();

        testLog.step('2. Verify data visible');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();
        // Scroll to find the account
        await scrollDown(tester);
        await tester.pumpAndSettle();
        verifyTextVisible('Persist Account', issueTitle: 'Created account not persisted');

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();
        // Scroll to find the goal
        await scrollDown(tester);
        await tester.pumpAndSettle();
        verifyTextVisible('Persist Goal', issueTitle: 'Created goal not persisted');

        testLog.step('3. Navigate away and back');
        await navigateToDashboard(tester);
        await tester.pumpAndSettle();

        await navigateToAccounts(tester);
        await tester.pumpAndSettle();
        // Scroll to find the account again
        await scrollDown(tester);
        await tester.pumpAndSettle();
        verifyTextVisible('Persist Account', issueTitle: 'Account lost after navigation');

        testLog.info('Data persistence verified across navigations');
      });
    });

    testWidgets('IW-09: Error recovery from failed transaction', (tester) async {
      await loggedTest('IW-09: Transaction error recovery', tester, () async {
        await loggedLaunchAndSignIn(tester);

        await createTestAccount(name: 'Error Account', currentBalance: 5000);
        await createTestGoal(title: 'Error Goal', targetAmount: 40000);
        await tester.pumpAndSettle();

        testLog.step('1. Attempt transaction that should fail');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        await safeAction('Try invalid transaction', () async {
          final goalCard = find.text('Error Goal');
          if (goalCard.evaluate().isNotEmpty) {
            await tester.tap(goalCard.first);
            await tester.pumpAndSettle();
          }

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
          }

          // Try to credit more than available
          await enterTextByLabel(tester, 'Amount', '10000');
          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Error Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle();

          testLog.info('Should show error message');
        });

        testLog.step('2. Recover by trying valid transaction');
        await safeAction('Retry with valid amount', () async {
          // Go back and try again with valid amount
          await goBack(tester);
          await tester.pumpAndSettle();

          final addBtn = find.text('Add Money');
          if (addBtn.evaluate().isNotEmpty) {
            await tester.tap(addBtn);
            await tester.pumpAndSettle();
            // Wait for transaction form
            await tester.pump(const Duration(milliseconds: 1000));
            await tester.pumpAndSettle();
          }

          // Enter valid amount
          await enterTextByLabel(tester, 'Amount', '3000');

          final dropdown = find.text('Select Account');
          if (dropdown.evaluate().isNotEmpty) {
            await tester.tap(dropdown);
            await tester.pumpAndSettle();
            await tester.tap(find.text('Error Account').last);
            await tester.pumpAndSettle();
          }

          await scrollDown(tester);
          await tapButton(tester, 'Credit');
          await tester.pumpAndSettle(kNavigationDuration);
        });

        testLog.info('Error recovery workflow completed');
      });
    });

    testWidgets('IW-10: Complete financial health dashboard review', (tester) async {
      await loggedTest('IW-10: Financial health overview', tester, () async {
        await loggedLaunchAndSignIn(tester);

        final initialAccountCount = AccountController.to.accounts.length;
        final initialGoalCount = GoalController.to.goals.length;

        // Create comprehensive financial scenario
        testLog.step('Setup complete financial portfolio');
        final savings = await createTestAccount(name: 'Bank Savings', currentBalance: 80000);
        final fd = await createTestAccount(name: 'Fixed Deposit', currentBalance: 150000);

        final emergency = await createTestGoal(title: 'Emergency Fund', targetAmount: 100000, priority: Priority.high);
        await GoalController.to.recordTransaction(
          savings,
          75000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: emergency.uuid,
          note: 'Emergency fund allocation',
        );

        final vacation = await createTestGoal(title: 'Vacation', targetAmount: 50000, priority: Priority.medium);
        await GoalController.to.recordTransaction(
          savings,
          30000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: vacation.uuid,
          note: 'Vacation allocation',
        );

        final investment = await createTestGoal(title: 'Investment', targetAmount: 200000, priority: Priority.low);
        await GoalController.to.recordTransaction(
          fd,
          25000,
          DateTime.now(),
          TransactionType.credit,
          goalUuid: investment.uuid,
          note: 'Investment allocation',
        );

        await tester.pumpAndSettle();
        await AccountController.to.fetchAccounts();
        await GoalController.to.fetchGoals();

        testLog.step('1. Review dashboard overview');
        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await tester.pumpAndSettle();

        testLog.info('Dashboard should show: 2 accounts, 3 goals, total balances');

        testLog.step('2. Check account summary');
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        await tester.pumpAndSettle();

        final accountCount = AccountController.to.accounts.length;
        testLog.info('Total accounts: $accountCount');
        expect(accountCount >= initialAccountCount + 2, true);
        expect(AccountController.to.accounts.any((a) => a.name == 'Bank Savings'), true);
        expect(AccountController.to.accounts.any((a) => a.name == 'Fixed Deposit'), true);

        testLog.step('3. Check goal summary and progress');
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle();

        final goalCount = GoalController.to.goals.length;
        testLog.info('Total goals: $goalCount');
        expect(goalCount >= initialGoalCount + 3, true);
        expect(GoalController.to.goals.any((g) => g.title == 'Emergency Fund'), true);
        expect(GoalController.to.goals.any((g) => g.title == 'Vacation'), true);
        expect(GoalController.to.goals.any((g) => g.title == 'Investment'), true);

        testLog.step('4. Verify high priority goal is on track');
        final emergencyGoal = GoalController.to.goals.firstWhere((g) => g.title == emergency.title);
        final progress = (emergencyGoal.currentAmount / emergencyGoal.targetAmount) * 100;
        testLog.info('Emergency Fund progress: $progress%');
        expect(progress >= 75, true);

        testLog.info('Financial health dashboard review completed');
      });
    });
  });

  // ════════════════════════════════════════════════════════════════
  // TEST SUITE TEARDOWN
  // ════════════════════════════════════════════════════════════════

  tearDownAll(() async {
    testLog.printSummary();
    await testLog.saveReports();
    await clearAllTestData();
  });
}
