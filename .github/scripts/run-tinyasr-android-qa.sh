#!/usr/bin/env bash
set -euo pipefail
out="${RUNNER_TEMP:?}/mango-editions"
mkdir -p "$out"
# Separate entry points: standard Dart main excludes GPL ASR imports.
flutter build apk --debug --flavor standard --target lib/main.dart --target-platform android-x64 \
  --dart-define=MANGO_GOOGLE_ANDROID_ENABLED=true
cp build/app/outputs/flutter-apk/app-standard-debug.apk "$out/standard.apk"
standard_defines=$(printf 'MANGO_GOOGLE_ANDROID_ENABLED=true' | base64 -w0)
(cd android && ./gradlew :app:assembleStandardDebugAndroidTest -Ptarget-platform=android-x64 \
  -Ptarget="$PWD/../lib/main.dart" -Pdart-defines="$standard_defines")
cp build/app/outputs/apk/androidTest/standard/debug/app-standard-debug-androidTest.apk "$out/standard-test.apk"
bash .github/scripts/build-tinyasr-android.sh x86_64
flutter build apk --debug --flavor speech --target lib/main_voice.dart --target-platform android-x64 \
  --dart-define=MANGO_ANDROID_SPEECH_FLAVOR=true --dart-define=MANGO_TINYASR_ENABLED=true
cp build/app/outputs/flutter-apk/app-speech-debug.apk "$out/voice.apk"
speech_defines="$(printf 'MANGO_ANDROID_SPEECH_FLAVOR=true' | base64 -w0),$(printf 'MANGO_TINYASR_ENABLED=true' | base64 -w0)"
(cd android && ./gradlew :app:assembleSpeechDebugAndroidTest -Ptarget-platform=android-x64 \
  -Ptarget="$PWD/../lib/main_voice.dart" -Pdart-defines="$speech_defines")
cp build/app/outputs/apk/androidTest/speech/debug/app-speech-debug-androidTest.apk "$out/voice-test.apk"
python3 .github/scripts/verify-android-editions.py "$out/standard.apk" "$out/voice.apk" --abi x86_64
(cd android && ./gradlew :app:dependencies --configuration speechReleaseRuntimeClasspath) > "$out/speech-deps.txt"
if grep -E 'com\.google\.android\.gms:|kotlinx-coroutines-play-services' "$out/speech-deps.txt"; then
  echo "Proprietary Google SDK dependency present in speech flavor";exit 1
fi
python3 .github/scripts/test-android-edition-upgrade.py "$out/standard.apk" "$out/voice.apk" "$out/standard-test.apk" "$out/voice-test.apk" "$out/fixture.wav"
# Use the exact libtinyasr.so extracted from the tested APK and the actual
# Android bridge's WAV from the synthetic recorded fixture.
unzip -p "$out/voice.apk" lib/x86_64/libtinyasr.so > "$out/libtinyasr.so"
cmp "$out/libtinyasr.so" build/tinyasr-android/jniLibs/x86_64/libtinyasr.so || {
  echo "Packaged engine differs (possibly stripped); using exact packaged binary for inference"
}
sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:?}}"
ndk="${MANGO_ASR_NDK:-$sdk/ndk/28.2.13676358}"
"$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/x86_64-linux-android28-clang" \
  -O2 -Wall -Wextra -I native/tinyasr/include .github/scripts/tinyasr-android-probe.c \
  -L"$out" -ltinyasr -o "$out/probe"
"$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf" -d "$out/probe" > "$out/probe-dynamic.txt"
grep -E 'NEEDED.*\[libtinyasr\.so\]' "$out/probe-dynamic.txt"
test -f "$RUNNER_TEMP/tinyasr-models/en-ru-uk.tzf"
remote=/data/local/tmp/mango-tinyasr
adb shell mkdir -p "$remote"
adb push "$out/libtinyasr.so" "$out/probe" "$out"/tinyasr-fixture-*.wav \
  "$RUNNER_TEMP/tinyasr-models/en-ru-uk.tzf" "$RUNNER_TEMP/tinyasr-models/silero_vad.onnx" "$remote/"
adb shell chmod 755 "$remote/probe"
for pair in en:english ru:russian uk:ukrainian; do
  code=${pair%:*}; language=${pair#*:}
  adb shell "cd $remote && LD_LIBRARY_PATH=$remote ./probe en-ru-uk.tzf silero_vad.onnx tinyasr-fixture-$language.wav $code" > "$out/recognition-$code.jsonl"
done
python3 - "$out" <<'PYCODE'
import json,re,sys
from pathlib import Path
out=Path(sys.argv[1])
expected={'en': ('tomorrow','project notes','schedule'), 'ru': ('о названии','русский язык'), 'uk': ('світова','книга фактів')}
for code, words in expected.items():
    text=" ".join(i["text"] for line in (out/f"recognition-{code}.jsonl").read_text().splitlines() if line.strip() for i in json.loads(line))
    normalized=re.sub(r'[^\w ]','',text.lower())
    if not all(word in normalized for word in words):
        raise ValueError(f'The real packaged ASR engine did not recognize the {code} fixture')
    print(f'Real packaged TinyASR library: offline {code} fixture recognition passed.')
PYCODE
adb shell rm -rf "$remote"
