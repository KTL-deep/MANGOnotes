#!/usr/bin/env bash
set -euo pipefail

flutter build apk --debug --target-platform android-x64
if [[ "${MANGO_TEST_UPGRADE:-false}" == "true" ]]; then
  # The test-only APK can instrument both previous and candidate debug apps.
  (cd android && chmod +x gradlew && ./gradlew :app:assembleDebugAndroidTest -Ptarget-platform=android-x64)
  python3 .github/scripts/test-android-upgrade.py \
    "$RUNNER_TEMP/mango-previous-debug-x64.apk" build/app/outputs/flutter-apk/app-debug.apk \
    build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk
fi
# The synthetic AppWidgetHost integration test binds the real provider.
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell appwidget grantbind --package studio.folio.app --user 0
adb shell am force-stop studio.folio.app
cd android
chmod +x gradlew
./gradlew connectedDebugAndroidTest -Ptarget-platform=android-x64

