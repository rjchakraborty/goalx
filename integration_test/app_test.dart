/// GoalX Integration Tests – Comprehensive End-to-End Test Runner
///
/// Test Coverage:
/// - 70 Comprehensive E2E tests (AC, AE, AD, GM, TF, IW)
/// - 21 Feature Flow tests (DS, ST, GD, TE, NX)
/// - 31 User Journey Feature tests (FC, PA, PB, PC, PD, IE)
///
/// Total: 122 end-to-end test cases
///
/// Usage:
///   flutter test integration_test/app_test.dart -d "iPhone 15"
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/test_logger.dart';

import 'comprehensive_e2e_flow_test.dart' as comprehensive_tests;
import 'feature_flow_e2e_test.dart' as feature_flow_tests;
import 'user_journey_feature_test.dart' as user_journey_tests;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testLog.setBinding(binding);

  // Run Comprehensive Test Suite (70 tests)
  comprehensive_tests.main();

  // Run Feature Flow Tests (21 tests)
  feature_flow_tests.main();

  // Run User Journey Feature Tests (31 tests)
  user_journey_tests.main();

  // Generate Reports
  tearDownAll(() async {
    testLog.printSummary();
    await testLog.saveReports();
  });
}
