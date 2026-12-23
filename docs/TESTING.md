# Testing GoalX

Use the smallest verification level that reaches the changed boundary.

## Static analysis and unit tests

For checks that do not need a live Firebase project:

```bash
flutter pub get
cp lib/firebase_options.dart.example lib/firebase_options.dart
dart analyze --format=machine lib test integration_test tool
flutter test
```

The example Firebase options are compile-only placeholders. They must not be
used to claim authentication, sync, App Check, or AI works.

## Firestore rules

Requirements: Node.js 22, Java 21, Firebase CLI 15 or newer.

```bash
bash scripts/test_firestore_rules.sh
```

The suite runs against the local Firestore emulator and must not touch a
production database.

## Integration tests

Configure your own Firebase project, then run a target suite on a real emulator,
simulator, browser, or device:

```bash
flutter test integration_test/feature_flow_e2e_test.dart -d DEVICE_ID
flutter test integration_test/user_journey_feature_test.dart -d DEVICE_ID
```

Never use a personal account. Use a disposable test account supplied at runtime.

## iOS journey tests

The `maestro/` flows cover authentication, account capture, goal creation,
recurrence, ledger effects, theme and notification surfaces, Saathi entry, and
sign-out/login restore.

```bash
E2E_EMAIL='disposable-test-account@example.com' \
E2E_PASSWORD='runtime-only-password' \
APP_CHECK_DEBUG_TOKEN='registered-runtime-token' \
DEVICE_ID='SIMULATOR_UDID' \
RUN_ID='unique-run-id' \
bash scripts/run_maestro_ios.sh
```

Credentials and App Check debug tokens must come from a local secret store or CI
secret and must never be committed or printed.

## Evidence expectations

- A passing build proves compilation, not a complete user journey.
- Firebase success requires real Auth, App Check, rules, and settled data state.
- UI changes require the affected interaction at relevant responsive sizes.
- Ledger changes require create, edit, type change, delete, reversal, restart,
  backup, and sync coverage where applicable.
- State the exact platform or external boundary that was not tested.
