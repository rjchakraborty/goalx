# GoalX setup

This guide configures GoalX against a Firebase project you control. The
repository does not ship maintainer credentials, signing keys, or production
Firebase app configuration.

## 1. Install prerequisites

- Flutter 3.41.3 with Dart 3.11, or a compatible newer stable release
- Android Studio for Android
- Xcode and CocoaPods for iOS or macOS
- A modern browser for web
- Node.js 22 and Java 21 for Firestore rules tests
- Firebase CLI and FlutterFire CLI

Verify the toolchain:

```bash
flutter doctor
firebase --version
flutterfire --version
```

Install the Firebase tools if needed:

```bash
npm install --global firebase-tools
dart pub global activate flutterfire_cli
```

## 2. Clone and install dependencies

```bash
git clone https://github.com/rjchakraborty/goalx.git
cd goalx
flutter pub get
```

## 3. Create and configure Firebase

1. Create a Firebase project.
2. Create a Cloud Firestore database.
3. In Authentication, enable Email/Password and Anonymous providers.
4. Enable Google or Apple only if you plan to configure those platform
   providers.
5. Configure the app registrations:

```bash
firebase login
flutterfire configure
```

Select the Firebase project and only the platforms you intend to run. The
command generates:

- `lib/firebase_options.dart`;
- `android/app/google-services.json`;
- `ios/Runner/GoogleService-Info.plist`;
- `macos/Runner/GoogleService-Info.plist`.

These files contain public app identifiers, but they are ignored so contributors
do not accidentally connect to somebody else's backend.

## 4. Deploy Firestore rules and indexes

```bash
firebase deploy --only firestore:rules,firestore:indexes \
  --project YOUR_FIREBASE_PROJECT_ID
```

The rules scope finance data to the authenticated user's document tree. Run
the local rules suite before changing them:

```bash
bash scripts/test_firestore_rules.sh
```

## 5. Configure Authentication providers

Email/password and anonymous authentication need no additional platform
credentials after being enabled in Firebase.

For Google sign-in:

- register the Android package and signing SHA fingerprints;
- register the Apple bundle identifier;
- download fresh platform configuration with `flutterfire configure`;
- add the iOS reversed client ID URL scheme when required by your provider
  configuration.

For Apple sign-in:

- enable Sign in with Apple for your App ID;
- configure the provider in Firebase Authentication;
- keep the Apple private key outside the repository.

Use your own bundle/application identifiers before distributing a fork.

## 6. Configure App Check and optional Saathi AI

GoalX can run without AI, but Saathi requires Firebase AI Logic, Firebase
Authentication, and App Check.

1. Open Firebase Console → AI Logic and complete the guided setup.
2. Register App Check providers for each target platform.
3. Use debug providers only for local development and register debug tokens in
   Firebase Console. Never commit a debug token.
4. For web, create a reCAPTCHA v3 App Check registration and pass the public
   site key at build time:

```bash
flutter run -d chrome \
  --dart-define=GOALX_APP_CHECK_WEB_KEY=YOUR_PUBLIC_RECAPTCHA_SITE_KEY
```

For an additional web hostname:

```bash
flutter build web --release \
  --dart-define=GOALX_APP_CHECK_WEB_KEY=YOUR_PUBLIC_RECAPTCHA_SITE_KEY \
  --dart-define=GOALX_APP_CHECK_WEB_HOSTS=app.example.com
```

Do not add a Gemini API secret to Flutter code or `.env`. Firebase AI Logic
manages provider access behind the Firebase service boundary.

## 7. Run GoalX

```bash
flutter run
```

Choose a target explicitly when multiple devices are available:

```bash
flutter devices
flutter run -d chrome
flutter run -d macos
flutter run -d YOUR_DEVICE_ID
```

## 8. Release signing

The repository includes no signing identity.

For Android store builds, create a private keystore and a local
`android/key.properties`. Both are ignored. A local release compilation falls
back to the debug key and must not be distributed as a store release.

For Apple platforms, select your own Team and provisioning profile in Xcode.
Never commit `.p8`, `.p12`, `.mobileprovision`, or exported signing material.

## 9. Build and deploy the web app

```bash
flutter build web --release \
  --no-wasm-dry-run \
  --no-web-resources-cdn \
  --dart-define=GOALX_APP_CHECK_WEB_KEY=YOUR_PUBLIC_RECAPTCHA_SITE_KEY \
  --dart-define=GOALX_APP_CHECK_WEB_HOSTS=app.example.com

bash scripts/sanitize_web_build.sh
firebase deploy --only hosting --project YOUR_FIREBASE_PROJECT_ID
```

Or use the guarded wrapper:

```bash
FIREBASE_PROJECT_ID=YOUR_FIREBASE_PROJECT_ID \
  bash scripts/deploy_web.sh \
  --dart-define=GOALX_APP_CHECK_WEB_KEY=YOUR_PUBLIC_RECAPTCHA_SITE_KEY \
  --dart-define=GOALX_APP_CHECK_WEB_HOSTS=app.example.com
```

The sanitizer rejects environment assets and common private credential markers.
Review the generated bundle and Firebase project target before deployment.

## Troubleshooting

- Missing `firebase_options.dart`: run `flutterfire configure`.
- Missing `google-services.json`: include Android in `flutterfire configure`.
- Firestore permission denied: deploy the repository rules to the same project
  used by the generated Firebase options.
- AI unavailable: verify Auth, App Check registration/enforcement, the build-time
  web key, and Firebase AI Logic setup.
- Google/Apple login fails: verify package/bundle identifiers, redirect schemes,
  SHA fingerprints, and provider settings.
