# GoalX Testing Scripts

## Firebase Test Lab Automation

### Prerequisites

1. **Install Google Cloud SDK**

   ```bash
   # macOS (using Homebrew)
   brew install --cask google-cloud-sdk

   # OR download from:
   # https://cloud.google.com/sdk/docs/install
   ```

2. **Authenticate with Google Cloud**

   ```bash
   gcloud auth login
   gcloud auth application-default login
   ```

3. **Set Firebase Project**

   ```bash
   # List your projects
   gcloud projects list

   # Set the active project
   gcloud config set project YOUR_PROJECT_ID
   ```

4. **Enable Firebase Test Lab API**
   - Go to: https://console.cloud.google.com/apis/library/testing.googleapis.com
   - Enable the API for your project

### Usage

#### Basic Usage

Run tests on default device (Pixel 2, Android 11):

```bash
./scripts/run_firebase_test_lab.sh
```

#### With JAVA HOME

```bash
cd <repo-root>/android && export JAVA_HOME="<path-to-jdk-17>" && ./gradlew app:assembleDebug -Ptarget=integration_test/app_test.dart
```

#### Custom Device Configuration

```bash
# Run on different device
DEVICE_MODEL="Pixel5.arm,version=33,locale=en,orientation=portrait" \
  ./scripts/run_firebase_test_lab.sh

# Available models: Pixel2, Pixel3, Pixel4, Pixel5, Pixel6Pro, etc.
# Versions: 28, 29, 30, 31, 32, 33, 34 (Android API levels)
```

#### Custom Timeout

```bash
# Increase timeout to 30 minutes
TIMEOUT=30m ./scripts/run_firebase_test_lab.sh
```

#### Different Test File

```bash
# Run specific test file
TEST_TARGET="integration_test/specific_test.dart" \
  ./scripts/run_firebase_test_lab.sh
```

#### Combined Options

```bash
DEVICE_MODEL="Pixel6Pro.arm,version=34,locale=en,orientation=portrait" \
TIMEOUT=15m \
TEST_TARGET="integration_test/app_test.dart" \
./scripts/run_firebase_test_lab.sh
```

### Script Features

✅ **Automatic Build Process**

- Cleans previous builds
- Builds debug APK with test target
- Builds androidTest instrumentation APK
- Verifies both APKs exist

✅ **Error Handling**

- Exits immediately on errors
- Validates gcloud installation
- Checks Firebase project configuration
- Verifies APK files

✅ **Organized Results**

- Results stored in timestamped directories
- Format: `goalx_integration_tests/YYYYMMDD_HHMMSS`
- Accessible via Firebase Console

✅ **Colored Output**

- Info (Blue), Success (Green), Warning (Yellow), Error (Red)

### Viewing Test Results

1. **Firebase Console** (Recommended)

   ```
   https://console.firebase.google.com/project/YOUR_PROJECT_ID/testlab/histories
   ```

2. **Command Line**

   ```bash
   # List recent test executions
   gcloud firebase test android list

   # Get specific test results
   gcloud firebase test android describe TEST_MATRIX_ID
   ```

3. **Download Results**
   Results are stored in Google Cloud Storage:
   ```
   gs://YOUR_PROJECT_ID_test_results/goalx_integration_tests/
   ```

### Troubleshooting

#### "gcloud: command not found"

Install Google Cloud SDK as per prerequisites.

#### "No Firebase project configured"

```bash
gcloud config set project YOUR_PROJECT_ID
```

#### "Permission denied"

Make script executable:

```bash
chmod +x scripts/run_firebase_test_lab.sh
```

#### "APK not found"

Ensure you're running from project root and Gradle builds successfully:

```bash
cd android && ./gradlew clean && cd ..
flutter clean && flutter pub get
```

#### "Quota exceeded"

Firebase Test Lab has daily quotas. Check usage:

```
https://console.firebase.google.com/project/YOUR_PROJECT_ID/testlab/quotas
```

### Best Practices

1. **Run Locally First**
   Always test on local emulator/device before pushing to Firebase:

   ```bash
   flutter test integration_test/app_test.dart -d emulator-5554
   ```

2. **Use Appropriate Timeouts**
   - Simple tests: 5-10 minutes
   - Comprehensive E2E: 15-30 minutes
   - Default: 10 minutes

3. **Monitor Quota Usage**
   Free tier: 15 tests/day
   Blaze plan: Higher limits

4. **Keep APKs Small**
   Firebase has upload size limits (1GB per APK)

5. **Test on Multiple Devices**
   Run on 2-3 different Android versions:

   ```bash
   # Android 11 (API 30)
   DEVICE_MODEL="Pixel2.arm,version=30,locale=en,orientation=portrait" ./scripts/run_firebase_test_lab.sh

   # Android 13 (API 33)
   DEVICE_MODEL="Pixel5.arm,version=33,locale=en,orientation=portrait" ./scripts/run_firebase_test_lab.sh
   ```

### CI/CD Integration

For GitHub Actions, add this to `.github/workflows/test.yml`:

```yaml
name: Firebase Test Lab

on: [push, pull_request]

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v3

      - name: Setup Flutter
        uses: subosito/flutter-action@v2
        with:
          flutter-version: "3.x"

      - name: Setup Google Cloud
        uses: google-github-actions/setup-gcloud@v1
        with:
          service_account_key: ${{ secrets.GCP_SA_KEY }}
          project_id: ${{ secrets.GCP_PROJECT_ID }}

      - name: Run Firebase Test Lab
        run: ./scripts/run_firebase_test_lab.sh
```

### Additional Resources

- [Firebase Test Lab Documentation](https://firebase.google.com/docs/test-lab)
- [Available Devices](https://firebase.google.com/docs/test-lab/android/available-testing-devices)
- [gcloud CLI Reference](https://cloud.google.com/sdk/gcloud/reference/firebase/test/android/run)
