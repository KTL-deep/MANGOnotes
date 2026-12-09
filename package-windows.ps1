param(
  [string]$ReleaseDir='',
  [string]$ZipName='Folio-Windows-x64.zip'
)
$ErrorActionPreference='Stop'
Set-Location $PSScriptRoot
if(!$ReleaseDir){$ReleaseDir=Join-Path $PSScriptRoot 'build\windows\x64\runner\Release'}
$package="$PSScriptRoot\packages\Folio-Windows"
if(Test-Path $package){Remove-Item $package -Recurse -Force}
New-Item -ItemType Directory -Force $package | Out-Null
Copy-Item "$ReleaseDir\*" $package -Recurse -Force
# Include the installed Microsoft desktop runtime, so the person does not need
# to install a development kit or a separate runtime to launch the app.
$dotnet=(Get-Command dotnet).Source
$runtime=Split-Path $dotnet
$version='10.0.12'
New-Item -ItemType Directory -Force "$package\runtime\host\fxr\$version","$package\runtime\shared\Microsoft.NETCore.App\$version","$package\runtime\shared\Microsoft.WindowsDesktop.App\$version" | Out-Null
Copy-Item $dotnet "$package\runtime"
Copy-Item "$runtime\host\fxr\$version\*" "$package\runtime\host\fxr\$version" -Recurse -Force
Copy-Item "$runtime\shared\Microsoft.NETCore.App\$version\*" "$package\runtime\shared\Microsoft.NETCore.App\$version" -Recurse -Force
Copy-Item "$runtime\shared\Microsoft.WindowsDesktop.App\$version\*" "$package\runtime\shared\Microsoft.WindowsDesktop.App\$version" -Recurse -Force
$rust="$env:USERPROFILE\.rustup\toolchains\stable-x86_64-pc-windows-msvc"
$linker="$rust\lib\rustlib\x86_64-pc-windows-msvc\bin\rust-lld.exe"
$kit='C:\Program Files (x86)\Windows Kits\10\Lib\10.0.28000.0'
& "$rust\bin\rustc.exe" windows\launcher.rs --edition 2021 -O -C panic=abort -C "linker=$linker" -C link-arg=/entry:mainCRTStartup -C link-arg=/nodefaultlib:msvcrt -L "native=$kit\um\x64" -L "native=$kit\ucrt\x64" -l ucrt -o "$package\Folio.exe"
if($LASTEXITCODE -ne 0){throw 'Portable launcher compilation failed.'}
Copy-Item README.md "$package\Read me.txt"
Copy-Item "$runtime\LICENSE.txt","$runtime\ThirdPartyNotices.txt" "$package\runtime"
Copy-Item toolchain\flutter\bin\cache\artifacts\engine\windows-x64-release\license.windows_flutter.md "$package\Flutter-license.md"
foreach($dll in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')){if(Test-Path "$env:WINDIR\System32\$dll"){Copy-Item "$env:WINDIR\System32\$dll" $package}}
Compress-Archive -Path $package -DestinationPath "packages\$ZipName" -Force
Write-Output "Portable Windows package created: packages\$ZipName"
