# Contributing to GoalX

GoalX welcomes focused fixes, tests, accessibility improvements, documentation,
and well-scoped features that preserve its financial-record integrity.

## Before opening a change

1. Search existing issues and discussions.
2. Open an issue for a new product behavior or persisted-data change.
3. Keep pull requests narrow. Avoid unrelated formatting or generated-file
   churn.
4. Never include real financial data, credentials, tokens, signing files, or
   Firebase configuration from a project you do not intend to expose.

## Local setup

Follow [docs/SETUP.md](docs/SETUP.md). For static analysis and unit tests that
do not need a live backend:

```bash
flutter pub get
cp lib/firebase_options.dart.example lib/firebase_options.dart
dart analyze --format=machine lib test integration_test tool
flutter test
```

Run the Firestore rules suite when rules or synced document shapes change:

```bash
bash scripts/test_firestore_rules.sh
```

## Financial invariants

- A saved contribution increases goal progress and decreases the source account.
- A withdrawal decreases goal progress and restores the source account.
- Edit and delete operations reverse the old effect exactly once.
- Goal progress is derived from transactions by UUID.
- Recurring status is planning metadata and never moves money.
- AI-proposed actions require explicit review and normal domain validation.
- Hive field numbers and adapter type IDs are append-only compatibility
  contracts.

Changes touching the ledger, persistence, sync, backup, AI actions, or
notifications need focused tests and real boundary verification where
applicable.

## Pull requests

Include:

- the user-visible outcome;
- why the change is needed;
- test commands and results;
- screenshots for rendered changes;
- known limitations or untested platforms;
- migration and compatibility notes for persisted-data changes.

By contributing, you agree that your contribution is licensed under the MIT
License.
