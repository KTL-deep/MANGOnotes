#!/usr/bin/env bash
set -euo pipefail
version=${1:?expected version argument}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in 1 2; do
  if flutter build apk --release --flavor speech --target lib/main_voice.dart --target-platform android-arm64 \
      --dart-define=MANGO_ANDROID_SPEECH_FLAVOR=true --dart-define=MANGO_TINYASR_ENABLED=true \
      --dart-define="APP_VERSION=$version" 2>&1 | tee "$log"; then
    test -s build/app/outputs/flutter-apk/app-speech-release.apk
    exit 0
  fi
  if [[ "$attempt" -eq 1 ]] && grep -Eq \
      "Could not (GET|HEAD) 'https://(repo\\.maven\\.apache\\.org|plugins\\.gradle\\.org|dl\\.google\\.com)/[^']+'.*Received status code (429|5[0-9][0-9])" "$log"; then
    echo "::warning::Maven/Gradle dependency download throttled or temporarily unavailable; retrying the same build once."
    sleep 25
  else
    exit 1
  fi
done
