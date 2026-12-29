#!/usr/bin/env bash
set -euo pipefail

export MANGO_LOCAL_DEBUG_SIGNING=true
if [[ ! -s build/tinyasr-android/jniLibs/x86_64/libtinyasr.so ]]; then
  bash .github/scripts/build-tinyasr-android.sh x86_64
fi
flutter build apk --debug --flavor speech --target lib/main_voice.dart --target-platform android-x64 \
  --dart-define=MANGO_ANDROID_SPEECH_FLAVOR=true --dart-define=MANGO_TINYASR_ENABLED=true
cp build/app/outputs/flutter-apk/app-speech-debug.apk build/app/outputs/flutter-apk/app-debug.apk
# Use the actual Gradle speechDebug signing store; emulator runner HOME may
# differ from Java/AGP's Android user home. Never guess or replace this signer.
mkdir -p build/app/generated
(cd android && chmod +x gradlew && ./gradlew :app:signingReport --console=plain) > build/app/generated/androidUpdateSigningReport.txt
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:?}}"
if [[ ! -x "$sdk/build-tools/35.0.0/apksigner" || ! -x "$sdk/build-tools/35.0.0/aapt" || ! -x "$sdk/build-tools/35.0.0/aapt2" ]]; then
  "$sdk/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$sdk" 'build-tools;35.0.0'
fi
python3 .github/scripts/test-android-update-signer-parser.py
python3 .github/scripts/generate-android-update-fixtures.py \
  --sdk "$sdk" --output build/app/generated/androidUpdateFixtures \
  --signing-report build/app/generated/androidUpdateSigningReport.txt \
  --app-apk build/app/outputs/flutter-apk/app-debug.apk
speech_defines="$(printf 'MANGO_ANDROID_SPEECH_FLAVOR=true' | base64 -w0),$(printf 'MANGO_TINYASR_ENABLED=true' | base64 -w0)"
if [[ "${MANGO_TEST_UPGRADE:-false}" == "true" ]]; then
  # The test-only APK can instrument both previous and candidate debug apps.
  (cd android && chmod +x gradlew && ./gradlew :app:assembleSpeechDebugAndroidTest -Ptarget-platform=android-x64 \
    -Ptarget="$PWD/../lib/main_voice.dart" -Pdart-defines="$speech_defines")
  python3 .github/scripts/test-android-upgrade.py \
    "$RUNNER_TEMP/mango-previous-debug-x64.apk" build/app/outputs/flutter-apk/app-debug.apk \
    build/app/outputs/apk/androidTest/speech/debug/app-speech-debug-androidTest.apk
fi
# The synthetic AppWidgetHost integration test binds the real provider.
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell appwidget grantbind --package studio.folio.app --user 0
adb shell am force-stop studio.folio.app
cd android
chmod +x gradlew
./gradlew connectedSpeechDebugAndroidTest -Ptarget-platform=android-x64 \
    -Ptarget="$PWD/../lib/main_voice.dart" -Pdart-defines="$speech_defines"

