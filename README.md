<p align="center">
  <img src="assets/images/app_logo.png" alt="GoalX" width="120">
</p>

<h1 align="center">GoalX</h1>

<p align="center">
  A local-first Flutter app for turning savings goals into repeatable habits,
  forecasting bills, and getting on-device financial guidance with Sara.
</p>

<p align="center">
  <a href="https://goalx.web.app">Live demo</a>
  ·
  <a href="docs/SETUP.md">Setup</a>
  ·
  <a href="docs/ARCHITECTURE.md">Architecture</a>
  ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <a href="https://github.com/rjchakraborty/goalx/actions/workflows/quality.yml"><img alt="Quality" src="https://github.com/rjchakraborty/goalx/actions/workflows/quality.yml/badge.svg"></a>
  <a href="https://github.com/rjchakraborty/goalx/actions/workflows/firebase-rules.yml"><img alt="Firebase rules" src="https://github.com/rjchakraborty/goalx/actions/workflows/firebase-rules.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-111827.svg"></a>
  <img alt="Flutter" src="https://img.shields.io/badge/Flutter-3.47.8-02569B?logo=flutter">
</p>

## What GoalX does

GoalX helps people manually represent their financial world, plan one-time or
recurring goals, and record progress without connecting to a bank or moving
real money.

- Create savings goals and recurring payment or contribution plans.
- Track manual accounts, contributions, withdrawals, and goal progress.
- Plan ahead with a 12-month Bills Radar, Forecast layer, and Simulate Lab.
- Build repeatable saving habits with Ritual & Clarity check-ins, monthly
  targets, and reminders.
- Ask **Sara**, an on-device financial learning assistant backed by local NLU
  and a seeded finance knowledge base, and review proposed app actions before
  anything is recorded.
- Keep core finance records locally with Hive and optionally sync them through
  an owner-scoped Firestore account.
- Export and restore versioned JSON backups.
- Run on Android, iOS, macOS, web, Windows, and Linux where the required
  plugins are supported.

GoalX is a record-keeping and education tool. It is not a bank, payment app,
investment adviser, or automatic budgeting service.

## Architecture

```mermaid
flowchart LR
    UI["Flutter UI"] --> State["GetX controllers"]
    State --> Domain["Ledger, goals, forecast, sync, backup, notifications"]
    Domain --> Hive["Hive local storage"]
    Domain --> Sara["On-device Sara NLU & KB"]
    Domain --> Auth["Firebase Authentication"]
    Domain --> Firestore["Cloud Firestore"]
    Domain --> Storage["Cloud Storage"]
    Domain --> AppCheck["Firebase App Check"]
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for data ownership, security
boundaries, and important invariants.

## Quick start

Prerequisites:

- Flutter 3.47.8 and Dart 3.13 or compatible newer stable versions (pinned in `.fvmrc`)
- Firebase CLI (optional, for cloud sync)
- FlutterFire CLI (optional, for cloud sync)
- A Firebase project you control (optional, for cloud sync)

```bash
git clone https://github.com/rjchakraborty/goalx.git
cd goalx

flutter pub get
# Create a compile-only Firebase options file for local static/unit checks,
# or run `flutterfire configure` with your own Firebase project.
cp lib/firebase_options.dart.example lib/firebase_options.dart

flutter test
flutter run
```

For cloud sync, configure your own Firebase project:

```bash
firebase login
dart pub global activate flutterfire_cli
flutterfire configure

firebase deploy --only firestore:rules,firestore:indexes,storage \
  --project YOUR_FIREBASE_PROJECT_ID
```

The repository intentionally contains no owner Firebase configuration, API
credential, signing key, service account, or production secret. `flutterfire
configure` generates the platform-specific public app identifiers for your own
Firebase project.

Follow [docs/SETUP.md](docs/SETUP.md) to enable Authentication, Firestore,
App Check, platform signing, and web deployment.

## Verification

```bash
# Create a compile-only Firebase options file for local static/unit checks.
cp lib/firebase_options.dart.example lib/firebase_options.dart

dart analyze --format=machine lib test integration_test tool
flutter test
bash scripts/test_firestore_rules.sh
```

Real authentication, sync, notification, and backup boundaries require your
configured Firebase project and a real emulator, simulator, browser, or device.
See [docs/TESTING.md](docs/TESTING.md).

## Security and privacy

- Never commit `.env` files, Firebase service accounts, App Check debug tokens,
  OAuth secrets, Android keystores, Apple signing material, or test-account
  credentials.
- Firebase platform configuration files contain public app identifiers, but
  contributors generate and keep their own copies locally to prevent accidental
  use of another maintainer's backend.
- Sara runs on-device without shipping any embedded third-party LLM API secret.
- Generated actions require explicit user review and are validated by the same
  domain services used by the UI.

Report vulnerabilities through
[GitHub private vulnerability reporting](https://github.com/rjchakraborty/goalx/security/advisories/new).
See [SECURITY.md](SECURITY.md).

## Project status

GoalX v1.2.1 is an actively developed open-source release. Core local ledger,
goal, recurrence, forecasting, on-device Sara, sync, backup, responsive UI, and
Firestore rules behavior have automated coverage.

## Contributing

Bug reports, setup fixes, tests, accessibility improvements, and focused
feature contributions are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md)
and use [GitHub Issues](https://github.com/rjchakraborty/goalx/issues) for bugs
or feature proposals.

## License

GoalX source code is available under the [MIT License](LICENSE). Bundled
Montserrat font files remain under the
[SIL Open Font License 1.1](assets/fonts/OFL.txt).
