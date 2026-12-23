#!/bin/bash

# Quick Firebase Test Lab Script - Minimal version without cleaning
# Use this for faster iterations when you know your build is up-to-date

set -e

# Colors
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}[INFO]${NC} Quick Firebase Test Lab push (no clean)..."

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

# Build without cleaning
echo -e "${BLUE}[INFO]${NC} Building APKs..."
pushd android > /dev/null
./gradlew app:assembleAndroidTest
./gradlew app:assembleDebug -Ptarget="${TEST_TARGET:-integration_test/app_test.dart}"
popd > /dev/null

# Push to Firebase
echo -e "${BLUE}[INFO]${NC} Pushing to Firebase Test Lab..."
gcloud firebase test android run \
    --type instrumentation \
    --app build/app/outputs/apk/debug/app-debug.apk \
    --test build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk \
    --timeout "${TIMEOUT:-45m}"

echo -e "${GREEN}[SUCCESS]${NC} Done!"
