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
# A distinct icon path avoids stale executable-icon cache entries after a
# branding change. Keep the name stable across app releases; revise it only
# when the approved icon itself changes.
Copy-Item "$PSScriptRoot\windows\app.ico" "$package\MANGOnotes-taskbar-outline-v1.ico" -Force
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
if(Test-Path "$package\tinyasr.dll"){
  $dotnetNotices=@(Get-ChildItem -Path $runtime -File | Where-Object {
    $_.Name -match '^(LICENSE|THIRD[-_ ]?PARTY[-_ ]?NOTICES|ThirdPartyNotices)(\..+)?$'
  })
  if(!$dotnetNotices){throw 'Missing .NET redistribution license notices.'}
  New-Item -ItemType Directory -Force "$package\licenses\dotnet" | Out-Null
  $dotnetNotices | ForEach-Object {Copy-Item -LiteralPath $_.FullName "$package\licenses\dotnet" -Force}
  @"
.NET Runtime $version
https://github.com/dotnet/runtime/tree/v$version
https://github.com/dotnet/wpf/tree/v$version
https://github.com/dotnet/winforms/tree/v$version
"@ | Set-Content "$package\licenses\dotnet\source-provenance.txt" -Encoding UTF8
}

# Root Setup selector must remain byte-identical across compatible generations.
$rust="$env:USERPROFILE\.rustup\toolchains\1.91.1-x86_64-pc-windows-msvc"
if(!(Test-Path "$rust\bin\rustc.exe")){throw 'Pinned Rust 1.91.1 x64 MSVC toolchain is required for the versioned Setup selector.'}
$linker="$rust\lib\rustlib\x86_64-pc-windows-msvc\bin\rust-lld.exe"
$kitsRoot='C:\Program Files (x86)\Windows Kits\10\Lib'
$kitVersion=(Get-ChildItem -Path $kitsRoot -Directory | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1).Name
if(!$kitVersion){throw "Windows 10 SDK libraries not found under $kitsRoot."}
$kit=Join-Path $kitsRoot $kitVersion
function ConvertTo-IconRes([string]$IcoPath, [string]$ResPath) {
  $ico=[IO.File]::ReadAllBytes($IcoPath)
  $count=[BitConverter]::ToUInt16($ico, 4)
  $ms=New-Object IO.MemoryStream
  $bw=New-Object IO.BinaryWriter $ms
  function Write-ResRecord([uint16]$TypeId, [uint16]$NameId, [byte[]]$Data) {
    $bw.Write([uint32]$Data.Length) # DataSize
    $bw.Write([uint32]32)           # HeaderSize
    $bw.Write([uint16]0xFFFF); $bw.Write($TypeId)
    $bw.Write([uint16]0xFFFF); $bw.Write($NameId)
    $bw.Write([uint32]0)            # DataVersion
    $bw.Write([uint16]0x1030)       # MemoryFlags (MOVEABLE|PURE|DISCARDABLE)
    $bw.Write([uint16]0x0409)       # LanguageId (en-US)
    $bw.Write([uint32]0)            # Version
    $bw.Write([uint32]0)            # Characteristics
    $bw.Write($Data)
    $pad=(4 - ($Data.Length % 4)) % 4
    for($p=0;$p -lt $pad;$p++){$bw.Write([byte]0)}
  }
  # Standard 32-byte empty RES header
  $bw.Write([uint32]0); $bw.Write([uint32]32)
  $bw.Write([uint16]0xFFFF); $bw.Write([uint16]0)
  $bw.Write([uint16]0xFFFF); $bw.Write([uint16]0)
  $bw.Write([uint32]0); $bw.Write([uint16]0); $bw.Write([uint16]0)
  $bw.Write([uint32]0); $bw.Write([uint32]0)
  # RT_ICON entries + RT_GROUP_ICON payload
  $grpMs=New-Object IO.MemoryStream
  $grpBw=New-Object IO.BinaryWriter $grpMs
  $grpBw.Write($ico, 0, 6)
  for($i=0; $i -lt $count; $i++) {
    $entryOffset = 6 + $i * 16
    $bytesInRes = [BitConverter]::ToUInt32($ico, $entryOffset + 8)
    $imageOffset = [BitConverter]::ToUInt32($ico, $entryOffset + 12)
    $imgBytes = New-Object byte[] $bytesInRes
    [Array]::Copy($ico, $imageOffset, $imgBytes, 0, $bytesInRes)
    Write-ResRecord 3 ([uint16]($i + 1)) $imgBytes
    $grpBw.Write($ico, $entryOffset, 12)
    $grpBw.Write([uint16]($i + 1))
  }
  Write-ResRecord 14 1 $grpMs.ToArray()
  [IO.File]::WriteAllBytes($ResPath, $ms.ToArray())
}
New-Item -ItemType Directory -Force "$PSScriptRoot\build" | Out-Null
$launcherRes="$PSScriptRoot\build\launcher.res"
ConvertTo-IconRes "$PSScriptRoot\windows\app.ico" $launcherRes
& "$rust\bin\rustc.exe" windows\launcher.rs --edition 2021 -O -C panic=abort -C debuginfo=0 -C strip=symbols -C "linker=$linker" -C link-arg=/DEBUG:NONE -C link-arg=/Brepro -C link-arg=/entry:mainCRTStartup -C link-arg=/nodefaultlib:msvcrt -C "link-arg=$launcherRes" -L "native=$kit\um\x64" -L "native=$kit\ucrt\x64" -l ucrt -o "$package\MANGOnotes.exe"
if($LASTEXITCODE -ne 0){throw 'Portable launcher compilation failed.'}
[IO.File]::WriteAllText("$package\portable.mode", "")
Copy-Item README.md "$package\Read me.txt"
foreach($notice in @('LICENSE.txt','ThirdPartyNotices.txt')){if(Test-Path "$runtime\$notice"){Copy-Item "$runtime\$notice" "$package\runtime"}}
$flutterLicense=Join-Path $sdk 'bin\cache\artifacts\engine\windows-x64-release\license.windows_flutter.md'
if(Test-Path $flutterLicense){Copy-Item $flutterLicense "$package\Flutter-license.md"}
foreach($dll in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')){if(Test-Path "$env:WINDIR\System32\$dll"){Copy-Item "$env:WINDIR\System32\$dll" $package}}
# Produce the inventory after all package and runtime files are finalized.
# Only the trusted release workflow adds the matching detached signature.
if($env:MANGO_SIGNED_UPDATE_INVENTORY -eq 'true'){
  python .github/scripts/sign-update-release.py inventory --directory $package
  if($LASTEXITCODE -ne 0){throw 'Portable update inventory failed.'}
}
# Explicit raw POSIX ZIP paths; Windows PowerShell 5 Compress-Archive writes
# backslashes, which Windows Python normalizes and Linux/native reject.
$archiveArgs=@('--directory',$package,'--output',"$PSScriptRoot\packages\$ZipName")
if($env:MANGO_SIGNED_UPDATE_INVENTORY -eq 'true'){$archiveArgs += '--require-inventory'}
python .github/scripts/package-portable.py @archiveArgs
if($LASTEXITCODE -ne 0){throw 'Portable ZIP creation/verification failed.'}
Write-Output "Portable Windows package created: packages\$ZipName"
