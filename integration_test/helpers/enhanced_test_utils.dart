/// GoalX Integration Test — Enhanced Test Utilities
///
/// Higher-level test utilities that integrate with the TestLogger
/// for comprehensive step tracking, soft assertions, and issue capture.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goal_x/models/savings_goal.dart';
import 'package:goal_x/models/account.dart';

import 'test_helpers.dart';
import 'test_logger.dart';

// ──────────────────────────────────────────────────────────────────
// Logged Test Actions (wraps helpers with logging)
// ──────────────────────────────────────────────────────────────────

/// Launch app and sign in, logging each step.
Future<void> loggedLaunchAndSignIn(WidgetTester tester) async {
  testLog.step('Launching GoalX app');
  await launchApp(tester);
  testLog.step('App launched, splash screen passed');

  await signInAsGuest(tester);
  testLog.step('Signed in as guest');

  await tester.pumpAndSettle(const Duration(seconds: 2));
  testLog.step('Home screen loaded');
}

/// Navigate to a tab with logging.
Future<void> loggedNavigateTo(
  WidgetTester tester,
  String tabName,
  Future<void> Function(WidgetTester) navigator,
) async {
  await navigator(tester);
  testLog.step('Navigated to $tabName tab');
}

/// Enter text with logging.
Future<void> loggedEnterText(
  WidgetTester tester,
  String label,
  String text,
) async {
  await enterTextByLabel(tester, label, text);
  testLog.step('Entered "$text" in "$label" field');
}

/// Enter text by hint with logging.
Future<void> loggedEnterTextByHint(
  WidgetTester tester,
  String hint,
  String text,
) async {
  await enterTextByHint(tester, hint, text);
  testLog.step('Entered "$text" in field with hint "$hint"');
}

/// Tap a button with logging.
Future<void> loggedTapButton(WidgetTester tester, String label) async {
  await tapButton(tester, label);
  testLog.step('Tapped "$label" button');
}

/// Tap a finder with logging.
Future<void> loggedTapFinder(
  WidgetTester tester,
  Finder finder,
  String description,
) async {
  await tapFinder(tester, finder);
  testLog.step('Tapped: $description');
}

/// Select dropdown item with logging.
Future<void> loggedSelectDropdown(
  WidgetTester tester,
  String dropdownLabel,
  String item,
) async {
  await selectDropdownItem(tester, dropdownLabel, item);
  testLog.step('Selected "$item" from "$dropdownLabel" dropdown');
}

/// Select choice chip with logging.
Future<void> loggedSelectChip(WidgetTester tester, String label) async {
  await selectChoiceChip(tester, label);
  testLog.step('Selected "$label" chip');
}

/// Go back with logging.
Future<void> loggedGoBack(WidgetTester tester) async {
  await goBack(tester);
  testLog.step('Navigated back');
}

/// Scroll down with logging.
Future<void> loggedScrollDown(WidgetTester tester) async {
  await scrollDown(tester);
  testLog.step('Scrolled down');
}

// ──────────────────────────────────────────────────────────────────
// Soft Verification Helpers
// ──────────────────────────────────────────────────────────────────

/// Verify text is visible (soft check; logs but doesn't crash).
bool verifyTextVisible(String text, {String? issueTitle}) {
  return testLog.softExpectVisible(
    find.text(text),
    description: 'Text visible: "$text"',
    issueTitle: issueTitle,
  );
}

/// Verify text is NOT visible (soft check).
bool verifyTextNotVisible(String text, {String? issueTitle}) {
  final found = find.text(text).evaluate().isNotEmpty;
  if (!found) {
    testLog.step('Text not visible (as expected): "$text"');
    return true;
  } else {
    testLog.stepFailed('Text should not be visible: "$text"');
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Text "$text" should not be visible but was found',
        severity: IssueSeverity.minor,
        category: IssueCategory.uiRendering,
        expectedBehavior: 'Text not visible',
        actualBehavior: 'Text is visible',
      );
    }
    return false;
  }
}

/// Verify a widget type exists on screen (soft check).
bool verifyWidgetVisible<T extends Widget>({String? issueTitle}) {
  final typeName = T.toString();
  return testLog.softExpectVisible(
    find.byType(T),
    description: 'Widget visible: $typeName',
    issueTitle: issueTitle,
  );
}

/// Verify the count of widgets matching a finder.
bool verifyWidgetCount(
  Finder finder,
  int expectedCount,
  String description, {
  String? issueTitle,
}) {
  final actual = finder.evaluate().length;
  if (actual == expectedCount) {
    testLog.step('$description — found $actual (expected $expectedCount)');
    return true;
  } else {
    testLog.stepFailed(
      '$description — found $actual (expected $expectedCount)',
    );
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Expected $expectedCount widgets but found $actual: $description',
        severity: IssueSeverity.minor,
        category: IssueCategory.uiRendering,
        expectedBehavior: '$expectedCount widgets',
        actualBehavior: '$actual widgets',
      );
    }
    return false;
  }
}

/// Verify a snackbar appears with expected text.
Future<bool> verifySnackbar(
  WidgetTester tester,
  String expectedText, {
  String? issueTitle,
  Duration waitDuration = const Duration(seconds: 2),
}) async {
  await tester.pump(waitDuration);
  final found = find.text(expectedText).evaluate().isNotEmpty;
  if (found) {
    testLog.step('Snackbar visible: "$expectedText"');
    // Dismiss the snackbar
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    return true;
  } else {
    testLog.stepFailed('Snackbar not found: "$expectedText"');
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Expected snackbar "$expectedText" not shown',
        severity: IssueSeverity.minor,
        category: IssueCategory.validation,
        expectedBehavior: 'Snackbar with "$expectedText"',
        actualBehavior: 'No snackbar appeared',
      );
    }
    return false;
  }
}

/// Verify validation error appears on form field.
Future<bool> verifyValidationError(
  WidgetTester tester,
  String errorText, {
  String? issueTitle,
}) async {
  await tester.pumpAndSettle();
  final found = find.text(errorText).evaluate().isNotEmpty;
  if (found) {
    testLog.step('Validation error shown: "$errorText"');
    return true;
  } else {
    testLog.stepFailed('Validation error missing: "$errorText"');
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Expected validation error "$errorText" not displayed',
        severity: IssueSeverity.major,
        category: IssueCategory.validation,
        expectedBehavior: 'Error message "$errorText"',
        actualBehavior: 'No error message shown',
      );
    }
    return false;
  }
}

// ──────────────────────────────────────────────────────────────────
// Safe Action Helpers (try-catch wrapped)
// ──────────────────────────────────────────────────────────────────

/// Try to perform an action safely; logs failures without crashing.
Future<bool> safeAction(
  String description,
  Future<void> Function() action, {
  String? issueTitle,
  IssueSeverity severity = IssueSeverity.minor,
  IssueCategory category = IssueCategory.uiRendering,
}) async {
  try {
    await action();
    testLog.step(description);
    return true;
  } catch (e) {
    testLog.stepFailed(description, detail: e.toString());
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Action failed: $description\n$e',
        severity: severity,
        category: category,
      );
    }
    return false;
  }
}

/// Try to tap a widget; logs result either way.
Future<bool> safeTap(
  WidgetTester tester,
  Finder finder,
  String description, {
  String? issueTitle,
}) async {
  if (finder.evaluate().isEmpty) {
    testLog.stepFailed('Cannot tap: $description (widget not found)');
    if (issueTitle != null) {
      testLog.captureIssue(
        title: issueTitle,
        description: 'Widget not found for tap: $description',
        severity: IssueSeverity.major,
        category: IssueCategory.uiRendering,
      );
    }
    return false;
  }
  try {
    await tester.ensureVisible(finder.first);
    await tester.tap(finder.first);
    await tester.pumpAndSettle(kSettleDuration);
    testLog.step('Tapped: $description');
    return true;
  } catch (e) {
    testLog.stepFailed('Tap failed: $description', detail: e.toString());
    return false;
  }
}

// ──────────────────────────────────────────────────────────────────
// Data Helpers with Logging
// ──────────────────────────────────────────────────────────────────

/// Create a test goal via controller and log it.
Future<SavingsGoal> loggedCreateTestGoal({
  String title = 'Test Goal',
  double targetAmount = 10000,
  GoalType type = GoalType.purchase,
  Priority priority = Priority.medium,
  int daysFromNow = 365,
}) async {
  final goal = await createTestGoal(
    title: title,
    targetAmount: targetAmount,
    type: type,
    priority: priority,
    daysFromNow: daysFromNow,
  );
  testLog.step('Created test goal: "$title" (₹$targetAmount, ${type.name})');
  return goal;
}

/// Create a test account via controller and log it.
Future<Account> loggedCreateTestAccount({
  String name = 'Test Savings Account',
  AccountType accountType = AccountType.bankSavings,
  double currentBalance = 5000,
  double? interestRate = 5.0,
}) async {
  final account = await createTestAccount(
    name: name,
    accountType: accountType,
    currentBalance: currentBalance,
    interestRate: interestRate,
  );
  testLog.step('Created test account: "$name" (${accountType.name}, bal: $currentBalance)');
  return account;
}

/// Clear all test data with logging.
Future<void> loggedClearData() async {
  await clearAllTestData();
  testLog.step('Cleared all test data');
}

// ──────────────────────────────────────────────────────────────────
// Test Wrapper (run test with full logging lifecycle)
// ──────────────────────────────────────────────────────────────────

/// Wrap a testWidgets body with automatic logging start/end.
/// Usage:
/// ```dart
/// testWidgets('My test', (tester) async {
///   await loggedTest('My test', tester, () async {
///     // ... test body ...
///   });
/// });
/// ```
Future<void> loggedTest(
  String testName,
  WidgetTester tester,
  Future<void> Function() body,
) async {
  testLog.startTest(testName);
  try {
    await body();
    testLog.endTest(passed: true);
  } catch (e, stackTrace) {
    testLog.endTest(passed: false, failureReason: e.toString());
    testLog.captureIssue(
      title: 'Test crash: $testName',
      description: '$e\n$stackTrace',
      severity: IssueSeverity.critical,
      category: IssueCategory.crash,
    );
    rethrow;
  }
}
