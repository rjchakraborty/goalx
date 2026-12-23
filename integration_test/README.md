# GoalX Integration Tests

Comprehensive end-to-end integration tests for the GoalX financial management app.

## 📋 Overview

This test suite simulates real user workflows across all core features:

- Account management (creation, editing, deletion)
- Goal management (creation, tracking, completion)
- Transaction flows (credit/debit across accounts and goals)
- Multi-feature integrated workflows

**Total Coverage:** 70+ comprehensive E2E test scenarios organized in logical dependency order.

## 🏗️ Test Structure

### Main Test File

**`comprehensive_e2e_flow_test.dart`** - Consolidated test suite with 6 major sections:

1. **📁 Account Creation (10 tests)**
   - Bank Savings, Fixed Deposit, Mutual Fund, Piggy Bank, Digital Wallet
   - Edge cases: zero balance, negative balance, large amounts, long names
   - Validation: missing type, incomplete forms

2. **✏️ Account Editing (10 tests)**
   - Edit name, balance, interest rates
   - Type immutability checks
   - Decimal handling, multiple consecutive edits
   - Cancel operations, blank name validation

3. **🗑️ Account Deletion (10 tests)**
   - Delete empty accounts, accounts with balance
   - Cancel deletion operations
   - Delete accounts with linked transactions
   - Sequential deletions, last account deletion
   - FD/MF with maturity/lock-in periods

4. **🎯 Goal Creation & Management (15 tests)**
   - Emergency Fund, Purchase, Investment goals
   - Multiple prioritized goals (High/Medium/Low)
   - Edit target amounts and priorities
   - Mark complete, archive goals
   - Delete with/without progress
   - Progress visualization, large targets

5. **💳 Transaction Flows (15 tests)**
   - Credit from account to goal
   - Debit from goal to account
   - Insufficient balance validations
   - Multiple credits from different accounts
   - Decimal amounts, zero/negative validations
   - Transaction notes/memos
   - Transaction history, edit, delete
   - Goal-to-goal transfers (via account)
   - Bulk transaction stress test

6. **🔄 Integrated Multi-Feature Workflows (10+ tests)**
   - First-time user onboarding journey
   - Power user monthly financial management
   - Emergency withdrawal scenario
   - Goal completion and new goal creation
   - Portfolio rebalancing across accounts
   - Account closure workflow
   - Navigation stress testing
   - Data persistence verification
   - Error recovery flows
   - Complete financial health dashboard review

## 🚀 Running Tests

### Prerequisites

- Flutter SDK (^3.6.2)
- iOS Simulator or Android Emulator running
- Device connected (for physical device testing)

### Execution Commands

```bash
# List available devices
flutter devices

# Run on specific iOS Simulator
flutter test integration_test/app_test.dart -d "iPhone 15"

# Run on specific Android device
flutter test integration_test/app_test.dart -d "your-device-id"

# Run on first available device
flutter test integration_test/app_test.dart

# Run with verbose output
flutter test integration_test/app_test.dart -d "iPhone 15" --verbose
```

### Test Reports

After execution, detailed reports are generated in:

- `build/reports/test_report_YYYYMMDD_HHMMSS.json` - Machine-readable JSON
- `build/reports/test_tasks_YYYYMMDD_HHMMSS.md` - Human-readable Markdown with issues

## 📊 Test Logging

Tests use enhanced logging via `helpers/test_logger.dart`:

- **Automatic issue capture** for failed expectations
- **Step-by-step logging** of user actions
- **Severity levels**: CRITICAL, HIGH, MEDIUM, LOW
- **Pass/Fail summary** with timing data

Example log output:

```
✓ AC-01: Bank Savings account (PASS - 3.2s)
✗ AC-06: Zero balance validation (FAIL - 1.8s)
  Issue: Zero balance should be rejected
  Severity: MEDIUM
```

## 🧪 Test Helpers

Located in `helpers/` directory:

- **`test_helpers.dart`** - Core utilities:
  - App initialization and launch
  - Navigation helpers (tabs, screens)
  - Widget interaction (tap, scroll, enter text)
  - Data creation helpers (accounts, goals)
  - Cleanup utilities

- **`test_logger.dart`** - Logging infrastructure:
  - Test execution logging
  - Issue tracking and reporting
  - JSON/Markdown report generation

- **`enhanced_test_utils.dart`** - Enhanced utilities:
  - Logged actions (with auto-logging)
  - Safe action handlers (catches errors)
  - Soft expectations (non-fatal assertions)

## 🔧 Debugging Failed Tests

### Common Issues

1. **Button not found** (compact mode labels)
   - iPhone simulators < 420px width use compact labels
   - "New Goal" becomes "Goal"
   - "New Account" becomes "Account"
   - Solution: `tapButton()` has built-in fallback logic

2. **Widget not visible** (scrolling needed)
   - Use `scrollDown()` before tapping
   - `tapButton()` auto-scrolls to make widgets visible

3. **Ambiguous tap** (multiple matching widgets)
   - Use `.first` on finders
   - `navigateToTab()` already handles this

4. **Transaction validation errors**
   - Check account balance before credit
   - Check goal saved amount before debit
   - Use `TransactionController.validateTransactionDetailed()`

### Debug Workflow

1. **Review test log** in terminal output
2. **Check report files** in `build/reports/`
3. **Look for captured issues** in Markdown task list
4. **Re-run specific test** by commenting out others
5. **Add breakpoints** or `print()` statements for inspection

## 📁 Test File Organization

```
integration_test/
├── app_test.dart                           # Main test runner
├── comprehensive_e2e_flow_test.dart        # All 70+ tests
├── helpers/
│   ├── test_helpers.dart                   # Core utilities
│   ├── test_logger.dart                    # Logging infrastructure
│   └── enhanced_test_utils.dart            # Enhanced helpers
├── archived_tests/                         # Old test files (archived)
│   ├── README.md                           # Archive documentation
│   └── *.dart                              # Previous individual test files
└── README.md                               # This file
```

## 🎯 Test Design Principles

### 1. **Dependency Order**

Tests follow logical dependencies:

- Accounts must exist before transactions
- Goals must exist before adding money
- Sequential workflows mirror real user behavior

### 2. **Real User Simulation**

Each test simulates how actual users interact:

- Opens screens via navigation
- Fills forms step-by-step
- Handles validation errors
- Verifies expected outcomes

### 3. **Comprehensive Coverage**

Tests cover:

- ✅ Happy paths (successful operations)
- ✅ Edge cases (boundary conditions)
- ✅ Error cases (validation failures)
- ✅ Integration scenarios (multi-feature workflows)

### 4. **Maintainability**

- Clear test names following pattern: `PREFIX-##: Description`
- Organized in logical groups
- Reusable helper functions
- Inline documentation

## 🔍 Test Naming Convention

- **AC-##** = Account Creation
- **AE-##** = Account Editing
- **AD-##** = Account Deletion
- **GM-##** = Goal Management
- **TF-##** = Transaction Flow
- **IW-##** = Integrated Workflow

Example: `AC-01: Create Bank Savings account with interest`

## 📈 Archive Information

The previous ~134 individual test cases have been consolidated into this comprehensive suite.
Archived tests can be found in `archived_tests/` directory with full documentation.

**Why consolidated?**

- Real user workflows vs isolated scenarios
- Better dependency management
- Easier maintenance
- More realistic issue discovery
- Improved test execution time

See `archived_tests/README.md` for details.

---

**Last Updated:** February 12, 2026  
**Test Suite Version:** 2.0 (Comprehensive E2E)  
**Total Tests:** 70+ scenarios  
**Execution Time:** ~15-25 minutes (full suite)
flutter test integration_test/settings_profile_test.dart
flutter test integration_test/dashboard_navigation_test.dart
flutter test integration_test/end_to_end_flow_test.dart

````

### Run on a connected device

```bash
flutter test integration_test/app_test.dart -d <device_id>
````

## Running on Firebase Test Lab

### Prerequisites

1. Install Firebase CLI: `npm install -g firebase-tools`
2. Login: `firebase login`
3. Set project: `firebase use YOUR_FIREBASE_PROJECT_ID`

### Build for Android

```bash
# Build the app APK
pushd android
./gradlew app:assembleAndroidTest
./gradlew app:assembleDebug -Ptarget=integration_test/app_test.dart
popd
```

### Run on Firebase Test Lab

```bash
gcloud firebase test android run \
  --type instrumentation \
  --app build/app/outputs/apk/debug/app-debug.apk \
  --test build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk \
  --timeout 10m \
  --results-bucket=gs://YOUR_FIREBASE_PROJECT_ID.appspot.com \
  --results-dir=integration_test_results
```

### Run on specific devices

```bash
gcloud firebase test android run \
  --type instrumentation \
  --app build/app/outputs/apk/debug/app-debug.apk \
  --test build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk \
  --device model=Pixel2,version=30,locale=en,orientation=portrait \
  --device model=Pixel6,version=33,locale=en,orientation=portrait \
  --timeout 10m
```

### Build for iOS (Firebase Test Lab)

```bash
# Build the iOS test bundle
pushd ios
flutter build ios integration_test/app_test.dart --release
popd

# Create test zip
cd build/ios/iphoneos
zip -r ios_tests.zip Runner.app
```

## File Structure

```
integration_test/
├── app_test.dart                    # Master runner (all 10 suites + report gen)
├── account_management_test.dart     # Account CRUD tests (12)
├── goal_management_test.dart        # Goal CRUD & lifecycle tests (16)
├── transaction_test.dart            # Transaction CRUD tests (12)
├── settings_profile_test.dart       # Settings & preferences tests (10)
├── dashboard_navigation_test.dart   # Navigation & dashboard tests (10)
├── end_to_end_flow_test.dart        # Full user journey tests (8)
├── form_validation_test.dart        # Exhaustive form validation (20)
├── edge_case_test.dart              # Boundary & edge cases (19)
├── stress_persistence_test.dart     # Stress & data persistence (14)
├── user_journey_test.dart           # Real-world user journeys (13)
└── helpers/
    ├── test_helpers.dart            # Core utilities & finders
    ├── test_logger.dart             # Logging, issues & report engine
    └── enhanced_test_utils.dart     # Logged wrappers & soft assertions

test_driver/
└── integration_test.dart            # Firebase Test Lab driver

android/app/src/androidTest/java/com/goal/finance/
└── MainActivityTest.java            # Android instrumentation runner
```

## Test Architecture

### Test Helpers (`helpers/test_helpers.dart`)

| Helper                  | Purpose                                               |
| ----------------------- | ----------------------------------------------------- |
| `launchAppAndSignIn()`  | Full app launch: init → splash → guest sign-in → home |
| `navigateToGoals()`     | Navigate to Goals tab                                 |
| `navigateToAccounts()`  | Navigate to Accounts tab                              |
| `navigateToSettings()`  | Navigate to Settings tab                              |
| `navigateToDashboard()` | Navigate to Dashboard tab                             |
| `tapQuickAction()`      | Tap "New Goal" or "New Account" quick action          |
| `enterTextByLabel()`    | Enter text in a TextFormField by its label            |
| `selectDropdownItem()`  | Select from a DropdownButtonFormField                 |
| `selectChoiceChip()`    | Select a ChoiceChip by label                          |
| `tapButton()`           | Tap a button by its text                              |
| `scrollDown()`          | Scroll the current scrollable down                    |
| `goBack()`              | Navigate back via AppBar back button                  |
| `createTestGoal()`      | Programmatically create a goal (via controller)       |
| `createTestAccount()`   | Programmatically create an account (via controller)   |
| `clearAllTestData()`    | Remove all test data                                  |

### Test Design Principles

1. **Real-world scenarios**: Every test simulates an actual user action
2. **Defensive finders**: Tests use conditional checks (`if (finder.evaluate().isNotEmpty)`) to handle variable UI states gracefully
3. **Independent tests**: Each test launches the app fresh via `launchAppAndSignIn()`
4. **Controller shortcuts**: Data setup uses controller methods for speed while UI actions test the full widget tree
5. **Firebase Test Lab compatible**: Uses `IntegrationTestWidgetsFlutterBinding` and proper Android test runner
6. **Soft assertions**: Phase 2 tests use `softExpect` / `verifyTextVisible` to log issues without crashing the test suite
7. **Issue capture**: Bugs found during testing are automatically captured with severity, category, and reproduction steps
8. **Automated reports**: JSON and Markdown reports are generated in `build/reports/` after each run

## Test Reports & Issue Tracking

Phase 2 tests automatically generate reports after execution:

- **`build/reports/test_report_<timestamp>.json`**: Full JSON report with all test results, steps, and timing
- **`build/reports/test_tasks_<timestamp>.md`**: Markdown task list of all captured issues (ready for project management)
- **`build/reports/issues_<timestamp>.json`**: Raw JSON array of all captured issues

### Issue Severity Levels

| Severity   | Description                                          |
| ---------- | ---------------------------------------------------- |
| `critical` | App crashes, data loss, security vulnerability       |
| `major`    | Feature broken, validation missing, state corruption |
| `minor`    | UI glitch, cosmetic issue, non-blocking behavior     |
| `cosmetic` | Visual polish, spacing, color inconsistency          |

### Issue Categories

`crash`, `validation`, `navigation`, `uiRendering`, `dataIntegrity`, `performance`, `accessibility`, `stateManagement`, `edgeCase`

## Troubleshooting

### Tests timing out

- Increase `kSplashDuration` or `kNavigationDuration` in `test_helpers.dart`
- The app may take longer on Firebase Test Lab devices

### Firebase initialization fails

- Ensure `.env` file exists at project root
- Ensure `google-services.json` is at `android/app/`
- For Firebase Test Lab, the APK includes these files automatically

### Widget not found errors

- UI text or labels may have changed; update finders accordingly
- Use `tester.pumpAndSettle()` with longer durations
- Check if the widget requires scrolling to become visible
