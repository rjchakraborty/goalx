/// GoalX Integration Test - Test Helpers & Utilities
///
/// Common helpers for all integration tests including:
/// - App initialization (guest sign-in bypass)
/// - Navigation helpers
/// - Widget finders
/// - Data creation helpers
/// - Cleanup utilities
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:goal_x/main.dart';
import 'package:goal_x/firebase/firebase_service.dart';
import 'package:goal_x/controllers/account_controller.dart';
import 'package:goal_x/controllers/goal_controller.dart';
import 'package:goal_x/database/DBHelper.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account.dart';
import 'package:goal_x/screens/goals_screen.dart';

/// Standard timeout for waiting for widgets to appear.
const Duration kWaitTimeout = Duration(seconds: 10);

/// Short settle duration after taps.
const Duration kSettleDuration = Duration(milliseconds: 500);

/// Duration to wait for navigation transitions.
const Duration kNavigationDuration = Duration(seconds: 2);

/// Duration to wait for splash screen.
const Duration kSplashDuration = Duration(seconds: 5);

// ──────────────────────────────────────────────────────────────────
// App Initialization
// ──────────────────────────────────────────────────────────────────

/// Initializes the integration test binding.
IntegrationTestWidgetsFlutterBinding initIntegrationTest() {
  return IntegrationTestWidgetsFlutterBinding.ensureInitialized();
}

/// Whether the app has been initialized in the current test session.
bool _appInitialized = false;

/// Initializes app dependencies (GetStorage, Firebase).
/// Only runs once per test session.
Future<void> _initializeAppDependencies() async {
  if (_appInitialized) return;
  await GetStorage.init();
  await FirebaseService.initializeFirebase();
  _appInitialized = true;
}

/// Launches the GoalX app and waits for splash screen to pass.
/// Handles guest sign-in if on auth screen.
Future<void> launchApp(WidgetTester tester) async {
  await _initializeAppDependencies();
  await tester.pumpWidget(const GoalXApp());
  await tester.pumpAndSettle(kSplashDuration);
}

/// Signs in as guest from the auth screen.
/// If already on home screen, does nothing.
Future<void> signInAsGuest(WidgetTester tester) async {
  // Check if we're on auth screen
  final guestButton = find.text('Continue as Guest');
  if (guestButton.evaluate().isNotEmpty) {
    await tester.tap(guestButton);
    await tester.pumpAndSettle(kNavigationDuration);
  }
}

/// Waits until the home screen is visible (any of the 4 tabs).
Future<void> waitForHomeScreen(WidgetTester tester) async {
  // Wait for home screen by checking for bottom nav icons
  await waitForWidget(tester, find.byIcon(Icons.home));
}

/// Full app launch flow: start app → splash → sign in guest → home.
Future<void> launchAppAndSignIn(WidgetTester tester) async {
  await launchApp(tester);
  await signInAsGuest(tester);

  // Give extra time for home screen to fully load
  await tester.pumpAndSettle(const Duration(seconds: 2));
}

// ──────────────────────────────────────────────────────────────────
// Navigation Helpers
// ──────────────────────────────────────────────────────────────────

/// Navigate to a specific tab on the home screen.
/// Tabs: 0=Dashboard, 1=Saathi, 2=Accounts, 3=Settings.
Future<void> navigateToTab(WidgetTester tester, int tabIndex) async {
  const labels = ['Dashboard', 'Saathi', 'Accounts', 'Settings'];
  if (tabIndex < 0 || tabIndex >= labels.length) {
    throw TestFailure('Unknown home tab index: $tabIndex');
  }
  final label = labels[tabIndex];
  final bottomAppBar = find.byType(BottomAppBar);
  final Finder destination;
  if (bottomAppBar.evaluate().isNotEmpty) {
    destination = find.descendant(
      of: bottomAppBar,
      matching: find.text(label),
    );
  } else {
    final rail = find.byType(NavigationRail);
    destination = rail.evaluate().isNotEmpty
        ? find.descendant(of: rail, matching: find.text(label))
        : find.text(label);
  }
  if (destination.evaluate().isEmpty) {
    throw TestFailure('Home navigation destination "$label" is not visible');
  }
  await tester.tap(destination.last);
  await tester.pumpAndSettle(kSettleDuration);
}

/// Navigate to Dashboard tab.
Future<void> navigateToDashboard(WidgetTester tester) async {
  await navigateToTab(tester, 0);
}

/// Open Goals through Dashboard's visible View All action.
Future<void> navigateToGoals(WidgetTester tester) async {
  await navigateToDashboard(tester);
  final viewAll = find.text('View All');
  if (viewAll.evaluate().isEmpty) {
    final storedGoals = await DBHelper.mInstance.getAllGoals();
    throw TestFailure(
      'Dashboard View All is not visible for Goals navigation '
      '(stored=${storedGoals.length}, '
      'controller=${GoalController.to.goals.length}, '
      'dashboard=${GoalController.to.dashboardGoals.length}, '
      'emptyLabel=${find.text('No Goals Yet').evaluate().isNotEmpty})',
    );
  }
  await tester.ensureVisible(viewAll.first);
  await tester.pumpAndSettle(kSettleDuration);
  await tester.tap(viewAll.first);
  await tester.pumpAndSettle(kSettleDuration);
  expect(find.byType(GoalsScreen), findsOneWidget);
}

/// Navigate to Accounts tab.
Future<void> navigateToAccounts(WidgetTester tester) async {
  await navigateToTab(tester, 2);
}

/// Navigate to Settings tab.
Future<void> navigateToSettings(WidgetTester tester) async {
  await navigateToTab(tester, 3);
}

/// Tap the quick action button ("New Goal" / "Goal" / "New Account" / "Account") on home screen.
/// Handles both full and compact mode labels.
Future<void> tapQuickAction(
  WidgetTester tester, {
  String preferred = 'any',
}) async {
  final accountFinders = <Finder>[
    find.text('New Account'),
    find.text('Account'),
    find.text('Create Account'),
  ];
  final goalFinders = <Finder>[
    find.text('New Goal'),
    find.text('Goal'),
    find.text('Create Goal'),
  ];

  final findersInOrder = <Finder>[
    if (preferred == 'account') ...accountFinders,
    if (preferred == 'goal') ...goalFinders,
    if (preferred == 'any') ...accountFinders,
    if (preferred == 'any') ...goalFinders,
  ];

  bool tapped = false;

  for (final finder in findersInOrder) {
    if (finder.evaluate().isNotEmpty) {
      await tester.tap(finder.first);
      tapped = true;
      break;
    }
  }

  if (!tapped) {
    final fabIcon = find.byIcon(Icons.add);
    if (fabIcon.evaluate().isNotEmpty) {
      await tester.tap(fabIcon.first);
      tapped = true;
    } else {
      final fab = find.byType(FloatingActionButton);
      if (fab.evaluate().isNotEmpty) {
        await tester.tap(fab.first);
        tapped = true;
      }
    }
  }

  if (!tapped) {
    throw FlutterError(
        'Could not find quick action button (New Goal/Account, FAB, or create button)');
  }

  // Wait longer for form/screen to fully load after FAB tap
  await tester.pumpAndSettle(kNavigationDuration);
}

/// Go back using the back button in the app bar.
Future<void> goBack(WidgetTester tester) async {
  final backButton = find.byIcon(Icons.arrow_back_ios_new_rounded);
  if (backButton.evaluate().isNotEmpty) {
    await tester.tap(backButton.first);
    await tester.pumpAndSettle(kSettleDuration);
    return;
  }

  final backIcon = find.byIcon(Icons.arrow_back);
  if (backIcon.evaluate().isNotEmpty) {
    await tester.tap(backIcon.first);
    await tester.pumpAndSettle(kSettleDuration);
    return;
  }

  // Fallback: use navigator back
  if (Get.key.currentState?.canPop() ?? false) {
    Get.back();
    await tester.pumpAndSettle(kSettleDuration);
  }
}

// ──────────────────────────────────────────────────────────────────
// Widget Finders & Interactions
// ──────────────────────────────────────────────────────────────────

/// Wait for a widget to appear with a timeout.
Future<bool> waitForWidget(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = kWaitTimeout,
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return true;
  }
  return false;
}

/// Wait for a screen to appear by checking for its title text.
/// Throws an exception if the screen doesn't appear within the timeout.
Future<void> waitForScreen(
  WidgetTester tester,
  String screenTitle, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final appeared = await waitForWidget(
    tester,
    find.text(screenTitle),
    timeout: timeout,
  );

  if (!appeared) {
    throw FlutterError(
      'Screen with title "$screenTitle" did not appear within ${timeout.inSeconds} seconds. '
      'Navigation may have failed.',
    );
  }
}

/// Enter text into a text field found by label.
/// Handles two cases:
/// 1. Label as part of InputDecoration (labelText property)
/// 2. Label as a separate Text widget above the field
Future<void> enterTextByLabel(
  WidgetTester tester,
  String labelText,
  String text,
) async {
  Finder? targetField;

  Finder? resolveField() {
    // Strategy 1: TextFormField with InputDecoration.labelText
    final textFormField = findTextFormFieldByLabel(labelText);
    if (textFormField.evaluate().isNotEmpty) {
      return textFormField;
    }

    // Strategy 2: TextField with InputDecoration.labelText
    final textField = findTextFieldByLabel(labelText);
    if (textField.evaluate().isNotEmpty) {
      return textField;
    }

    // Strategy 3: Positional matching — find a Text widget with the label
    // and locate the nearest TextFormField/TextField below it.
    // Handles: Text('Amount') → SizedBox → TextFormField(hintText: '0.00')
    try {
      final labelFinder = find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.data != null &&
            widget.data!.contains(labelText),
      );

      if (labelFinder.evaluate().isNotEmpty) {
        for (final labelElement in labelFinder.evaluate()) {
          final labelBox = labelElement.renderObject as RenderBox?;
          if (labelBox == null || !labelBox.hasSize) continue;
          final labelPos = labelBox.localToGlobal(Offset.zero);

          Finder? bestMatch;
          double bestDistance = double.infinity;

          // Check TextFormField widgets below the label
          for (final fieldElement in find.byType(TextFormField).evaluate()) {
            final fieldBox = fieldElement.renderObject as RenderBox?;
            if (fieldBox == null || !fieldBox.hasSize) continue;
            final fieldPos = fieldBox.localToGlobal(Offset.zero);

            final vDist = fieldPos.dy - labelPos.dy;
            final hDist = (fieldPos.dx - labelPos.dx).abs();

            if (vDist > 0 &&
                vDist < 100 &&
                hDist < 50 &&
                vDist < bestDistance) {
              bestDistance = vDist;
              bestMatch = find.byWidget(fieldElement.widget);
            }
          }

          if (bestMatch != null && bestMatch.evaluate().isNotEmpty) {
            return bestMatch;
          }

          // Also check TextField widgets
          for (final fieldElement in find.byType(TextField).evaluate()) {
            final fieldBox = fieldElement.renderObject as RenderBox?;
            if (fieldBox == null || !fieldBox.hasSize) continue;
            final fieldPos = fieldBox.localToGlobal(Offset.zero);

            final vDist = fieldPos.dy - labelPos.dy;
            final hDist = (fieldPos.dx - labelPos.dx).abs();

            if (vDist > 0 &&
                vDist < 100 &&
                hDist < 50 &&
                vDist < bestDistance) {
              bestDistance = vDist;
              bestMatch = find.byWidget(fieldElement.widget);
            }
          }

          if (bestMatch != null && bestMatch.evaluate().isNotEmpty) {
            return bestMatch;
          }
        }
      }
    } catch (e) {
      debugPrint('Strategy 3 (positional) failed: $e');
    }

    return null;
  }

  final end = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(end)) {
    targetField = resolveField();
    if (targetField != null && targetField.evaluate().isNotEmpty) {
      break;
    }
    await tester.pump(const Duration(milliseconds: 120));
  }

  if (targetField == null || targetField.evaluate().isEmpty) {
    throw Exception(
        'Could not find TextField or TextFormField with label "$labelText"');
  }

  final editableText = find.descendant(
    of: targetField,
    matching: find.byType(EditableText),
  );

  // Tap the field to focus it
  await tester.ensureVisible(targetField.first);
  await tester.tap(targetField.first);
  await tester.pumpAndSettle();

  // Enter text on the EditableText when available.
  if (editableText.evaluate().isNotEmpty) {
    await tester.enterText(editableText.first, text);
  } else {
    await tester.enterText(targetField.first, text);
  }
  await tester.pumpAndSettle(kSettleDuration);
}

/// Enter text into a text field found by hint text.
Future<void> enterTextByHint(
  WidgetTester tester,
  String hintText,
  String text,
) async {
  // Find by hint text in the widget tree
  Finder? targetField;

  // Wait up to 3 seconds for the field to appear
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));

    final allEditableTexts = find.byType(EditableText);

    for (final element in allEditableTexts.evaluate()) {
      // Check TextFormField first
      final scaffold = find.ancestor(
        of: find.byWidget(element.widget),
        matching: find.byType(TextFormField),
      );

      if (scaffold.evaluate().isNotEmpty) {
        final hintFinder = find.descendant(
          of: scaffold,
          matching: find.text(hintText),
        );

        if (hintFinder.evaluate().isNotEmpty) {
          targetField = scaffold;
          break;
        }
      }
    }

    if (targetField != null) break;

    // Fallback: try TextField
    if (targetField == null) {
      for (final element in allEditableTexts.evaluate()) {
        final scaffold = find.ancestor(
          of: find.byWidget(element.widget),
          matching: find.byType(TextField),
        );

        if (scaffold.evaluate().isNotEmpty) {
          final hintFinder = find.descendant(
            of: scaffold,
            matching: find.text(hintText),
          );

          if (hintFinder.evaluate().isNotEmpty) {
            targetField = scaffold;
            break;
          }
        }
      }
    }

    if (targetField != null) break;
  }

  if (targetField == null) {
    throw Exception(
        'Could not find TextField or TextFormField with hint "$hintText"');
  }

  // Find the EditableText widget inside the field for precise interaction
  final editableText = find.descendant(
    of: targetField,
    matching: find.byType(EditableText),
  );

  if (editableText.evaluate().isEmpty) {
    throw Exception(
        'Found field with hint "$hintText" but no EditableText inside it');
  }

  // Tap the field to focus it
  await tester.tap(targetField.first);
  await tester.pumpAndSettle();

  // Enter text using the EditableText finder
  await tester.enterText(editableText.first, text);
  await tester.pumpAndSettle(kSettleDuration);
}

/// Find a TextFormField by its labelText by searching for the label text in the widget tree.
Finder findTextFormFieldByLabel(String labelText) {
  return find.byWidgetPredicate((widget) {
    if (widget is! TextFormField) return false;
    try {
      final dynamic textFormField = widget;
      final InputDecoration? decoration =
          textFormField.decoration as InputDecoration?;
      if (decoration?.labelText == labelText) return true;
      final labelWidget = decoration?.label;
      if (labelWidget is Text && labelWidget.data == labelText) return true;
    } catch (_) {}
    return false;
  });
}

/// Find a TextField by its labelText by searching for the label text in the widget tree.
Finder findTextFieldByLabel(String labelText) {
  return find.byWidgetPredicate((widget) {
    if (widget is! TextField) return false;
    final decoration = widget.decoration;
    if (decoration?.labelText == labelText) return true;
    final labelWidget = decoration?.label;
    if (labelWidget is Text && labelWidget.data == labelText) return true;
    return false;
  });
}

/// Tap a button by its text label.
/// Automatically scrolls to make the button visible if needed.
/// Handles compact mode aliases (e.g., "New Goal" → "Goal", "New Account" → "Account").
Future<void> tapButton(WidgetTester tester, String label) async {
  Finder button = find.text(label);

  // Handle compact mode aliases for quick action buttons
  if (label == 'New Goal' && button.evaluate().isEmpty) {
    button = find.text('Goal'); // Try compact mode label
  } else if (label == 'New Account' && button.evaluate().isEmpty) {
    button = find.text('Account'); // Try compact mode label
  }

  // If button not visible, try scrolling to find it
  if (button.evaluate().isEmpty) {
    await scrollUntilVisible(tester, button);
  }

  // If still not found after scrolling, throw error with helpful message
  if (button.evaluate().isEmpty) {
    final compactHint = (label == 'New Goal' || label == 'New Account')
        ? ' (also tried compact mode label)'
        : '';
    throw FlutterError(
        'Button with text "$label" not found after scrolling$compactHint');
  }

  await tester.ensureVisible(button.first);
  await tester.tap(button.first);
  await tester.pumpAndSettle(kSettleDuration);
}

/// Tap a widget found by a finder.
Future<void> tapFinder(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    throw FlutterError('Widget not found for tapFinder');
  }
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await tester.pumpAndSettle(kSettleDuration);
}

/// Scroll down to make a widget visible.
Future<void> scrollToWidget(
  WidgetTester tester,
  Finder finder, {
  Finder? scrollable,
  double delta = -300,
}) async {
  scrollable ??= find.byType(SingleChildScrollView).first;

  int attempts = 0;
  while (finder.evaluate().isEmpty && attempts < 10) {
    await tester.drag(scrollable, Offset(0, delta));
    await tester.pumpAndSettle();
    attempts++;
  }
}

/// Scroll a scrollable widget down.
Future<void> scrollDown(WidgetTester tester, {double delta = -300}) async {
  final scrollable = find.byType(Scrollable);
  if (scrollable.evaluate().isNotEmpty) {
    await tester.drag(scrollable.first, Offset(0, delta));
    await tester.pumpAndSettle();
  }
}

/// Scroll down until a specific widget becomes visible, or max attempts reached.
Future<void> scrollUntilVisible(
  WidgetTester tester,
  Finder finder, {
  int maxScrolls = 10,
  double delta = -300,
}) async {
  int attempts = 0;
  while (finder.evaluate().isEmpty && attempts < maxScrolls) {
    await scrollDown(tester, delta: delta);
    attempts++;
  }
}

/// Dismiss any bottom sheet currently visible.
Future<void> dismissBottomSheet(WidgetTester tester) async {
  // Tap outside the bottom sheet
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle(kSettleDuration);
}

/// Dismiss any snackbar currently visible.
Future<void> dismissSnackbar(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

/// Select an item from a DropdownButtonFormField by tapping it and
/// then selecting the desired value.
Future<void> selectDropdownItem(
  WidgetTester tester,
  String dropdownLabel,
  String itemText,
) async {
  // Tap the dropdown to open it
  final dropdown = find.widgetWithText(DropdownButtonFormField, dropdownLabel);
  if (dropdown.evaluate().isNotEmpty) {
    await tester.tap(dropdown);
    await tester.pumpAndSettle(kSettleDuration);

    // Select the item
    final item = find.text(itemText).last;
    await tester.tap(item);
    await tester.pumpAndSettle(kSettleDuration);
  }
}

/// Select a ChoiceChip by its label text.
Future<void> selectChoiceChip(WidgetTester tester, String label) async {
  final chip = find.widgetWithText(ChoiceChip, label);
  if (chip.evaluate().isNotEmpty) {
    await tester.tap(chip);
    await tester.pumpAndSettle(kSettleDuration);
  }
}

// ──────────────────────────────────────────────────────────────────
// Verification Helpers
// ──────────────────────────────────────────────────────────────────

/// Verify a widget with given text exists on screen.
void expectTextVisible(String text) {
  expect(find.text(text), findsWidgets);
}

/// Verify a widget with given text does NOT exist on screen.
void expectTextNotVisible(String text) {
  expect(find.text(text), findsNothing);
}

/// Verify a widget type exists on screen.
void expectWidgetVisible<T extends Widget>() {
  expect(find.byType(T), findsWidgets);
}

/// Verify the app is on a specific screen by checking for its title.
void expectOnScreen(String screenTitle) {
  expect(find.text(screenTitle), findsOneWidget);
}

// ──────────────────────────────────────────────────────────────────
// Data Helpers (via controllers)
// ──────────────────────────────────────────────────────────────────

/// Create a test goal directly via controller.
/// Returns the created goal.
Future<SavingsGoal> createTestGoal({
  String title = 'Test Goal',
  double targetAmount = 10000,
  GoalType type = GoalType.purchase,
  Priority priority = Priority.medium,
  int daysFromNow = 365,
}) async {
  final goal = SavingsGoal(
    title: title,
    type: type.name,
    targetAmount: targetAmount,
    targetDate: DateTime.now().add(Duration(days: daysFromNow)),
    priority: priority.name,
  );
  // Bypass GoalController.addGoal() which schedules notifications via
  // NotificationService. The notification plugin can hang in the integration
  // test environment, so persist directly and refresh both controller lists.
  await DBHelper.mInstance.putGoal(goal);
  final storedGoals = await GoalController.to.fetchGoals();
  if (!storedGoals.any((stored) => stored.uuid == goal.uuid)) {
    throw TestFailure('Created goal was not found in local storage');
  }
  return goal;
}

/// Create a test account directly via controller.
/// Returns the created account.
Future<Account> createTestAccount({
  String name = 'Test Savings Account',
  AccountType accountType = AccountType.bankSavings,
  double currentBalance = 5000,
  double? interestRate = 5.0,
}) async {
  final account = Account(
    name: name,
    accountType: accountType.toString().split('.').last,
    currentBalance: currentBalance,
    interestRate: interestRate,
  );
  await AccountController.to.addAccount(account);
  return account;
}

/// Clear all test data.
Future<void> clearAllTestData() async {
  try {
    // Always clear persistent store first so stale test data cannot leak
    // across runs (even when controllers are not yet registered).
    await DBHelper.mInstance.clearAllData();

    // Only clear data if controllers are registered (app has been launched)
    if (Get.isRegistered<GoalController>()) {
      final goalController = GoalController.to;
      await goalController.fetchGoals();
    }

    if (Get.isRegistered<AccountController>()) {
      final accountController = AccountController.to;
      await accountController.fetchAccounts();
    }
  } catch (e) {
    debugPrint('Error clearing test data: $e');
  }
}
