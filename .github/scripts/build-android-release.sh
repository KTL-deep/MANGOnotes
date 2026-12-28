#!/usr/bin/env bash
set -euo pipefail
version=${1:?expected version argument}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in 1 2; do
  if flutter build apk --release --flavor standard --target lib/main.dart --target-platform android-arm64 \
      --dart-define="APP_VERSION=$version" 2>&1 | tee "$log"; then
    cp build/app/outputs/flutter-apk/app-standard-release.apk build/app/outputs/flutter-apk/app-release.apk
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
