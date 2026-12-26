#!/usr/bin/env bash
set -euo pipefail

flutter build apk --debug --target-platform android-x64
if [[ "${MANGO_TEST_UPGRADE:-false}" == "true" ]]; then
  python3 .github/scripts/test-android-upgrade.py \
    "$RUNNER_TEMP/mango-previous-debug-x64.apk" build/app/outputs/flutter-apk/app-debug.apk
fi
# The synthetic AppWidgetHost integration test binds the real provider.
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell appwidget grantbind --package studio.folio.app --user 0
adb shell am force-stop studio.folio.app
cd android
chmod +x gradlew
./gradlew connectedDebugAndroidTest -Ptarget-platform=android-x64

cd ..
mkdir -p build/widget-previews
for widget in quick-actions pinned-note checklist; do
  adb exec-out run-as studio.folio.app cat "files/widget-qa/$widget.png" > "build/widget-previews/$widget.png"
  test -s "build/widget-previews/$widget.png"
done
