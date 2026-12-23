/// Firebase Test Lab integration test driver.
///
/// This file is required by Firebase Test Lab to drive
/// the integration tests on real devices.
///
/// Usage:
///   flutter test integration_test/           # Run locally
///   flutter build apk --debug                # Build for Firebase Test Lab
///   See README_INTEGRATION_TESTS.md for full instructions.
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
