param(
  [Parameter(Mandatory=$true)][string]$PreviousSetup,
  [Parameter(Mandatory=$true)][string]$CandidateSetup,
  [Parameter(Mandatory=$true)][string]$PortableZip,
  [switch]$ArchiveGoogleDrive,
  [string]$PreviousPortableZip
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or !$env:RUNNER_TEMP) {
  throw 'Only use the Windows upgrade smoke on a disposable GitHub runner.'
}
$root = Join-Path $env:RUNNER_TEMP ("mango-win-upgrade-" + [Guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'same-install-dir'
$profile = Join-Path $root 'synthetic-library'
$portableRoot = Join-Path $root 'portable-zip'
$fixture = Join-Path $PSScriptRoot 'upgrade_fixture.py'
$archiveFixture = Join-Path $PSScriptRoot 'windows_archive_upgrade_fixture.py'
New-Item -ItemType Directory -Force $root, $profile | Out-Null

# Only the disposable CI runner installs Setup. Verify its upgraded Start
# shortcut and the actual packaged native taskbar properties after install.
function Test-CandidateTaskbar([string]$AppHome, [switch]$Installed) {
  $probe = Join-Path $PSScriptRoot 'test-windows-taskbar-icon.ps1'
  $sourceIcon = Join-Path $PSScriptRoot '..\..\windows\app.ico'
  $probeArgs = @{AppHome=$AppHome; SourceIcon=$sourceIcon}
  if ($Installed) {
    $probeArgs.ShortcutPath = Join-Path ([Environment]::GetFolderPath('Programs')) 'MANGOnotes.lnk'
  }
  & $probe @probeArgs
}

function Install-Mango([string]$Setup) {
  $setupFile = (Resolve-Path -LiteralPath $Setup).Path
  $task = Start-Process -FilePath $setupFile -Wait -PassThru -ArgumentList @(
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER',
    ('/DIR="' + $install + '"')
  )
  if ($task.ExitCode -ne 0) { throw "Setup exited with $($task.ExitCode)" }
}

function Invoke-MangoSmoke([string]$Exe, [string]$DataDirectory, [bool]$UsePortableDefault, [string]$ExpectedScenario = "") {
  $start = @{
    FilePath = $Exe; WorkingDirectory = (Split-Path -Parent $Exe); PassThru = $true; WindowStyle = "Hidden"
  }
  if (!$UsePortableDefault) {
    $start.ArgumentList = @('--data-dir', ('"' + $DataDirectory + '"'))
  }
  $app = Start-Process @start
  try {
    $db = Join-Path $DataDirectory 'folio.sqlite'
    for ($i = 0; $i -lt 45; $i++) {
      if ($app.HasExited) { throw "Packaged MANGOnotes exited unexpectedly ($($app.ExitCode))" }
      if (Test-Path -LiteralPath $db) {
        & python $fixture ready $db
        if ($LASTEXITCODE -eq 0 -and $ExpectedScenario) {
          & python $archiveFixture ready $db --scenario $ExpectedScenario
        }
        if ($LASTEXITCODE -eq 0) {
          Start-Sleep -Seconds 2
          if ($app.HasExited) { throw "Packaged MANGOnotes stopped during startup ($($app.ExitCode))" }
          return
        }
      }
      Start-Sleep -Seconds 1
    }
    throw "Packaged MANGOnotes did not initialize its isolated library: $db"
  } finally {
    if (!$app.HasExited) {
      & taskkill.exe /PID $app.Id /T /F | Out-Null
      if (!$app.WaitForExit(15000)) { throw 'Packaged MANGOnotes did not shut down' }
    }
  }
}


function Seal-ArchiveFixture([string]$PlainText) {
  # Only synthetic constants are passed; never load credentials from a user.
  $plain64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($PlainText))
  $command = ('Add-Type -AssemblyName System.Security; [Convert]::ToBase64String([System.Security.Cryptography.ProtectedData]::Protect([Convert]::FromBase64String("' + $plain64 + '"),$null,[System.Security.Cryptography.DataProtectionScope]::CurrentUser))')
  $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
  $sealed = powershell.exe -NoProfile -NonInteractive -EncodedCommand $encodedCommand
  if ($LASTEXITCODE -ne 0 -or !$sealed -or $sealed -eq $PlainText) { throw 'Synthetic DPAPI seal failed' }
  return $sealed
}

function Invoke-ArchiveFixture([string]$Action, [string]$Db, [string]$Scenario) {
  & python $archiveFixture $Action $Db --scenario $Scenario --webdav-cipher $davCipher --drive-cipher $driveCipher
  if ($LASTEXITCODE -ne 0) { throw "Windows fixture $Action failed for $Scenario" }
}

if ($ArchiveGoogleDrive) {
  if (!$PreviousPortableZip) { throw 'Archived-provider upgrade checks require the verified v1.12.3 Portable ZIP' }
  $davCipher = Seal-ArchiveFixture 'synthetic-webdav-upgrade-only'
  $driveCipher = Seal-ArchiveFixture '{"version":1,"id":"synthetic-archive-account","email":"synthetic@example.invalid","refreshToken":"synthetic-not-an-oauth-token"}'
  $cases = @('webdav-only', 'google-only', 'google-with-webdav',
             'webdav-with-google-history', 'local-with-google-history', 'google-pending')

  # The previous real Setup initializes six independent profiles; do not
  # launch the previous app after seeding active Google credentials.
  Install-Mango $PreviousSetup
  $exe = Join-Path $install 'MANGOnotes.exe'
  foreach ($scenario in $cases) {
    $caseProfile = Join-Path $root "setup-$scenario"
    New-Item -ItemType Directory -Force $caseProfile | Out-Null
    Invoke-MangoSmoke $exe $caseProfile $false
    Invoke-ArchiveFixture 'seed' (Join-Path $caseProfile 'folio.sqlite') $scenario
  }
  Install-Mango $CandidateSetup
  Test-CandidateTaskbar $install -Installed
  & python $archiveFixture binary $install
  if ($LASTEXITCODE -ne 0) { throw 'Candidate Setup binary archive verification failed' }
  foreach ($scenario in $cases) {
    $caseProfile = Join-Path $root "setup-$scenario"
    $caseDb = Join-Path $caseProfile 'folio.sqlite'
    Invoke-MangoSmoke $exe $caseProfile $false $scenario
    Invoke-ArchiveFixture 'check' $caseDb $scenario
    # A second launch cannot resume an archived Google provider silently.
    Invoke-MangoSmoke $exe $caseProfile $false $scenario
    Invoke-ArchiveFixture 'check' $caseDb $scenario
  }

  # Update the actual previous portable package in the SAME directory,
  # preserving the portable-data directory. Candidate package must not contain
  # any test/user data. The old launcher and libraries are replaced by release assets.
  $oldRoot = Join-Path $root 'old-portable'
  Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PreviousPortableZip).Path -DestinationPath $oldRoot
  $oldMarker = Get-ChildItem -LiteralPath $oldRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
  if (!$oldMarker) { throw 'Previous Portable ZIP is missing portable.mode' }
  $oldHome = Split-Path -Parent $oldMarker.FullName
  $oldExe = Join-Path $oldHome 'MANGOnotes.exe'
  $oldData = Join-Path $oldHome 'portable-data'
  if (Test-Path -LiteralPath $oldData) { throw 'Previous ZIP unexpectedly contained profile data' }
  Invoke-MangoSmoke $oldExe $oldData $true
  $oldDb = Join-Path $oldData 'folio.sqlite'
  Invoke-ArchiveFixture 'seed' $oldDb 'google-with-webdav'

  Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PortableZip).Path -DestinationPath $portableRoot
  $marker = Get-ChildItem -LiteralPath $portableRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
  if (!$marker) { throw 'Candidate ZIP is missing portable.mode' }
  $portableHome = Split-Path -Parent $marker.FullName
  $portableExe = Join-Path $portableHome 'MANGOnotes.exe'
  $portableData = Join-Path $portableHome 'portable-data'
  if ((Test-Path -LiteralPath $portableData) -or (Test-Path -LiteralPath (Join-Path $portableHome 'editor-qa-data'))) {
    throw 'Candidate ZIP unexpectedly contained profile data'
  }
  & python $archiveFixture binary $portableHome
  if ($LASTEXITCODE -ne 0) { throw 'Candidate Portable binary archive verification failed' }
  Copy-Item -Path (Join-Path $portableHome '*') -Destination $oldHome -Recurse -Force
  Test-CandidateTaskbar $oldHome
  if ((Get-FileHash (Join-Path $portableHome 'data/app.so')).Hash -ne (Get-FileHash (Join-Path $oldHome 'data/app.so')).Hash) {
    throw 'Portable overlay did not update the candidate AOT'
  }
  Invoke-MangoSmoke $oldExe $oldData $true 'google-with-webdav'
  Invoke-ArchiveFixture 'check' $oldDb 'google-with-webdav'
  Invoke-MangoSmoke $oldExe $oldData $true 'google-with-webdav'
  Invoke-ArchiveFixture 'check' $oldDb 'google-with-webdav'
  Invoke-MangoSmoke $portableExe $portableData $true
  Write-Output 'Windows v1.12.3 Setup (six profiles), real in-place Portable update/reopen, fresh Portable startup and archive binary checks passed.'
  return
}

Install-Mango $PreviousSetup
$exe = Join-Path $install 'MANGOnotes.exe'
Invoke-MangoSmoke $exe $profile $false
$db = Join-Path $profile 'folio.sqlite'
# Previous native host uses DPAPI CurrentUser with no optional entropy.
# Generate the identical platform format for a disposable synthetic secret.
$dpapiInput = 'synthetic-webdav-upgrade-only'
$dpapiScript = 'Add-Type -AssemblyName System.Security; [Convert]::ToBase64String([System.Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes("synthetic-webdav-upgrade-only"),$null,[System.Security.Cryptography.DataProtectionScope]::CurrentUser))'
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($dpapiScript))
$cipher = powershell.exe -NoProfile -NonInteractive -EncodedCommand $encoded
if ($LASTEXITCODE -ne 0 -or !$cipher -or $cipher -eq $dpapiInput) { throw 'Synthetic DPAPI credential could not be sealed' }
& python $fixture seed $db --webdav-cipher $cipher
if ($LASTEXITCODE -ne 0) { throw 'Could not populate the isolated previous library' }
Install-Mango $CandidateSetup
Test-CandidateTaskbar $install -Installed
Invoke-MangoSmoke $exe $profile $false
& python $fixture check $db --webdav-cipher $cipher
if ($LASTEXITCODE -ne 0) { throw 'The Setup upgrade did not retain the synthetic note, WebDAV credential/config/baseline or tag color' }

Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PortableZip).Path -DestinationPath $portableRoot
$marker = Get-ChildItem -LiteralPath $portableRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
if (!$marker) { throw 'ZIP is missing portable.mode' }
$portableHome = Split-Path -Parent $marker.FullName
$portableExe = Join-Path $portableHome 'MANGOnotes.exe'
$portableData = Join-Path $portableHome 'portable-data'
Test-CandidateTaskbar $portableHome
Invoke-MangoSmoke $portableExe $portableData $true
if (!(Test-Path "$(Join-Path $portableData 'folio.sqlite')")) { throw 'Portable data directory not created' }
Write-Output 'Windows Setup in-place upgrade and isolated Portable startup verified.'
