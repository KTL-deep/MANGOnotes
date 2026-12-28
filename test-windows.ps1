param([string]$RunName=('qa-'+(Get-Date -Format 'yyyyMMdd-HHmmss')))
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
$sdk=Join-Path $PSScriptRoot 'toolchain\flutter'
if(!(Test-Path $sdk)){$sdk=$env:FLUTTER_ROOT}
$engine="$sdk\bin\cache\artifacts\engine"
$bundle="$PSScriptRoot\build\qa"
$runner="$PSScriptRoot\build\qa-runner"
New-Item -ItemType Directory -Force "$bundle\data\flutter_assets\fonts","$runner\data\flutter_assets\fonts" | Out-Null

# 1. Compile production app (used by secondary windows opened during QA)
'' | & "$sdk\bin\cache\dart-sdk\bin\dartaotruntime.exe" "$sdk\bin\cache\dart-sdk\bin\snapshots\frontend_server_aot.dart.snapshot" --sdk-root "$engine/common/flutter_patched_sdk_product/" --target=flutter --aot --tfa --packages=.dart_tool/package_config.json --output-dill=build/app.dill '-Ddart.vm.product=true' --verbosity=error lib/main.dart *> build\compile.log
if($LASTEXITCODE -ne 0 -or !(Test-Path build/app.dill)){throw 'App Flutter frontend failed. See build/compile.log.'}
if(Select-String -Path build\compile.log -Pattern 'Error:'){Get-Content build\compile.log | Select-String 'Error:' -Context 0,3;throw 'App Flutter compilation failed.'}
& "$engine\windows-x64-release\gen_snapshot.exe" --deterministic --snapshot_kind=app-aot-elf "--elf=$runner\data\app.so" build\app.dill
if($LASTEXITCODE -ne 0){throw 'App AOT compilation failed.'}

# 2. Compile QA test runner entrypoint
'' | & "$sdk\bin\cache\dart-sdk\bin\dartaotruntime.exe" "$sdk\bin\cache\dart-sdk\bin\snapshots\frontend_server_aot.dart.snapshot" --sdk-root "$engine/common/flutter_patched_sdk_product/" --target=flutter --aot --tfa --packages=.dart_tool/package_config.json --output-dill=build/qa.dill '-Ddart.vm.product=true' --verbosity=error test/native_checks.dart *> build\qa-compile.log
if($LASTEXITCODE -ne 0 -or !(Test-Path build/qa.dill)){throw 'QA Flutter frontend failed. See build/qa-compile.log.'}
if(Select-String -Path build\qa-compile.log -Pattern 'Error:'){Get-Content build\qa-compile.log | Select-String 'Error:' -Context 0,3;throw 'QA Flutter compilation failed.'}
& "$engine\windows-x64-release\gen_snapshot.exe" --deterministic --snapshot_kind=app-aot-elf "--elf=$bundle\data\app.so" build\qa.dill
if($LASTEXITCODE -ne 0){throw 'QA AOT compilation failed.'}

# 3. Compile fresh Windows C# host into isolated build\qa-runner
dotnet build windows\Folio.csproj -c Release -o $runner --ignore-failed-sources -p:NuGetAudit=false
if($LASTEXITCODE -ne 0){throw 'QA Windows host compilation failed.'}
Copy-Item "$engine\windows-x64-release\flutter_windows.dll" $runner -Force
Copy-Item "$engine\windows-x64\icudtl.dat" "$runner\data" -Force
Copy-Item "$sdk\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf" "$runner\data\flutter_assets\fonts" -Force
New-Item -ItemType Directory -Force "$runner\data\flutter_assets\assets\pdf_fonts" | Out-Null
Copy-Item "$PSScriptRoot\assets\pdf_fonts\*" "$runner\data\flutter_assets\assets\pdf_fonts" -Recurse -Force
New-Item -ItemType Directory -Force "$runner\data\flutter_assets\android\app\src\main\res\mipmap-xxxhdpi" | Out-Null
Copy-Item "$PSScriptRoot\android\app\src\main\res\mipmap-xxxhdpi\ic_launcher.png" "$runner\data\flutter_assets\android\app\src\main\res\mipmap-xxxhdpi\ic_launcher.png" -Force
[IO.File]::WriteAllText("$runner\data\flutter_assets\FontManifest.json", '[{"family":"MaterialIcons","fonts":[{"asset":"fonts/MaterialIcons-Regular.otf"}]}]')
[IO.File]::WriteAllBytes("$runner\data\flutter_assets\AssetManifest.bin", [byte[]](13,0))
Copy-Item "$runner\data\flutter_assets\*" "$bundle\data\flutter_assets" -Recurse -Force
Copy-Item "$runner\data\icudtl.dat" "$bundle\data" -Force

if($env:MANGO_TINYASR_QA -ceq "true"){
  cargo +1.91.1 build --manifest-path native/tinyasr/Cargo.toml --release --features c-api --locked
  if($LASTEXITCODE -ne 0){throw 'TinyASR QA engine build failed.'}
  Copy-Item "$PSScriptRoot\native\tinyasr\target\release\tinyasr.dll" $runner -Force
}
# 4. Run real native Windows Flutter checks
$resultDir="$PSScriptRoot\shots\$RunName"
if(Test-Path "$resultDir\library"){Remove-Item "$resultDir\library" -Recurse -Force}
if(Test-Path "$resultDir\results.json"){Remove-Item "$resultDir\results.json" -Force}
New-Item -ItemType Directory -Force $resultDir | Out-Null
$p=Start-Process -FilePath "$runner\MANGOnotes.exe" -ArgumentList @('--bundle',('"'+$bundle+'"'),'--data-dir',('"'+$resultDir+'\library"'),'--screenshot',('"'+$resultDir+'\unused.png"'),'--qa') -WindowStyle Hidden -PassThru
if(!$p.WaitForExit(360000)){try{$p.Kill()}catch{};throw 'QA did not finish within 360 seconds.'}
if($p.ExitCode -ne 0){throw "QA runner exited with code $($p.ExitCode)."}
if(!(Test-Path "$resultDir\results.json")){throw 'QA runner did not produce results.json.'}
$result=Get-Content "$resultDir\results.json" -Raw | ConvertFrom-Json
Write-Output "$($result.passed.Count) checks passed."
if($result.failed.Count -gt 0){$result.failed;throw 'QA failed.'}
if($result.flutterErrors.Count -gt 0){$result.flutterErrors;throw 'Flutter reported an error.'}
Write-Output "Verified. Evidence: $resultDir"
