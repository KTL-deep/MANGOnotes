param([Parameter(Mandatory=$true)][string]$FlutterSdk,
      [Parameter(Mandatory=$true)][string]$Output)
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$folder=Join-Path $Output 'licenses'
New-Item -ItemType Directory -Force $folder | Out-Null
$cfg=Join-Path $root '.dart_tool/package_config.json'
$base=[Uri]::new((Resolve-Path $cfg).Path)
$packages=(Get-Content $cfg -Raw | ConvertFrom-Json).packages
foreach($package in $packages){
  if($package.name -eq 'folio'){continue}
  $uri=[Uri]::new($base,[string]$package.rootUri)
  if(!$uri.IsFile){throw "Non-local package license source: $($package.name)"}
  $path=$uri.LocalPath
  $dest=Join-Path $folder ("dart-" + $package.name)
  New-Item -ItemType Directory -Force $dest | Out-Null
  $notices=@(Get-ChildItem -LiteralPath $path -File | Where-Object {
    $_.Name -match '^(LICENSE|LICENCE|COPYING|NOTICE|THIRD[-_ ]?PARTY[-_ ]?NOTICES)(\..+)?$'
  })
  if(!$notices){
    if($package.name -in @('flutter','flutter_test','flutter_localizations')){
      Copy-Item (Join-Path $FlutterSdk 'LICENSE') $dest -Force
      continue
    }
    throw "Missing locked package license for $($package.name)"
  }
  $notices | ForEach-Object { Copy-Item -LiteralPath $_.FullName $dest -Force }
}
if(!(Test-Path (Join-Path $folder 'dart-sky_engine/LICENSE'))){
  throw 'Flutter engine/third-party notices missing (sky_engine/LICENSE).'
}
Copy-Item (Join-Path $root 'LICENSE') (Join-Path $folder 'Mango-MIT.txt') -Force
Copy-Item (Join-Path $root 'native/tinyasr/LICENSE') (Join-Path $folder 'TinyASR-GPLv3.txt') -Force
Copy-Item (Join-Path $root 'native/tinyasr/SILERO-LICENSE.txt') (Join-Path $folder 'Silero-VAD-MIT.txt') -Force
Copy-Item (Join-Path $root 'native/tinyasr/notices/Rust-*') $folder -Force
Copy-Item (Join-Path $root 'native/tinyasr/ORIGIN.md') (Join-Path $folder 'TinyASR-Origin.md') -Force
Copy-Item (Join-Path $root 'docs/tinyasr.md') (Join-Path $folder 'TinyASR-NOTICE.md') -Force
Copy-Item (Join-Path $root 'pubspec.lock') (Join-Path $folder 'pubspec.lock') -Force
$revisionFile=Join-Path $FlutterSdk 'bin/internal/engine.version'
$engine=if(Test-Path $revisionFile){(Get-Content $revisionFile -Raw).Trim()}else{'see Flutter version metadata'}
$commit=(& git -C $root rev-parse HEAD).Trim()
@"
Corresponding Mango source: https://github.com/KTL-deep/MANGOnotes/tree/$commit
Flutter SDK: 3.44.1 https://github.com/flutter/flutter/tree/3.44.1
Flutter engine revision: $engine
TinyASR source: https://github.com/dkaraush/tinyasr/tree/39021c5372df3d311c9968583c60331e03ab097b
Exact dependency versions and archive hashes: pubspec.lock
"@ | Set-Content (Join-Path $folder 'source-provenance.txt') -Encoding UTF8
