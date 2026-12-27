param([string]$AndroidSdk=$env:ANDROID_HOME)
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
& "$sdk\bin\flutter.bat" build apk --release --target-platform android-arm64 @driveDefines
if($LASTEXITCODE -ne 0){throw 'Android APK compilation failed.'}
Write-Output "Built APK: $PSScriptRoot\build\app\outputs\flutter-apk\app-release.apk"
