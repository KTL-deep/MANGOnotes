param(
  [string]$ReleaseDir='',
  [string]$ZipName='MANGOnotes-Windows-x64-portable.zip'
)
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
$sdk=Join-Path $PSScriptRoot 'toolchain\flutter'
if(!(Test-Path $sdk)){if($env:FLUTTER_ROOT){$sdk=$env:FLUTTER_ROOT}else{throw 'Set FLUTTER_ROOT to a Flutter SDK.'}}
if(!$ReleaseDir){$ReleaseDir=Join-Path $PSScriptRoot 'build\windows\x64\runner\Release'}
if(!(Test-Path "$ReleaseDir\MANGOnotes.dll")){throw "Missing $ReleaseDir\MANGOnotes.dll. Run build-windows.ps1 first."}
$package="$PSScriptRoot\packages\MANGOnotes-Windows"
if(Test-Path $package){Remove-Item $package -Recurse -Force}
New-Item -ItemType Directory -Force $package | Out-Null
Copy-Item "$ReleaseDir\*" $package -Recurse -Force
Get-ChildItem -Path $package -Filter 'Folio.*' -File -ErrorAction SilentlyContinue | Remove-Item -Force
# Include the installed Microsoft desktop runtime, so the person does not need
# to install a development kit or a separate runtime to launch the app.
$dotnet=(Get-Command dotnet).Source
$runtime=Split-Path $dotnet
$desktopShared=Join-Path $runtime 'shared\Microsoft.WindowsDesktop.App'
$version=(Get-ChildItem -Path $desktopShared -Directory | Where-Object { $_.Name -like '10.*' } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
if(!$version){throw "Could not find a .NET 10 WindowsDesktop runtime under $desktopShared."}
New-Item -ItemType Directory -Force "$package\runtime\host\fxr\$version","$package\runtime\shared\Microsoft.NETCore.App\$version","$package\runtime\shared\Microsoft.WindowsDesktop.App\$version" | Out-Null
Copy-Item $dotnet "$package\runtime"
Copy-Item "$runtime\host\fxr\$version\*" "$package\runtime\host\fxr\$version" -Recurse -Force
Copy-Item "$runtime\shared\Microsoft.NETCore.App\$version\*" "$package\runtime\shared\Microsoft.NETCore.App\$version" -Recurse -Force
Copy-Item "$runtime\shared\Microsoft.WindowsDesktop.App\$version\*" "$package\runtime\shared\Microsoft.WindowsDesktop.App\$version" -Recurse -Force
$rust="$env:USERPROFILE\.rustup\toolchains\stable-x86_64-pc-windows-msvc"
if(!(Test-Path "$rust\bin\rustc.exe")){
  $rustcCmd=Get-Command rustc -ErrorAction SilentlyContinue
  if(!$rustcCmd){throw 'Rust toolchain (stable-x86_64-pc-windows-msvc) is required to build the portable launcher.'}
  $rust=(& $rustcCmd.Source --print sysroot).Trim()
}
$linker="$rust\lib\rustlib\x86_64-pc-windows-msvc\bin\rust-lld.exe"
$kitsRoot='C:\Program Files (x86)\Windows Kits\10\Lib'
$kitVersion=(Get-ChildItem -Path $kitsRoot -Directory | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
if(!$kitVersion){throw "Windows 10 SDK libraries not found under $kitsRoot."}
$kit=Join-Path $kitsRoot $kitVersion
& "$rust\bin\rustc.exe" windows\launcher.rs --edition 2021 -O -C panic=abort -C "linker=$linker" -C link-arg=/entry:mainCRTStartup -C link-arg=/nodefaultlib:msvcrt -L "native=$kit\um\x64" -L "native=$kit\ucrt\x64" -l ucrt -o "$package\MANGOnotes.exe"
if($LASTEXITCODE -ne 0){throw 'Portable launcher compilation failed.'}
[IO.File]::WriteAllText("$package\portable.mode", "")
Copy-Item README.md "$package\Read me.txt"
foreach($notice in @('LICENSE.txt','ThirdPartyNotices.txt')){if(Test-Path "$runtime\$notice"){Copy-Item "$runtime\$notice" "$package\runtime"}}
$flutterLicense=Join-Path $sdk 'bin\cache\artifacts\engine\windows-x64-release\license.windows_flutter.md'
if(Test-Path $flutterLicense){Copy-Item $flutterLicense "$package\Flutter-license.md"}
foreach($dll in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')){if(Test-Path "$env:WINDIR\System32\$dll"){Copy-Item "$env:WINDIR\System32\$dll" $package}}
if(Test-Path "packages\$ZipName"){Remove-Item "packages\$ZipName" -Force}
Compress-Archive -Path $package -DestinationPath "packages\$ZipName" -Force
Write-Output "Portable Windows package created: packages\$ZipName"
