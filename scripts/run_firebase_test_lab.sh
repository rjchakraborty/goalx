#!/bin/bash

# Firebase Test Lab Automation Script for GoalX
# This script builds the app and test APKs, then pushes them to Firebase Test Lab

set -e  # Exit on error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Function to print colored output
print_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Configuration
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TIMEOUT="${TIMEOUT:-45m}"
DEVICE_MODEL="${DEVICE_MODEL:-Pixel2.arm,version=30,locale=en,orientation=portrait}"
TEST_TARGET="${TEST_TARGET:-integration_test/app_test.dart}"

print_info "Starting Firebase Test Lab build and push..."
print_info "Project root: $PROJECT_ROOT"
print_info "Test target: $TEST_TARGET"
print_info "Timeout: $TIMEOUT"

if [[ "$TEST_TARGET" == "integration_test/app_test.dart" && "$TIMEOUT" =~ ^([0-9]+)m$ ]]; then
    timeout_minutes="${BASH_REMATCH[1]}"
    if (( timeout_minutes < 30 )); then
        print_warning "Timeout <$timeout_minutes>m is too low for the full comprehensive suite and can produce 0 test cases in Firebase Test Lab."
        print_warning "Use TIMEOUT=45m (or higher) for integration_test/app_test.dart."
    fi
fi

# Check if gcloud is installed
if ! command -v gcloud &> /dev/null; then
    print_error "gcloud CLI is not installed!"
    print_error "Install it from: https://cloud.google.com/sdk/docs/install"
    exit 1
fi

# Check if Firebase project is configured
FIREBASE_PROJECT=$(gcloud config get-value project 2>/dev/null)
if [ -z "$FIREBASE_PROJECT" ]; then
    print_error "No Firebase project configured!"
    print_error "Run: gcloud config set project YOUR_PROJECT_ID"
    exit 1
fi

print_info "Using Firebase project: $FIREBASE_PROJECT"

# Navigate to project root
cd "$PROJECT_ROOT"

# Clean previous builds (optional, comment out if you want faster builds)
print_info "Cleaning previous builds..."
flutter clean
flutter pub get

# Step 1: Build the app APK
print_info "Step 1/3: Building app debug APK..."
pushd android > /dev/null
./gradlew app:assembleDebug -Ptarget="$TEST_TARGET"
if [ $? -ne 0 ]; then
    print_error "Failed to build app debug APK"
    popd > /dev/null
    exit 1
fi
popd > /dev/null
print_success "App debug APK built successfully"

# Step 2: Build the test APK
print_info "Step 2/3: Building androidTest APK..."
pushd android > /dev/null
./gradlew app:assembleAndroidTest
if [ $? -ne 0 ]; then
    print_error "Failed to build androidTest APK"
    popd > /dev/null
    exit 1
fi
popd > /dev/null
print_success "AndroidTest APK built successfully"

# Verify APKs exist
APP_APK="$PROJECT_ROOT/build/app/outputs/apk/debug/app-debug.apk"
TEST_APK="$PROJECT_ROOT/build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk"

if [ ! -f "$APP_APK" ]; then
    print_error "App APK not found at: $APP_APK"
    exit 1
fi

if [ ! -f "$TEST_APK" ]; then
    print_error "Test APK not found at: $TEST_APK"
    exit 1
fi

print_success "Both APKs verified"
print_info "App APK: $APP_APK"
print_info "Test APK: $TEST_APK"

# Step 3: Push to Firebase Test Lab
print_info "Step 3/3: Pushing to Firebase Test Lab..."
print_info "Device: $DEVICE_MODEL"

gcloud firebase test android run \
    --type instrumentation \
    --app "$APP_APK" \
    --test "$TEST_APK" \
    --device model=$(echo $DEVICE_MODEL | cut -d',' -f1 | cut -d'=' -f2),version=$(echo $DEVICE_MODEL | cut -d',' -f2 | cut -d'=' -f2),locale=$(echo $DEVICE_MODEL | cut -d',' -f3 | cut -d'=' -f2),orientation=$(echo $DEVICE_MODEL | cut -d',' -f4 | cut -d'=' -f2) \
    --timeout "$TIMEOUT" \
    --results-bucket=gs://"$FIREBASE_PROJECT"_test_results \
    --results-dir="goalx_integration_tests/$(date +%Y%m%d_%H%M%S)"

if [ $? -ne 0 ]; then
    print_error "Firebase Test Lab execution failed!"
    exit 1
fi

print_success "Tests submitted to Firebase Test Lab successfully!"
print_info "Check results in Firebase Console: https://console.firebase.google.com/project/$FIREBASE_PROJECT/testlab/histories"

exit 0
