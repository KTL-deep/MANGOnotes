#!/usr/bin/env bash
set -euo pipefail

flutter build apk --debug --target-platform android-x64
if [[ "${MANGO_TEST_UPGRADE:-false}" == "true" ]]; then
  python3 .github/scripts/test-android-upgrade.py \
    "$RUNNER_TEMP/mango-previous-debug-x64.apk" build/app/outputs/flutter-apk/app-debug.apk
fi
cd android
chmod +x gradlew
./gradlew connectedDebugAndroidTest -Ptarget-platform=android-x64
