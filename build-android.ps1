param([string]$AndroidSdk=$env:ANDROID_HOME,[ValidateSet('Standard','Voice')][string]$Edition='Standard')
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
$sdk=Join-Path $PSScriptRoot 'toolchain\flutter'
if($env:FLUTTER_ROOT){$sdk=$env:FLUTTER_ROOT}
if(!$AndroidSdk){$AndroidSdk=Join-Path $env:LOCALAPPDATA 'Android\Sdk'}
if(!(Test-Path "$AndroidSdk\platforms") -or !(Test-Path "$AndroidSdk\build-tools")){
  throw "Android APK blocked: $AndroidSdk has no Android platforms/build-tools. Install an Android SDK, accept its licenses, then pass -AndroidSdk <path>. See README.md."
}
if(!(Test-Path "$sdk\.git")){
  throw 'Android APK requires a complete Flutter SDK checkout. Set FLUTTER_ROOT to a complete Flutter 3.44.1 SDK; the copied workspace compiler supports the direct Windows build only.'
}
$env:ANDROID_HOME=$AndroidSdk
$env:ANDROID_SDK_ROOT=$AndroidSdk
$driveDefines = @()
if($env:MANGO_GOOGLE_ANDROID_ENABLED -ceq "true"){$driveDefines += "--dart-define=MANGO_GOOGLE_ANDROID_ENABLED=true"}
if($env:MANGO_GOOGLE_DRIVE_QA -ceq "true"){$driveDefines += "--dart-define=MANGO_GOOGLE_DRIVE_QA=true"}
if($Edition -eq 'Voice'){
  if($env:MANGO_GOOGLE_DRIVE_QA -ceq 'true'){throw 'Voice is incompatible with Google Drive QA.'}
  $ndk=$env:MANGO_ASR_NDK
  if(!$ndk){$ndk=Join-Path $AndroidSdk 'ndk\28.2.13676358'}
  $clang=Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android28-clang.cmd'
  if(!(Test-Path $clang)){throw 'Install pinned Android NDK 28.2.13676358 and Rust 1.91.1 with aarch64-linux-android target.'}
  $env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=$clang
  $env:RUSTFLAGS='-Clink-arg=-Wl,-z,max-page-size=16384'
  $env:CARGO_TARGET_DIR=Join-Path $PSScriptRoot 'build\tinyasr-android\cargo'
  cargo +1.91.1 build --locked --release --features c-api --manifest-path native/tinyasr/Cargo.toml --target aarch64-linux-android
  if($LASTEXITCODE -ne 0){throw 'TinyASR compilation failed.'}
  $jni=Join-Path $PSScriptRoot 'build\tinyasr-android\jniLibs\arm64-v8a'
  New-Item -ItemType Directory -Force $jni | Out-Null
  Copy-Item "$env:CARGO_TARGET_DIR\aarch64-linux-android\release\libtinyasr.so" $jni
  & "$sdk\bin\flutter.bat" build apk --release --flavor speech --target lib/main_voice.dart --target-platform android-arm64 --dart-define=MANGO_ANDROID_SPEECH_FLAVOR=true --dart-define=MANGO_TINYASR_ENABLED=true
  $asset='app-speech-release.apk'
}else{
  & "$sdk\bin\flutter.bat" build apk --release --flavor standard --target lib/main.dart --target-platform android-arm64 @driveDefines
  $asset='app-standard-release.apk'
}
if($LASTEXITCODE -ne 0){throw 'Android APK compilation failed.'}
Write-Output "Built APK: $PSScriptRoot\build\app\outputs\flutter-apk\$asset"
