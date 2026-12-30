param([Parameter(Mandatory=$true)][string]$Fixture)
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:MANGO_SYNTHETIC_SETUP_QA -cne '1' -or $env:MANGO_UPDATE_SIGNING_KEY){throw 'Disposable CI-only Setup fixture builder'}
$repo=(Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$commit=(git -C $repo rev-parse HEAD).Trim()
# The production version is not a fixture identity. Read the one exact stable
# version line from the candidate and substitute only that line in each
# detached worktree. Keep both synthetic release identities and codes fixed.
$versionPattern='(?m)^version:[ \t]*(?<version>(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8})\.(?:0|[1-9][0-9]{0,8}))\+(?<code>[1-9][0-9]{0,8})[ \t]*(?=\r?$)'
$baseText=[IO.File]::ReadAllText((Join-Path $repo 'pubspec.yaml'))
$baseVersions=[regex]::Matches($baseText,$versionPattern)
if($baseVersions.Count -ne 1 -or [regex]::Matches($baseText,'(?m)^version[ \t]*:').Count -ne 1){throw 'Expected exactly one stable candidate version in pubspec.yaml'}
$baseVersionLine=$baseVersions[0].Value
$runner=(Resolve-Path $env:RUNNER_TEMP).Path
$fixturePath=[IO.Path]::GetFullPath($Fixture)
if(!($fixturePath.StartsWith($runner.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) -or (Test-Path -LiteralPath $fixturePath)){throw 'Fixture must be a new runner-temp directory'}
New-Item -ItemType Directory -Path $fixturePath|Out-Null
$scratch=Join-Path $runner ('MangoSetupQa-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch|Out-Null
$private=Join-Path $scratch 'synthetic-private.pem';$public=Join-Path $scratch 'synthetic-public.pem'
$openssl=(Get-Command openssl -ErrorAction SilentlyContinue|Select-Object -ExpandProperty Source -First 1)
if(!$openssl){$openssl='C:\Program Files\Git\usr\bin\openssl.exe'}
if(!(Test-Path -LiteralPath $openssl)){throw 'OpenSSL unavailable'}
$iscc=(Get-Command iscc -ErrorAction SilentlyContinue|Select-Object -ExpandProperty Source -First 1)
if(!$iscc -and (Test-Path 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe')){$iscc='C:\Program Files (x86)\Inno Setup 6\ISCC.exe'}
if(!$iscc -and (Test-Path 'C:\Program Files\Inno Setup 6\ISCC.exe')){$iscc='C:\Program Files\Inno Setup 6\ISCC.exe'}
if(!$iscc){choco install innosetup -y --no-progress; if($LASTEXITCODE -ne 0){throw 'Inno compiler install failed'};$iscc='C:\Program Files (x86)\Inno Setup 6\ISCC.exe'}
if(!(Test-Path -LiteralPath $iscc)){throw 'Inno compiler unavailable'}
$env:FLUTTER_ROOT=(Split-Path (Split-Path (Get-Command flutter).Source))
$env:MANGO_TINYASR_ENABLED='false'
$env:MANGO_SIGNED_UPDATE_INVENTORY='true'
$env:DOTNET_CLI_TELEMETRY_OPTOUT='1'
try {
  & $openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out $private 2>$null
  if($LASTEXITCODE -ne 0){throw 'Synthetic fixture key generation failed'}
  & $openssl pkey -in $private -pubout -out $public 2>$null
  if($LASTEXITCODE -ne 0){throw 'Synthetic public key generation failed'}
  foreach($edition in @(@{Name='old';Version='1.12.7';Code=55},@{Name='next';Version='1.12.8';Code=56})){
    $src=Join-Path $scratch $edition.Name
    git -C $repo worktree add --detach $src $commit
    if($LASTEXITCODE -ne 0){throw 'Disposable test checkout failed'}
    $dest=New-Item -ItemType Directory -Path (Join-Path $fixturePath $edition.Name)
    Copy-Item -LiteralPath $public -Destination (Join-Path $src 'assets/update/publisher-public.pem') -Force
    $pub=Join-Path $src 'pubspec.yaml';$text=[IO.File]::ReadAllText($pub)
    $versionMatches=[regex]::Matches($text,$versionPattern)
    if($versionMatches.Count -ne 1 -or [regex]::Matches($text,'(?m)^version[ \t]*:').Count -ne 1 -or $versionMatches[0].Value -cne $baseVersionLine){throw 'Detached fixture source version differs from candidate'}
    $versionMatch=$versionMatches[0]
    $replacement='version: '+$edition.Version+'+'+$edition.Code
    $text=$text.Substring(0,$versionMatch.Index)+$replacement+$text.Substring($versionMatch.Index+$versionMatch.Length)
    $substituted=[regex]::Matches($text,$versionPattern)
    if($substituted.Count -ne 1 -or $substituted[0].Value -cne $replacement){throw 'Synthetic fixture version substitution failed'}
    [IO.File]::WriteAllText($pub,$text,[Text.UTF8Encoding]::new($false))
    Push-Location $src
    try {
      flutter pub get; if($LASTEXITCODE -ne 0){throw 'Fixture pub get failed'}
      powershell -NoProfile -File .\build-windows.ps1; if($LASTEXITCODE -ne 0){throw 'Fixture Windows build failed'}
      powershell -NoProfile -File .\package-windows.ps1 -ZipName MANGOnotes-Windows-x64-portable.zip; if($LASTEXITCODE -ne 0){throw 'Fixture package failed'}
      New-Item -ItemType Directory -Force dist|Out-Null
      python .github/scripts/sign-update-release.py setup-inventory --directory packages/MANGOnotes-Windows --asset dist/MANGOnotes-Windows-x64-Setup-inventory.json
      if($LASTEXITCODE -ne 0){throw 'Fixture Setup inventory failed'}
      & $iscc ("/DMyAppVersion="+$edition.Version) "/DSourceDir=..\packages\MANGOnotes-Windows" "/DOutputDir=..\dist" windows\installer.iss
      if($LASTEXITCODE -ne 0){throw 'Fixture Inno build failed'}
      Copy-Item -LiteralPath 'dist/MANGOnotes-Windows-x64-Setup.exe','dist/MANGOnotes-Windows-x64-Setup-inventory.json' -Destination $dest.FullName
      python (Join-Path $repo '.github/scripts/sign-windows-setup-qa-fixture.py') --private $private --public $public --production-anchor (Join-Path $repo 'assets/update/publisher-public.pem') `
         --setup (Join-Path $dest.FullName 'MANGOnotes-Windows-x64-Setup.exe') --setup-inventory (Join-Path $dest.FullName 'MANGOnotes-Windows-x64-Setup-inventory.json') `
         --portable packages/MANGOnotes-Windows-x64-portable.zip --portable-inventory packages/MANGOnotes-Windows/MANGOnotes-package-manifest-v1.json `
         --output $dest.FullName --tag ("v"+$edition.Version) --version-code $edition.Code --commit $commit
      if($LASTEXITCODE -ne 0){throw 'Fixture signing failed'}
    } finally { Pop-Location }
  }
  dotnet build-server shutdown
  if($LASTEXITCODE -ne 0){throw 'Disposable runner dotnet shutdown failed'}
  Write-Output "Verified synthetic fixture pair: $fixturePath"
} finally { if(Test-Path -LiteralPath $private){Remove-Item -LiteralPath $private -Force -ErrorAction Stop};if(Test-Path -LiteralPath $private){throw 'Synthetic private key cleanup failed'} }
