param([switch]$SkipCompile, [string]$OutDir='')
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
$sdk=Join-Path $PSScriptRoot 'toolchain\flutter'
if(!(Test-Path $sdk)){if($env:FLUTTER_ROOT){$sdk=$env:FLUTTER_ROOT}else{throw 'Set FLUTTER_ROOT to a Flutter 3.44 SDK.'}}
$engine=Join-Path $sdk 'bin\cache\artifacts\engine'
$out=if($OutDir){[IO.Path]::GetFullPath($OutDir)}else{Join-Path $PSScriptRoot 'build\windows\x64\runner\Release'}
$assets=Join-Path $out 'data\flutter_assets'
New-Item -ItemType Directory -Force "$assets\fonts" | Out-Null
Get-ChildItem -Path $out -Filter 'Folio.*' -File -ErrorAction SilentlyContinue | Remove-Item -Force
if(!$SkipCompile){
  $appVer = '1.2.9'
  $pubLine = Select-String -Path 'pubspec.yaml' -Pattern '^version:\s*([^\s+]+)' | Select-Object -First 1
  if($pubLine){$appVer = $pubLine.Matches[0].Groups[1].Value}
  # Native OAuth's installed-client credential is compiled only from the
  # protected build environment. It is not a confidential server/user secret:
  # installed binaries are inspectable. Do not copy it to logs/the source.
  $driveDefines = @()
  if($env:MANGO_TINYASR_ENABLED -ceq "true"){$driveDefines += "-DMANGO_TINYASR_ENABLED=true"}
  $desktopCredential = [string]$env:MANGO_GOOGLE_DESKTOP_CLIENT_SECRET
  $credentialBuild = ![string]::IsNullOrEmpty($desktopCredential)
  if($env:MANGO_GOOGLE_DRIVE_QA -ceq "true"){$driveDefines += "-DMANGO_GOOGLE_DRIVE_QA=true"}
  if($env:MANGO_GOOGLE_DESKTOP_CLIENT_ID){
    if($env:MANGO_GOOGLE_DESKTOP_CLIENT_ID -cnotmatch "^[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"){throw "Invalid public Google desktop client ID."}
    $driveDefines += "-DMANGO_GOOGLE_DESKTOP_CLIENT_ID=$env:MANGO_GOOGLE_DESKTOP_CLIENT_ID"
  }
  if($credentialBuild){
    if(!$env:MANGO_GOOGLE_DESKTOP_CLIENT_ID -or $desktopCredential -cnotmatch "^[A-Za-z0-9._~-]{8,512}$"){throw 'Invalid protected Google Desktop build configuration.'}
    $driveDefines += "-DMANGO_GOOGLE_DESKTOP_CLIENT_SECRET=$desktopCredential"
  }
  $entrypoint = if($env:MANGO_TINYASR_ENABLED -ceq "true"){"lib/main_voice.dart"}else{"lib/main.dart"}
  $compileLog = 'build\compile.log'
  $snapshotLog = 'build\snapshot.log'
  try {
    # Never accept a stale intermediate if this frontend invocation fails.
    Remove-Item -LiteralPath 'build/app.dill' -Force -ErrorAction SilentlyContinue
    '' | & "$sdk\bin\cache\dart-sdk\bin\dartaotruntime.exe" "$sdk\bin\cache\dart-sdk\bin\snapshots\frontend_server_aot.dart.snapshot" --sdk-root "$engine/common/flutter_patched_sdk_product/" --target=flutter --aot --tfa --packages=.dart_tool/package_config.json --output-dill=build/app.dill '-Ddart.vm.product=true' "-DAPP_VERSION=$appVer" @driveDefines --verbosity=error $entrypoint *> $compileLog
    if($LASTEXITCODE -ne 0 -or !(Test-Path build/app.dill)){throw $(if($credentialBuild){'Flutter frontend failed in credential build.'}else{'Flutter frontend failed. See build/compile.log.'})}
    if(Select-String -Path $compileLog -Pattern 'Error:'){
      if(!$credentialBuild){Get-Content $compileLog | Select-String 'Error:' -Context 0,3}
      throw 'Flutter compilation failed.'
    }
    if($credentialBuild){
      & "$engine\windows-x64-release\gen_snapshot.exe" --deterministic --snapshot_kind=app-aot-elf "--elf=$out\data\app.so" build/app.dill *> $snapshotLog
    }else{
      & "$engine\windows-x64-release\gen_snapshot.exe" --deterministic --snapshot_kind=app-aot-elf "--elf=$out\data\app.so" build/app.dill
    }
    if($LASTEXITCODE -ne 0){throw 'Flutter AOT compilation failed.'}
  }finally{
    if($credentialBuild){
      # Neither compiler diagnostics nor the kernel intermediate are needed
      # in the package. Discard them even after a failed compilation.
      Remove-Item -LiteralPath $compileLog,$snapshotLog,'build/app.dill' -Force -ErrorAction SilentlyContinue
      Remove-Item Env:MANGO_GOOGLE_DESKTOP_CLIENT_SECRET -ErrorAction SilentlyContinue
      $desktopCredential = $null
      $driveDefines = @()
    }
  }
}
dotnet build windows\Folio.csproj -c Release -o $out --ignore-failed-sources -p:NuGetAudit=false
if($LASTEXITCODE -ne 0){throw 'Windows host compilation failed.'}
function Copy-IfChanged([string]$Source, [string]$Destination) {
  $target = if (Test-Path $Destination -PathType Container) { Join-Path $Destination (Split-Path $Source -Leaf) } else { $Destination }
  if (Test-Path $target) {
    $srcItem = Get-Item $Source
    $dstItem = Get-Item $target
    if ($srcItem.Length -eq $dstItem.Length -and (Get-FileHash $Source -Algorithm SHA256).Hash -eq (Get-FileHash $target -Algorithm SHA256).Hash) {
      return
    }
  }
  Copy-Item $Source $Destination -Force
}
if($env:MANGO_TINYASR_ENABLED -ceq "true"){
  if($SkipCompile){throw 'TinyASR requires a fresh AOT build.'}
  cargo +1.91.1 build --manifest-path native/tinyasr/Cargo.toml --release --features c-api --locked
  if($LASTEXITCODE -ne 0){throw 'TinyASR build failed.'}
  Copy-IfChanged "$PSScriptRoot\native\tinyasr\target\release\tinyasr.dll" $out
  Copy-IfChanged "$PSScriptRoot\native\tinyasr\LICENSE" "$out\LICENSE-TinyASR-GPLv3.txt"
  Copy-IfChanged "$PSScriptRoot\docs\tinyasr.md" "$out\TinyASR-NOTICE.md"
  Copy-IfChanged "$PSScriptRoot\LICENSE" "$out\LICENSE-Mango-MIT.txt"
  & "$PSScriptRoot\.github\scripts\collect-windows-asr-licenses.ps1" -FlutterSdk $sdk -Output $out
}else{
  Remove-Item "$out\tinyasr.dll","$out\LICENSE-TinyASR-GPLv3.txt","$out\TinyASR-NOTICE.md","$out\LICENSE-Mango-MIT.txt" -Force -ErrorAction SilentlyContinue
}
Copy-IfChanged "$engine\windows-x64-release\flutter_windows.dll" $out
Copy-IfChanged "$engine\windows-x64\icudtl.dat" "$out\data"
Copy-IfChanged "$sdk\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf" "$assets\fonts"
New-Item -ItemType Directory -Force "$assets\assets\pdf_fonts" | Out-Null
Copy-Item "$PSScriptRoot\assets\pdf_fonts\*" "$assets\assets\pdf_fonts" -Recurse -Force
New-Item -ItemType Directory -Force "$assets\android\app\src\main\res\mipmap-xxxhdpi" | Out-Null
Copy-Item "$PSScriptRoot\android\app\src\main\res\mipmap-xxxhdpi\ic_launcher.png" "$assets\android\app\src\main\res\mipmap-xxxhdpi\ic_launcher.png" -Force
[IO.File]::WriteAllText("$assets\FontManifest.json", '[{"family":"MaterialIcons","fonts":[{"asset":"fonts/MaterialIcons-Regular.otf"}]}]')
[IO.File]::WriteAllBytes("$assets\AssetManifest.bin", [byte[]](13,0))
Write-Output "Built native Flutter application: $out\MANGOnotes.exe"
