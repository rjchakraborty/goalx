/// GoalX Integration Test — Test Logger & Issue Tracker
///
/// Comprehensive logging, screenshot capture, and issue tracking
/// infrastructure for real-world E2E integration testing.
///
/// Features:
/// - Step-by-step test logging with timestamps
/// - Screenshot capture on failures
/// - Issue/bug tracking with severity levels
/// - Structured JSON report generation
/// - Automated task creation from captured issues
library;

import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// ──────────────────────────────────────────────────────────────────
// Enums
// ──────────────────────────────────────────────────────────────────

/// Severity level for captured issues.
enum IssueSeverity { critical, major, minor, cosmetic }

/// Category of the issue.
enum IssueCategory {
  crash,
  validation,
  navigation,
  uiRendering,
  dataIntegrity,
  performance,
  accessibility,
  stateManagement,
  edgeCase,
}

/// Status of a logged test step.
enum StepStatus { passed, failed, skipped, warning }

// ──────────────────────────────────────────────────────────────────
// Data Models
// ──────────────────────────────────────────────────────────────────

/// A single step within a test case.
class TestStep {
  final String description;
  final StepStatus status;
  final String? detail;
  final DateTime timestamp;
  final Duration? duration;

  TestStep({
    required this.description,
    required this.status,
    this.detail,
    Duration? duration,
  })  : timestamp = DateTime.now(),
        this.duration = duration;

  Map<String, dynamic> toJson() => {
        'description': description,
        'status': status.name,
        'detail': detail,
        'timestamp': timestamp.toIso8601String(),
        'durationMs': duration?.inMilliseconds,
      };
}

/// A captured issue / bug found during testing.
class TestIssue {
  final String title;
  final String description;
  final IssueSeverity severity;
  final IssueCategory category;
  final String testName;
  final String? expectedBehavior;
  final String? actualBehavior;
  final String? stepsToReproduce;
  final String? screenshotPath;
  final DateTime timestamp;

  TestIssue({
    required this.title,
    required this.description,
    required this.severity,
    required this.category,
    required this.testName,
    this.expectedBehavior,
    this.actualBehavior,
    this.stepsToReproduce,
    this.screenshotPath,
  }) : timestamp = DateTime.now();

  Map<String, dynamic> toJson() => {
        'title': title,
        'description': description,
        'severity': severity.name,
        'category': category.name,
        'testName': testName,
        'expectedBehavior': expectedBehavior,
        'actualBehavior': actualBehavior,
        'stepsToReproduce': stepsToReproduce,
        'screenshotPath': screenshotPath,
        'timestamp': timestamp.toIso8601String(),
      };
}

/// Result summary for a single test case.
class TestCaseResult {
  final String name;
  final String suite;
  final List<TestStep> steps;
  final List<TestIssue> issues;
  final bool passed;
  final Duration duration;
  final String? failureReason;

  TestCaseResult({
    required this.name,
    required this.suite,
    required this.steps,
    required this.issues,
    required this.passed,
    required this.duration,
    this.failureReason,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'suite': suite,
        'passed': passed,
        'durationMs': duration.inMilliseconds,
        'failureReason': failureReason,
        'stepsCount': steps.length,
        'issuesCount': issues.length,
        'steps': steps.map((s) => s.toJson()).toList(),
        'issues': issues.map((i) => i.toJson()).toList(),
      };
}

// ──────────────────────────────────────────────────────────────────
// TestLogger — Core Logging Engine
// ──────────────────────────────────────────────────────────────────

/// Singleton test logger that records steps, captures issues,
/// and generates reports across all test suites.
class TestLogger {
  TestLogger._();
  static final TestLogger instance = TestLogger._();

  /// All test results across all suites.
  final List<TestCaseResult> _results = [];

  /// All captured issues across all tests.
  final List<TestIssue> _allIssues = [];

  // Current test context
  String _currentSuite = '';
  String _currentTest = '';
  List<TestStep> _currentSteps = [];
  List<TestIssue> _currentIssues = [];
  DateTime? _testStartTime;

  /// The integration test binding (for screenshots).
  IntegrationTestWidgetsFlutterBinding? _binding;

  /// Set the binding for screenshot capture.
  void setBinding(IntegrationTestWidgetsFlutterBinding binding) {
    _binding = binding;
  }

  /// Begin a new test suite.
  void startSuite(String suiteName) {
    _currentSuite = suiteName;
    _log('╔══════════════════════════════════════════════════════════');
    _log('║ SUITE: $suiteName');
    _log('╚══════════════════════════════════════════════════════════');
  }

  /// Begin a new test case within the current suite.
  void startTest(String testName) {
    _currentTest = testName;
    _currentSteps = [];
    _currentIssues = [];
    _testStartTime = DateTime.now();
    _log('┌──────────────────────────────────────────────────────────');
    _log('│ TEST: $testName');
    _log('├──────────────────────────────────────────────────────────');
  }

  /// Log a step that passed.
  void step(String description, {String? detail}) {
    final step = TestStep(
      description: description,
      status: StepStatus.passed,
      detail: detail,
    );
    _currentSteps.add(step);
    _log('│  ✅ $description${detail != null ? ' → $detail' : ''}');
  }

  /// Log a step that failed.
  void stepFailed(String description, {String? detail}) {
    final step = TestStep(
      description: description,
      status: StepStatus.failed,
      detail: detail,
    );
    _currentSteps.add(step);
    _log('│  ❌ FAIL: $description${detail != null ? ' → $detail' : ''}');
  }

  /// Log a warning step (non-blocking but suspicious).
  void stepWarning(String description, {String? detail}) {
    final step = TestStep(
      description: description,
      status: StepStatus.warning,
      detail: detail,
    );
    _currentSteps.add(step);
    _log('│  ⚠️  WARN: $description${detail != null ? ' → $detail' : ''}');
  }

  /// Log a skipped step.
  void stepSkipped(String description, {String? reason}) {
    final step = TestStep(
      description: description,
      status: StepStatus.skipped,
      detail: reason,
    );
    _currentSteps.add(step);
    _log('│  ⏭️  SKIP: $description${reason != null ? ' ($reason)' : ''}');
  }

  /// Log informational context (not a step).
  void info(String message) {
    _log('│  ℹ️  $message');
  }

  /// Capture an issue / bug during a test.
  void captureIssue({
    required String title,
    required String description,
    required IssueSeverity severity,
    required IssueCategory category,
    String? expectedBehavior,
    String? actualBehavior,
    String? stepsToReproduce,
  }) {
    final issue = TestIssue(
      title: title,
      description: description,
      severity: severity,
      category: category,
      testName: '$_currentSuite > $_currentTest',
      expectedBehavior: expectedBehavior,
      actualBehavior: actualBehavior,
      stepsToReproduce: stepsToReproduce,
    );
    _currentIssues.add(issue);
    _allIssues.add(issue);
    _log('│  🐛 ISSUE [${severity.name.toUpperCase()}]: $title');
    _log('│     → $description');
  }

  /// End the current test case and record its result.
  void endTest({bool passed = true, String? failureReason}) {
    final duration = _testStartTime != null ? DateTime.now().difference(_testStartTime!) : Duration.zero;

    final result = TestCaseResult(
      name: _currentTest,
      suite: _currentSuite,
      steps: List.from(_currentSteps),
      issues: List.from(_currentIssues),
      passed: passed,
      duration: duration,
      failureReason: failureReason,
    );
    _results.add(result);

    final statusIcon = passed ? '✅' : '❌';
    _log('│  ─────────────────────────────────');
    _log('│  $statusIcon Result: ${passed ? 'PASSED' : 'FAILED'} (${duration.inMilliseconds}ms)');
    if (failureReason != null) {
      _log('│  Reason: $failureReason');
    }
    if (_currentIssues.isNotEmpty) {
      _log('│  Issues found: ${_currentIssues.length}');
    }
    _log('└──────────────────────────────────────────────────────────');
  }

  /// Perform a soft assertion that logs but doesn't throw.
  /// Returns true if the check passed.
  bool softExpect(
    dynamic actual,
    Matcher matcher, {
    required String description,
    String? issueTitle,
    IssueSeverity severity = IssueSeverity.minor,
    IssueCategory category = IssueCategory.uiRendering,
  }) {
    try {
      expect(actual, matcher);
      step(description);
      return true;
    } catch (e) {
      stepFailed(description, detail: e.toString());
      if (issueTitle != null) {
        captureIssue(
          title: issueTitle,
          description: e.toString(),
          severity: severity,
          category: category,
          expectedBehavior: 'Matcher: $matcher',
          actualBehavior: 'Actual: $actual',
        );
      }
      return false;
    }
  }

  /// Check if a widget is visible (soft check).
  bool softExpectVisible(
    Finder finder, {
    required String description,
    String? issueTitle,
    IssueSeverity severity = IssueSeverity.minor,
  }) {
    final found = finder.evaluate().isNotEmpty;
    if (found) {
      step(description);
    } else {
      stepFailed(description, detail: 'Widget not found');
      if (issueTitle != null) {
        captureIssue(
          title: issueTitle,
          description: 'Expected widget not visible: $description',
          severity: severity,
          category: IssueCategory.uiRendering,
          expectedBehavior: 'Widget should be visible',
          actualBehavior: 'Widget not found on screen',
        );
      }
    }
    return found;
  }

  /// Take a screenshot (for Firebase Test Lab or local debugging).
  Future<void> takeScreenshot(String name) async {
    try {
      if (_binding != null) {
        await _binding!.takeScreenshot(name);
        step('Screenshot captured: $name');
      }
    } catch (e) {
      stepWarning('Screenshot failed: $name', detail: e.toString());
    }
  }

  // ──────────────────────────────────────────────────────────────────
  // Reporting
  // ──────────────────────────────────────────────────────────────────

  /// Get all results.
  List<TestCaseResult> get results => List.unmodifiable(_results);

  /// Get all issues.
  List<TestIssue> get allIssues => List.unmodifiable(_allIssues);

  /// Get summary statistics.
  Map<String, dynamic> getSummary() {
    final total = _results.length;
    final passed = _results.where((r) => r.passed).length;
    final failed = total - passed;
    final totalDuration = _results.fold<int>(
      0,
      (sum, r) => sum + r.duration.inMilliseconds,
    );

    final issuesBySeverity = <String, int>{};
    for (final issue in _allIssues) {
      issuesBySeverity[issue.severity.name] = (issuesBySeverity[issue.severity.name] ?? 0) + 1;
    }

    return {
      'totalTests': total,
      'passed': passed,
      'failed': failed,
      'passRate': total > 0 ? '${(passed / total * 100).toStringAsFixed(1)}%' : 'N/A',
      'totalDurationMs': totalDuration,
      'totalIssues': _allIssues.length,
      'issuesBySeverity': issuesBySeverity,
      'suites': _results.map((r) => r.suite).toSet().toList(),
    };
  }

  /// Print final summary to console.
  void printSummary() {
    final summary = getSummary();
    _log('');
    _log('╔══════════════════════════════════════════════════════════');
    _log('║           TEST EXECUTION SUMMARY');
    _log('╠══════════════════════════════════════════════════════════');
    _log('║  Total Tests:     ${summary['totalTests']}');
    _log('║  Passed:          ${summary['passed']}');
    _log('║  Failed:          ${summary['failed']}');
    _log('║  Pass Rate:       ${summary['passRate']}');
    _log('║  Duration:        ${summary['totalDurationMs']}ms');
    _log('║  Issues Found:    ${summary['totalIssues']}');
    _log('╠══════════════════════════════════════════════════════════');

    if (_allIssues.isNotEmpty) {
      _log('║  ISSUES BREAKDOWN:');
      final bySeverity = summary['issuesBySeverity'] as Map<String, int>;
      for (final entry in bySeverity.entries) {
        _log('║    ${entry.key.toUpperCase()}: ${entry.value}');
      }
      _log('╠══════════════════════════════════════════════════════════');
      _log('║  ISSUE LIST:');
      for (var i = 0; i < _allIssues.length; i++) {
        final issue = _allIssues[i];
        _log('║  ${i + 1}. [${issue.severity.name.toUpperCase()}] ${issue.title}');
        _log('║     Test: ${issue.testName}');
        _log('║     ${issue.description}');
      }
    }

    _log('╚══════════════════════════════════════════════════════════');
  }

  /// Generate full JSON report.
  String generateJsonReport() {
    final report = {
      'generatedAt': DateTime.now().toIso8601String(),
      'summary': getSummary(),
      'results': _results.map((r) => r.toJson()).toList(),
      'issues': _allIssues.map((i) => i.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(report);
  }

  /// Generate task list from captured issues (Markdown format).
  String generateTaskList() {
    if (_allIssues.isEmpty) return '# No Issues Found\n\nAll tests passed cleanly.';

    final buffer = StringBuffer();
    buffer.writeln('# GoalX Integration Test — Captured Issues');
    buffer.writeln('');
    buffer.writeln('Generated: ${DateTime.now().toIso8601String()}');
    buffer.writeln('');
    buffer.writeln('## Summary');
    buffer.writeln('');
    buffer.writeln('| Severity | Count |');
    buffer.writeln('|----------|-------|');

    final bySeverity = <IssueSeverity, List<TestIssue>>{};
    for (final issue in _allIssues) {
      bySeverity.putIfAbsent(issue.severity, () => []).add(issue);
    }
    for (final severity in IssueSeverity.values) {
      final count = bySeverity[severity]?.length ?? 0;
      if (count > 0) {
        buffer.writeln('| ${severity.name.toUpperCase()} | $count |');
      }
    }

    buffer.writeln('');
    buffer.writeln('---');
    buffer.writeln('');
    buffer.writeln('## Tasks');
    buffer.writeln('');

    for (var i = 0; i < _allIssues.length; i++) {
      final issue = _allIssues[i];
      buffer.writeln('### ${i + 1}. ${issue.title}');
      buffer.writeln('');
      buffer.writeln('- **Severity:** ${issue.severity.name.toUpperCase()}');
      buffer.writeln('- **Category:** ${issue.category.name}');
      buffer.writeln('- **Found in:** ${issue.testName}');
      buffer.writeln('- **Description:** ${issue.description}');
      if (issue.expectedBehavior != null) {
        buffer.writeln('- **Expected:** ${issue.expectedBehavior}');
      }
      if (issue.actualBehavior != null) {
        buffer.writeln('- **Actual:** ${issue.actualBehavior}');
      }
      if (issue.stepsToReproduce != null) {
        buffer.writeln('- **Steps to Reproduce:** ${issue.stepsToReproduce}');
      }
      buffer.writeln('- **Status:** [ ] TODO');
      buffer.writeln('');
    }

    return buffer.toString();
  }

  /// Save reports to disk (for CI/CD or local review).
  Future<void> saveReports({String outputDir = 'build/reports'}) async {
    try {
      final dir = Directory(outputDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;

      // Save JSON report
      final jsonFile = File('$outputDir/test_report_$timestamp.json');
      jsonFile.writeAsStringSync(generateJsonReport());
      _log('📄 JSON report saved: ${jsonFile.path}');

      // Save task list
      final taskFile = File('$outputDir/test_tasks_$timestamp.md');
      taskFile.writeAsStringSync(generateTaskList());
      _log('📋 Task list saved: ${taskFile.path}');

      // Save issue summary
      if (_allIssues.isNotEmpty) {
        final issueFile = File('$outputDir/issues_$timestamp.json');
        final issueJson = const JsonEncoder.withIndent('  ').convert(
          _allIssues.map((i) => i.toJson()).toList(),
        );
        issueFile.writeAsStringSync(issueJson);
        _log('🐛 Issue list saved: ${issueFile.path}');
      }
    } catch (e) {
      _log('⚠️  Failed to save reports: $e');
    }
  }

  /// Reset all state (for fresh test runs).
  void reset() {
    _results.clear();
    _allIssues.clear();
    _currentSteps = [];
    _currentIssues = [];
    _currentSuite = '';
    _currentTest = '';
    _testStartTime = null;
  }

  /// Internal log printer.
  void _log(String message) {
    debugPrint('[GoalX Test] $message');
  }
}

// ──────────────────────────────────────────────────────────────────
// Convenience Accessors
// ──────────────────────────────────────────────────────────────────

/// Global test logger instance.
TestLogger get testLog => TestLogger.instance;
