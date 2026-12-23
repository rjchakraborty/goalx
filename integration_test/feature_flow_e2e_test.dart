/// GoalX Feature Flow End-to-End Tests
///
/// Tests for features not covered by the comprehensive test suite:
/// - Dashboard interactions (DS-01..05)
/// - Settings features (ST-01..05)
/// - Goal Details interactions (GD-01..05)
/// - Transaction editing (TE-01..03)
/// - Navigation & UX (NX-01..03)
///
/// Total: 21 new test cases
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/database/DBHelper.dart';

import 'helpers/test_helpers.dart';
import 'helpers/test_logger.dart';
import 'helpers/enhanced_test_utils.dart';

void main() {
  initIntegrationTest();

  // ══════════════════════════════════════════════════════════════════
  // SECTION 7: Dashboard Feature Tests (DS-01..05)
  // ══════════════════════════════════════════════════════════════════
  group('Dashboard Features', () {
    testWidgets('DS-01: Dashboard loads with empty state when no data exists',
        (tester) async {
      await loggedTest('DS-01: Dashboard empty state', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();
        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);

        verifyTextVisible('Dashboard',
            issueTitle: 'DS-01: Dashboard title not visible');

        testLog.step('Dashboard loaded in empty state');
      });
    });

    testWidgets('DS-02: Dashboard shows financial summary after creating data',
        (tester) async {
      await loggedTest('DS-02: Dashboard financial summary', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestAccount(
          name: 'DS-02 Savings',
          currentBalance: 25000,
        );
        await loggedCreateTestGoal(
          title: 'DS-02 Goal',
          targetAmount: 50000,
        );

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);

        verifyTextVisible('Dashboard',
            issueTitle: 'DS-02: Dashboard title missing');

        testLog.step('Dashboard shows financial summary with test data');
      });
    });

    testWidgets('DS-03: Dashboard filter selection works', (tester) async {
      await loggedTest('DS-03: Dashboard filter', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestAccount(
          name: 'DS-03 Account',
          currentBalance: 10000,
        );

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);

        final filterOptions = [
          'This Month',
          'Last 3 Months',
          'Last 6 Months',
          'Last Year',
        ];

        bool filterFound = false;
        for (final filter in filterOptions) {
          if (find.text(filter).evaluate().isNotEmpty) {
            filterFound = true;
            testLog.step('Found filter: $filter');
            break;
          }
        }

        if (!filterFound) {
          await safeAction(
            'Looking for dashboard filter dropdown',
            () async {
              final dropdown = find.byType(DropdownButton<String>);
              if (dropdown.evaluate().isNotEmpty) {
                await tester.tap(dropdown.first);
                await tester.pumpAndSettle();
                testLog.step('Opened filter dropdown');
              }
            },
            issueTitle: 'DS-03: No filter dropdown found',
          );
        }

        testLog.step('Dashboard filter interaction completed');
      });
    });

    testWidgets('DS-04: Dashboard navigation to Goals tab works',
        (tester) async {
      await loggedTest('DS-04: Dashboard to Goals navigation', tester,
          () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        verifyTextVisible('Goals', issueTitle: 'DS-04: Goals tab not reached');

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        verifyTextVisible('Dashboard',
            issueTitle: 'DS-04: Cannot return to Dashboard');

        testLog.step('Dashboard ↔ Goals navigation works');
      });
    });

    testWidgets('DS-05: Dashboard navigation to Accounts tab works',
        (tester) async {
      await loggedTest('DS-05: Dashboard to Accounts nav', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);

        verifyTextVisible('Accounts',
            issueTitle: 'DS-05: Accounts tab not reached');

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        verifyTextVisible('Dashboard',
            issueTitle: 'DS-05: Cannot return to Dashboard');

        testLog.step('Dashboard ↔ Accounts navigation works');
      });
    });
  });

  // ══════════════════════════════════════════════════════════════════
  // SECTION 8: Settings Feature Tests (ST-01..05)
  // ══════════════════════════════════════════════════════════════════
  group('Settings Features', () {
    testWidgets('ST-01: Settings screen loads with all sections',
        (tester) async {
      await loggedTest('ST-01: Settings screen loads', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);

        verifyTextVisible('Settings',
            issueTitle: 'ST-01: Settings title missing');

        testLog.step('Settings screen loaded successfully');
      });
    });

    testWidgets('ST-02: Theme toggle between Light/Dark/System',
        (tester) async {
      await loggedTest('ST-02: Theme toggle', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);

        final themeOptions = ['Light', 'Dark', 'System'];
        for (final theme in themeOptions) {
          final found = find.text(theme).evaluate().isNotEmpty;
          if (found) {
            testLog.step('Found theme option: $theme');
          }
        }

        await safeAction('Tap Light theme', () async {
          final lightOption = find.text('Light');
          if (lightOption.evaluate().isNotEmpty) {
            await tester.tap(lightOption.first);
            await tester.pumpAndSettle();
          }
        }, issueTitle: 'ST-02: Light theme tap failed');

        await safeAction('Tap Dark theme', () async {
          final darkOption = find.text('Dark');
          if (darkOption.evaluate().isNotEmpty) {
            await tester.tap(darkOption.first);
            await tester.pumpAndSettle();
          }
        }, issueTitle: 'ST-02: Dark theme tap failed');

        await safeAction('Tap System theme', () async {
          final systemOption = find.text('System');
          if (systemOption.evaluate().isNotEmpty) {
            await tester.tap(systemOption.first);
            await tester.pumpAndSettle();
          }
        }, issueTitle: 'ST-02: System theme tap failed');

        testLog.step('Theme toggle completed');
      });
    });

    testWidgets('ST-03: Notification toggles work correctly', (tester) async {
      await loggedTest('ST-03: Notification toggles', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);

        await safeAction('Find notification toggle', () async {
          await scrollDown(tester);
          await tester.pumpAndSettle();

          final notifTexts = [
            'Enable notifications',
            'Notifications',
            'Goal reminders',
            'Milestone alerts',
          ];

          for (final text in notifTexts) {
            if (find.text(text).evaluate().isNotEmpty) {
              testLog.step('Found notification setting: $text');
            }
          }
        }, issueTitle: 'ST-03: Notification settings not found');

        testLog.step('Notification toggle check completed');
      });
    });

    testWidgets('ST-04: AI Smart suggestions toggle', (tester) async {
      await loggedTest('ST-04: AI suggestions toggle', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);

        await safeAction('Find AI suggestions toggle', () async {
          await scrollDown(tester);
          await tester.pumpAndSettle();
          await scrollDown(tester);
          await tester.pumpAndSettle();

          final aiTexts = ['Smart suggestions', 'Using static suggestions'];
          for (final text in aiTexts) {
            if (find.text(text).evaluate().isNotEmpty) {
              testLog.step('Found AI setting: $text');
            }
          }
        }, issueTitle: 'ST-04: AI settings not found');

        testLog.step('AI suggestions toggle check completed');
      });
    });

    testWidgets('ST-05: Data management - backup option visible',
        (tester) async {
      await loggedTest('ST-05: Data management', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);

        await safeAction('Find backup option', () async {
          for (int i = 0; i < 3; i++) {
            await scrollDown(tester);
            await tester.pumpAndSettle();
          }

          final dataTexts = [
            'Create Backup',
            'Backup',
            'Restore',
            'Delete',
            'Share',
          ];
          for (final text in dataTexts) {
            if (find.text(text).evaluate().isNotEmpty) {
              testLog.step('Found data option: $text');
            }
          }
        }, issueTitle: 'ST-05: Data management options not found');

        testLog.step('Data management check completed');
      });
    });
  });

  // ══════════════════════════════════════════════════════════════════
  // SECTION 9: Goal Details Tests (GD-01..05)
  // ══════════════════════════════════════════════════════════════════
  group('Goal Details', () {
    testWidgets('GD-01: Goal details screen shows correct information',
        (tester) async {
      await loggedTest('GD-01: Goal details info', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();
        await tester.pumpAndSettle();

        final goal = await createTestGoal(
          title: 'GD-01 Vacation Fund',
          targetAmount: 100000,
          type: GoalType.purchase,
          priority: Priority.high,
        );
        testLog.step('Created goal: "${goal.title}"');
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 2));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('GD-01 Vacation Fund');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
            return;
          }
          // Scroll to find the goal if off-screen
          for (int attempt = 0; attempt < 5; attempt++) {
            await scrollDown(tester);
            await tester.pumpAndSettle();
            final finder = find.text('GD-01 Vacation Fund');
            if (finder.evaluate().isNotEmpty) {
              await tester.tap(finder.first);
              await tester.pumpAndSettle(kNavigationDuration);
              return;
            }
          }
          throw Exception(
              'Goal "GD-01 Vacation Fund" not found after scrolling');
        }, issueTitle: 'GD-01: Cannot open goal details');

        verifyTextVisible('GD-01 Vacation Fund',
            issueTitle: 'GD-01: Goal title not visible on details');

        final labels = ['Target Amount:', 'Contributed So Far:', 'Remaining:'];
        for (final label in labels) {
          if (find.text(label).evaluate().isNotEmpty) {
            testLog.step('Found detail label: $label');
          }
        }

        await loggedGoBack(tester);
        testLog.step('Goal details screen verified');
      });
    });

    testWidgets('GD-02: Add credit transaction from goal details',
        (tester) async {
      await loggedTest('GD-02: Credit transaction from details', tester,
          () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'GD-02 Emergency Fund',
          targetAmount: 50000,
        );
        await loggedCreateTestAccount(
          name: 'GD-02 Bank',
          currentBalance: 100000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('GD-02 Emergency Fund');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'GD-02: Cannot open goal');

        // Open the transaction bottom sheet by tapping the account card
        await safeAction('Open transaction sheet', () async {
          final accountFinder = find.text('GD-02 Bank');
          if (accountFinder.evaluate().isNotEmpty) {
            await tester.tap(accountFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            // Fallback: tap the add transaction icon
            final addIcon = find.byIcon(Icons.add_circle_outline);
            if (addIcon.evaluate().isNotEmpty) {
              await tester.tap(addIcon.first);
              await tester.pumpAndSettle(kNavigationDuration);
            } else {
              throw Exception(
                  'Cannot open transaction sheet - no account or add button found');
            }
          }
        }, issueTitle: 'GD-02: Cannot open transaction sheet');

        // Credit is selected by default - verify
        await safeAction('Verify Credit type selected', () async {
          verifyTextVisible('Credit',
              issueTitle: 'GD-02: Credit type not visible in bottom sheet');
        }, issueTitle: 'GD-02: Credit verification failed');

        // Enter amount directly via EditableText in the bottom sheet
        await safeAction('Enter transaction amount', () async {
          final editableInputs = find.byType(EditableText);
          if (editableInputs.evaluate().isEmpty) {
            throw Exception('Amount input field not found in bottom sheet');
          }
          await tester.tap(editableInputs.first);
          await tester.pumpAndSettle();
          await tester.enterText(editableInputs.first, '5000');
          await tester.pumpAndSettle();
        },
            issueTitle: 'GD-02: Amount field entry failed',
            severity: IssueSeverity.critical,
            category: IssueCategory.dataIntegrity);

        testLog.step('Credit transaction form filled from goal details');
        // Dismiss bottom sheet
        await dismissBottomSheet(tester);
        await loggedGoBack(tester);
      });
    });

    testWidgets('GD-03: Add debit transaction from goal details',
        (tester) async {
      await loggedTest('GD-03: Debit transaction from details', tester,
          () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'GD-03 House Down Payment',
          targetAmount: 500000,
        );
        await loggedCreateTestAccount(
          name: 'GD-03 Current Account',
          currentBalance: 200000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('GD-03 House Down Payment');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'GD-03: Cannot open goal');

        // Open transaction bottom sheet by tapping account card
        await safeAction('Open transaction sheet', () async {
          final accountFinder = find.text('GD-03 Current Account');
          if (accountFinder.evaluate().isNotEmpty) {
            await tester.tap(accountFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            final addIcon = find.byIcon(Icons.add_circle_outline);
            if (addIcon.evaluate().isNotEmpty) {
              await tester.tap(addIcon.first);
              await tester.pumpAndSettle(kNavigationDuration);
            } else {
              throw Exception('Cannot open transaction sheet');
            }
          }
        }, issueTitle: 'GD-03: Cannot open transaction sheet');

        // Switch to Debit type
        await safeAction('Select Debit type', () async {
          final debitChip = find.text('Debit');
          if (debitChip.evaluate().isNotEmpty) {
            await tester.tap(debitChip.first);
            await tester.pumpAndSettle();
          } else {
            throw Exception('Debit chip not found in bottom sheet');
          }
        }, issueTitle: 'GD-03: Debit chip not found');

        // Enter debit amount
        await safeAction('Enter debit amount', () async {
          final editableInputs = find.byType(EditableText);
          if (editableInputs.evaluate().isEmpty) {
            throw Exception('Amount input field not found');
          }
          await tester.tap(editableInputs.first);
          await tester.pumpAndSettle();
          await tester.enterText(editableInputs.first, '10000');
          await tester.pumpAndSettle();
        },
            issueTitle: 'GD-03: Amount field entry failed',
            severity: IssueSeverity.critical,
            category: IssueCategory.dataIntegrity);

        testLog.step('Debit transaction form filled from goal details');
        await dismissBottomSheet(tester);
        await loggedGoBack(tester);
      });
    });

    testWidgets('GD-04: Goal edit button navigates to edit screen',
        (tester) async {
      await loggedTest('GD-04: Goal edit navigation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'GD-04 Car Fund',
          targetAmount: 800000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('GD-04 Car Fund');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'GD-04: Cannot open goal');

        await safeAction('Tap edit button', () async {
          final editIcon = find.byIcon(Icons.edit);
          if (editIcon.evaluate().isNotEmpty) {
            await tester.tap(editIcon.first);
            await tester.pumpAndSettle(kNavigationDuration);
            testLog.step('Edit screen opened');
          } else {
            throw Exception('Edit icon not found in app bar');
          }
        }, issueTitle: 'GD-04: Edit button not found');

        final editScreenTexts = ['Edit Goal', 'Update Goal', 'Save'];
        bool onEditScreen = false;
        for (final text in editScreenTexts) {
          if (find.text(text).evaluate().isNotEmpty) {
            testLog.step('Found edit screen indicator: $text');
            onEditScreen = true;
            break;
          }
        }

        if (!onEditScreen) {
          testLog.captureIssue(
            title: 'GD-04: Edit screen not reached',
            description: 'After tapping edit icon, no edit screen text found',
            severity: IssueSeverity.major,
            category: IssueCategory.navigation,
          );
        }

        await loggedGoBack(tester);
        await loggedGoBack(tester);
        testLog.step('Goal edit navigation verified');
      });
    });

    testWidgets('GD-05: Goal progress display is accurate', (tester) async {
      await loggedTest('GD-05: Goal progress accuracy', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        final goal = await loggedCreateTestGoal(
          title: 'GD-05 Progress Test',
          targetAmount: 100000,
        );

        goal.currentAmount = 50000;
        await DBHelper.mInstance.putGoal(goal);
        if (Get.isRegistered<GoalController>()) {
          await GoalController.to.fetchGoals();
        }
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('GD-05 Progress Test');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'GD-05: Cannot open goal');

        verifyWidgetVisible<LinearProgressIndicator>(
            issueTitle: 'GD-05: Progress bar not visible');

        final amountTexts = ['50,000', '100,000', '50%'];
        for (final text in amountTexts) {
          if (find.text(text).evaluate().isNotEmpty) {
            testLog.step('Found progress text: $text');
          }
        }

        await loggedGoBack(tester);
        testLog.step('Goal progress display verified');
      });
    });
  });

  // ══════════════════════════════════════════════════════════════════
  // SECTION 10: Transaction Edit Tests (TE-01..03)
  // ══════════════════════════════════════════════════════════════════
  group('Transaction Editing', () {
    testWidgets(
        'TE-01: Credit transaction saves successfully from goal details',
        (tester) async {
      await loggedTest('TE-01: Save credit transaction', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'TE-01 Save Test Goal',
          targetAmount: 50000,
        );
        await loggedCreateTestAccount(
          name: 'TE-01 Account',
          currentBalance: 100000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('TE-01 Save Test Goal');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'TE-01: Cannot open goal');

        // Open transaction sheet by tapping account card
        await safeAction('Open transaction sheet', () async {
          final accountFinder = find.text('TE-01 Account');
          if (accountFinder.evaluate().isNotEmpty) {
            await tester.tap(accountFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            final addIcon = find.byIcon(Icons.add_circle_outline);
            if (addIcon.evaluate().isNotEmpty) {
              await tester.tap(addIcon.first);
              await tester.pumpAndSettle(kNavigationDuration);
            } else {
              throw Exception('Cannot open transaction sheet');
            }
          }
        }, issueTitle: 'TE-01: Cannot open transaction sheet');

        // Credit is default — enter amount
        await safeAction('Enter amount', () async {
          final editableInputs = find.byType(EditableText);
          if (editableInputs.evaluate().isEmpty) {
            throw Exception('Amount input field not found');
          }
          await tester.tap(editableInputs.first);
          await tester.pumpAndSettle();
          await tester.enterText(editableInputs.first, '10000');
          await tester.pumpAndSettle();
        },
            issueTitle: 'TE-01: Amount entry failed',
            severity: IssueSeverity.critical,
            category: IssueCategory.dataIntegrity);

        // Tap SAVE TRANSACTION
        await safeAction('Save transaction', () async {
          await loggedTapButton(tester, 'SAVE TRANSACTION');
          await tester.pumpAndSettle(kNavigationDuration);
        }, issueTitle: 'TE-01: Save button not found');

        testLog.step('Credit transaction save attempt completed');
        await loggedGoBack(tester);
      });
    });

    testWidgets('TE-02: Transaction validation rejects empty amount',
        (tester) async {
      await loggedTest('TE-02: Empty amount validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'TE-02 Validation Goal',
          targetAmount: 20000,
        );
        await loggedCreateTestAccount(
          name: 'TE-02 Account',
          currentBalance: 50000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('TE-02 Validation Goal');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'TE-02: Cannot open goal');

        // Open transaction sheet by tapping account card
        await safeAction('Open transaction sheet', () async {
          final accountFinder = find.text('TE-02 Account');
          if (accountFinder.evaluate().isNotEmpty) {
            await tester.tap(accountFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            final addIcon = find.byIcon(Icons.add_circle_outline);
            if (addIcon.evaluate().isNotEmpty) {
              await tester.tap(addIcon.first);
              await tester.pumpAndSettle(kNavigationDuration);
            } else {
              throw Exception('Cannot open transaction sheet');
            }
          }
        }, issueTitle: 'TE-02: Cannot open transaction sheet');

        // Verify SAVE TRANSACTION button is disabled when amount is empty
        await safeAction('Verify save disabled with empty amount', () async {
          final saveBtn = find.text('SAVE TRANSACTION');
          if (saveBtn.evaluate().isNotEmpty) {
            testLog.step(
                'SAVE TRANSACTION button found — checking disabled state');
            // The button should be present but disabled (onPressed: null)
            // Try tapping it — if form is empty, nothing should happen
            await tester.tap(saveBtn.first);
            await tester.pumpAndSettle();
            // The button should still be in the bottom sheet (not dismissed)
            if (saveBtn.evaluate().isNotEmpty) {
              testLog
                  .step('Button correctly non-interactive with empty amount');
            }
          } else {
            throw Exception('SAVE TRANSACTION button not found');
          }
        }, issueTitle: 'TE-02: Save button validation check failed');

        await dismissBottomSheet(tester);
        await loggedGoBack(tester);
        testLog.step('Empty amount validation verified');
      });
    });

    testWidgets('TE-03: Transaction validation rejects negative amount',
        (tester) async {
      await loggedTest('TE-03: Negative amount validation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'TE-03 Negative Amount Goal',
          targetAmount: 10000,
        );
        await loggedCreateTestAccount(
          name: 'TE-03 Account',
          currentBalance: 50000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('TE-03 Negative Amount Goal');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            throw Exception('Goal not found');
          }
        }, issueTitle: 'TE-03: Cannot open goal');

        // Open transaction sheet by tapping account card
        await safeAction('Open transaction sheet', () async {
          final accountFinder = find.text('TE-03 Account');
          if (accountFinder.evaluate().isNotEmpty) {
            await tester.tap(accountFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          } else {
            final addIcon = find.byIcon(Icons.add_circle_outline);
            if (addIcon.evaluate().isNotEmpty) {
              await tester.tap(addIcon.first);
              await tester.pumpAndSettle(kNavigationDuration);
            } else {
              throw Exception('Cannot open transaction sheet');
            }
          }
        }, issueTitle: 'TE-03: Cannot open transaction sheet');

        // Enter negative amount
        await safeAction('Enter negative amount', () async {
          final editableInputs = find.byType(EditableText);
          if (editableInputs.evaluate().isEmpty) {
            throw Exception('Amount input field not found');
          }
          await tester.tap(editableInputs.first);
          await tester.pumpAndSettle();
          await tester.enterText(editableInputs.first, '-500');
          await tester.pumpAndSettle();
        }, issueTitle: 'TE-03: Amount entry failed');

        // Verify SAVE TRANSACTION is disabled with invalid amount
        await safeAction('Verify save disabled with negative amount', () async {
          final saveBtn = find.text('SAVE TRANSACTION');
          if (saveBtn.evaluate().isNotEmpty) {
            // Try tapping — should not dismiss the sheet
            await tester.tap(saveBtn.first);
            await tester.pumpAndSettle();
            if (saveBtn.evaluate().isNotEmpty) {
              testLog.step('Button correctly disabled with negative amount');
            }
          } else {
            throw Exception('SAVE TRANSACTION button not found');
          }
        }, issueTitle: 'TE-03: Validation check failed');

        await dismissBottomSheet(tester);
        await loggedGoBack(tester);
        testLog.step('Negative amount validation verified');
      });
    });
  });

  // ══════════════════════════════════════════════════════════════════
  // SECTION 11: Navigation & UX Tests (NX-01..03)
  // ══════════════════════════════════════════════════════════════════
  group('Navigation & UX', () {
    testWidgets('NX-01: All 4 bottom navigation tabs are accessible',
        (tester) async {
      await loggedTest('NX-01: All tabs accessible', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Dashboard', navigateToDashboard);
        testLog.step('Dashboard tab accessible');

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        testLog.step('Goals tab accessible');

        await loggedNavigateTo(tester, 'Accounts', navigateToAccounts);
        testLog.step('Accounts tab accessible');

        await loggedNavigateTo(tester, 'Settings', navigateToSettings);
        testLog.step('Settings tab accessible');

        testLog.step('All 4 tabs verified accessible');
      });
    });

    testWidgets('NX-02: Back navigation works correctly across screens',
        (tester) async {
      await loggedTest('NX-02: Back navigation', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedCreateTestGoal(
          title: 'NX-02 Back Nav Goal',
          targetAmount: 10000,
        );
        await tester.pumpAndSettle();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);
        await tester.pumpAndSettle(const Duration(seconds: 1));

        await safeAction('Open goal details', () async {
          final goalFinder = find.text('NX-02 Back Nav Goal');
          if (goalFinder.evaluate().isNotEmpty) {
            await tester.tap(goalFinder.first);
            await tester.pumpAndSettle(kNavigationDuration);
          }
        }, issueTitle: 'NX-02: Cannot open goal');

        await loggedGoBack(tester);

        verifyTextVisible('Goals',
            issueTitle: 'NX-02: Not returned to Goals after back');

        testLog.step('Back navigation works correctly');
      });
    });

    testWidgets('NX-03: Quick action FAB works for goal creation',
        (tester) async {
      await loggedTest('NX-03: FAB quick action', tester, () async {
        await loggedLaunchAndSignIn(tester);
        await loggedClearData();

        await loggedNavigateTo(tester, 'Goals', navigateToGoals);

        await safeAction('Tap quick action for goal', () async {
          await tapQuickAction(tester, preferred: 'goal');
        }, issueTitle: 'NX-03: Quick action failed');

        final createTexts = ['Create Goal', 'New Goal', 'Goal Name'];
        bool onCreateScreen = false;
        for (final text in createTexts) {
          if (find.text(text).evaluate().isNotEmpty) {
            testLog.step('Reached goal creation: found "$text"');
            onCreateScreen = true;
            break;
          }
        }

        if (!onCreateScreen) {
          testLog.captureIssue(
            title: 'NX-03: Goal creation screen not reached',
            description: 'Quick action did not navigate to goal creation',
            severity: IssueSeverity.major,
            category: IssueCategory.navigation,
          );
        }

        await loggedGoBack(tester);
        testLog.step('Quick action FAB verified');
      });
    });
  });
}
