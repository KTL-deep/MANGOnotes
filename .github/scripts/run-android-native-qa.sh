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
  adb pull "/data/local/tmp/mango-widget-$widget.png" "build/widget-previews/$widget.png"
done
python3 - <<'PYPNG'
from pathlib import Path
import struct
for p in Path("build/widget-previews").glob("*.png"):
    data = p.read_bytes()
    assert len(data) > 100 and data[:8] == b"\x89PNG\r\n\x1a\n", f"Not a PNG: {p}"
    width,height = struct.unpack(">II", data[16:24])
    assert width > 0 and height > 0, f"Invalid screenshot dimensions: {p}"
    print(f"{p.name}: {width}x{height}, {len(data)} bytes")
PYPNG
