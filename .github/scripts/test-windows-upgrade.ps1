param(
  [Parameter(Mandatory=$true)][string]$PreviousSetup,
  [Parameter(Mandatory=$true)][string]$CandidateSetup,
  [Parameter(Mandatory=$true)][string]$PortableZip,
  [switch]$ArchiveGoogleDrive,
  [string]$PreviousPortableZip,
  [switch]$VersionedSetup,
  [switch]$FromVersionedSetup,
  [string]$PreviousSetupInventory,
  [string]$CandidateSetupInventory,
  [string]$PreviousVersion = '1.12.6',
  [string]$CandidateVersion = '1.12.8'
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
if ($VersionedSetup) {
  if (!$ArchiveGoogleDrive) { throw 'Versioned Setup migration requires the six-scenario archive fixture suite' }
  if (!$CandidateSetupInventory -or !(Test-Path -LiteralPath $CandidateSetupInventory -PathType Leaf)) {
    throw 'Versioned Setup smoke requires the external generated Setup inventory'
  }
  if ($CandidateVersion -cnotmatch '^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$') {
    throw 'Invalid expected Setup version'
  }
}
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{8F6C1B5D-4A2E-4E8B-9D31-6F0E4F9C2B10}_is1'
$startShortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'MANGOnotes.lnk'
$legacySentinel = Join-Path $install 'unknown-existing-file-for-qa.txt'
$legacyAotHash = $null
$legacyDllHash = $null
$legacySentinelHash = $null
$activePayload = $null
# Only on this disposable runner, exercise the actual installed default
# profile too, not just explicit --data-dir overrides. Never reuse a profile.
$installedDefaultProfile = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Folio'
if ($VersionedSetup -and (Test-Path -LiteralPath $installedDefaultProfile)) {
  throw 'Default installed profile must not already exist on the disposable runner'
}

function Require-InstallRegistration([string]$ExpectedVersion) {
  if (!(Test-Path -LiteralPath $uninstallKey)) { throw 'Expected same current-user Setup AppId registration' }
  $registration = Get-ItemProperty -LiteralPath $uninstallKey
  if ($registration.DisplayVersion -cne $ExpectedVersion -or
      ![string]::Equals([IO.Path]::GetFullPath($registration.InstallLocation.TrimEnd('\')),
                        [IO.Path]::GetFullPath($install),[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Setup DisplayVersion or install directory did not match the same per-user AppId'
  }
  $shell = New-Object -ComObject WScript.Shell
  try {
    $link = $shell.CreateShortcut((Resolve-Path -LiteralPath $startShortcut).Path)
    try {
      if (![string]::Equals([IO.Path]::GetFullPath($link.TargetPath),
                            [IO.Path]::GetFullPath((Join-Path $install 'MANGOnotes.exe')),
                            [StringComparison]::OrdinalIgnoreCase)) { throw 'Start shortcut did not point to stable root' }
    } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link) }
  } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
}

function Save-LegacySetupEvidence {
  if (!$VersionedSetup) { return }
  Require-InstallRegistration $PreviousVersion
  if (Test-Path -LiteralPath (Join-Path $install 'active-version.txt')) { throw 'Previous Setup must be the legacy flat layout' }
  $script:legacyAotHash = (Get-FileHash -LiteralPath (Join-Path $install 'data\app.so') -Algorithm SHA256).Hash
  $script:legacyDllHash = (Get-FileHash -LiteralPath (Join-Path $install 'MANGOnotes.dll') -Algorithm SHA256).Hash
  [IO.File]::WriteAllText($legacySentinel,'Synthetic unknown file intentionally preserved')
  $script:legacySentinelHash = (Get-FileHash -LiteralPath $legacySentinel -Algorithm SHA256).Hash
}

function Verify-VersionedSetup {
  if (!$VersionedSetup) { return $install }
  Require-InstallRegistration $CandidateVersion
  if (!(Test-Path -LiteralPath (Join-Path $install '.mango-update-root.lock') -PathType Leaf)) { throw 'Versioned Setup missing root update lease' }
  $tag = 'v' + $CandidateVersion
  $pointer = Join-Path $install 'active-version.txt'
  if (![string]::Equals([Convert]::ToBase64String([IO.File]::ReadAllBytes($pointer)),[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($tag)),[StringComparison]::Ordinal)) {
    throw 'Setup selector pointer is not the exact candidate tag (no newline)'
  }
  $payload = Join-Path $install "versions\$tag"
  foreach ($required in @('MANGOnotes.exe','MANGOnotes.dll','runtime\dotnet.exe','data\app.so','MANGOnotes-setup-package-manifest-v1.json')) {
    if (!(Test-Path -LiteralPath (Join-Path $payload $required) -PathType Leaf)) { throw "Missing active payload file: $required" }
  }
  if (Test-Path -LiteralPath (Join-Path $payload 'portable.mode')) { throw 'Setup payload must not be Portable' }
  if (Test-Path -LiteralPath (Join-Path $payload 'portable-data')) { throw 'Setup payload contains profile data' }
  if (!$legacySentinelHash -or $legacySentinelHash -ne (Get-FileHash -LiteralPath $legacySentinel -Algorithm SHA256).Hash -or
      $legacyAotHash -ne (Get-FileHash -LiteralPath (Join-Path $install 'data\app.so') -Algorithm SHA256).Hash -or
      $legacyDllHash -ne (Get-FileHash -LiteralPath (Join-Path $install 'MANGOnotes.dll') -Algorithm SHA256).Hash) {
    throw 'Manual migration modified an unowned/legacy flat payload file'
  }
  $embedded = Join-Path $payload 'MANGOnotes-setup-package-manifest-v1.json'
  if ((Get-FileHash -LiteralPath $embedded -Algorithm SHA256).Hash -ne
      (Get-FileHash -LiteralPath $CandidateSetupInventory -Algorithm SHA256).Hash) {
    throw 'Installed embedded Setup inventory differs from the external candidate inventory'
  }
  & python (Join-Path $PSScriptRoot 'verify-setup-upgrade-inventory.py') $payload $CandidateSetupInventory $tag | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'Versioned Setup payload hash/inventory verification failed' }
  Write-Host "Versioned Setup registration, stable shortcut, exact pointer $tag and legacy preservation verified."
  return $payload
}

# Only the disposable CI runner installs Setup. Verify its upgraded Start
# shortcut and the actual packaged native taskbar properties after install.
function Test-CandidateTaskbar([string]$AppHome, [switch]$Installed, [string]$PayloadHome = '') {
  $probe = Join-Path $PSScriptRoot 'test-windows-taskbar-icon.ps1'
  $sourceIcon = Join-Path $PSScriptRoot '..\..\windows\app.ico'
  $probeArgs = @{AppHome=$AppHome; SourceIcon=$sourceIcon}
  if ($Installed) {
    $probeArgs.ShortcutPath = $startShortcut
  }
  if ($PayloadHome) { $probeArgs.PayloadHome = $PayloadHome }
  & $probe @probeArgs
}

function Install-Mango([string]$Setup) {
  $setupFile = (Resolve-Path -LiteralPath $Setup).Path
  $task = Start-Process -FilePath $setupFile -WindowStyle Hidden -Wait -PassThru -ArgumentList @(
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER',
    ('/DIR="' + $install + '"')
  )
  if ($task.ExitCode -ne 0) { throw "Setup exited with $($task.ExitCode)" }
}

function Invoke-MangoSmoke([string]$Exe, [string]$DataDirectory, [bool]$UsePortableDefault, [string]$ExpectedScenario = "", [string]$ExpectedPayload = '') {
  $start = @{
    FilePath = $Exe; WorkingDirectory = (Split-Path -Parent $Exe); PassThru = $true; WindowStyle = "Hidden"
    ArgumentList = @('--qa') # synthetic CI, no network release checks or updater
  }
  if (!$UsePortableDefault) {
    $start.ArgumentList += @('--data-dir', ('"' + $DataDirectory + '"'))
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
          if ($ExpectedPayload) {
            $expectedRuntime = Join-Path $ExpectedPayload 'runtime\dotnet.exe'
            $expectedDll = Join-Path $ExpectedPayload 'MANGOnotes.dll'
            $child = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($app.Id)" |
              Where-Object { $_.ExecutablePath -eq $expectedRuntime -and $_.CommandLine.Contains($expectedDll) } | Select-Object -First 1
            if (!$child) { throw 'Stable root selector did not launch the verified candidate versioned runtime/AOT host' }
          }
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

if ($FromVersionedSetup) {
  # Separate job, fresh disposable runner. The previous version is already a
  # versioned Setup, so never run the legacy-flat migration assertions here.
  if ($VersionedSetup -or $ArchiveGoogleDrive -or !$PreviousPortableZip -or
      !$PreviousSetupInventory -or !$CandidateSetupInventory) { throw 'Incomplete versioned-to-versioned fixture' }
  foreach ($version in @($PreviousVersion,$CandidateVersion)) {
    if ($version -cnotmatch '^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$') { throw 'Invalid fixture version' }
  }
  if ([version]$CandidateVersion -le [version]$PreviousVersion) { throw 'Candidate not newer' }
  if ((Test-Path -LiteralPath $uninstallKey) -or (Test-Path -LiteralPath $installedDefaultProfile)) { throw 'Versioned upgrade fixture must use a clean disposable Windows runner' }
  function Verify-Payload([string]$version,[string]$inventory) {
    Require-InstallRegistration $version
    $tag = 'v' + $version
    if ((Get-Content -LiteralPath (Join-Path $install 'active-version.txt') -Raw).Trim() -cne $tag) { throw 'Wrong active Setup version' }
    $payload = Join-Path $install ('versions\' + $tag)
    & python (Join-Path $PSScriptRoot 'verify-setup-upgrade-inventory.py') $payload $inventory $tag | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Versioned Setup inventory verification failed' }
    return $payload
  }
  $davCipher = Seal-ArchiveFixture 'synthetic-webdav-upgrade-only'
  Install-Mango $PreviousSetup
  $oldPayload = Verify-Payload $PreviousVersion $PreviousSetupInventory
  $exe = Join-Path $install 'MANGOnotes.exe'
  Invoke-MangoSmoke $exe $profile $false '' $oldPayload
  $db = Join-Path $profile 'folio.sqlite'
  & python $fixture seed $db --webdav-cipher $davCipher
  if ($LASTEXITCODE -ne 0) { throw 'Cannot seed previous Setup profile' }
  Install-Mango $CandidateSetup
  $newPayload = Verify-Payload $CandidateVersion $CandidateSetupInventory
  # Previous version payload remains intact; stable root files may legitimately
  # be replaced. Verify every previous version-scoped managed file.
  $oldTag = 'v' + $PreviousVersion
  $previousRecords = (Get-Content -LiteralPath $PreviousSetupInventory -Raw | ConvertFrom-Json).files
  foreach ($record in $previousRecords) {
    if (!$record.path.StartsWith(('versions/'+$oldTag+'/'),[StringComparison]::Ordinal)) { continue }
    $oldFile = Join-Path $install $record.path.Replace('/','\')
    if (!(Test-Path -LiteralPath $oldFile -PathType Leaf) -or (Get-Item -LiteralPath $oldFile).Length -ne $record.size -or (Get-FileHash -LiteralPath $oldFile -Algorithm SHA256).Hash.ToLowerInvariant() -cne $record.sha256) { throw 'Previous Setup payload changed' }
  }
  Invoke-MangoSmoke $exe $profile $false '' $newPayload
  & python $fixture check $db --webdav-cipher $davCipher
  if ($LASTEXITCODE -ne 0) { throw 'Versioned Setup did not preserve synthetic profile' }
  $previousPortableRoot = Join-Path $root 'old-portable-zip'
  Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PreviousPortableZip).Path -DestinationPath $previousPortableRoot
  $oldMarker = Get-ChildItem -LiteralPath $previousPortableRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
  if (!$oldMarker) { throw 'Previous Portable marker missing' }
  $oldHome = Split-Path -Parent $oldMarker.FullName
  $oldData = Join-Path $oldHome 'portable-data'
  $oldExe = Join-Path $oldHome 'MANGOnotes.exe'
  if (Test-Path -LiteralPath $oldData) { throw 'Previous Portable included profile' }
  Invoke-MangoSmoke $oldExe $oldData $true
  $portableDb = Join-Path $oldData 'folio.sqlite'
  & python $fixture seed $portableDb --webdav-cipher $davCipher
  if ($LASTEXITCODE -ne 0) { throw 'Cannot seed previous Portable profile' }
  Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PortableZip).Path -DestinationPath $portableRoot
  $newMarker = Get-ChildItem -LiteralPath $portableRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
  if (!$newMarker) { throw 'Candidate Portable marker missing' }
  $newHome = Split-Path -Parent $newMarker.FullName
  if (Test-Path -LiteralPath (Join-Path $newHome 'portable-data')) { throw 'Candidate Portable included profile' }
  Copy-Item -Path (Join-Path $newHome '*') -Destination $oldHome -Recurse -Force
  if ((Get-FileHash -LiteralPath (Join-Path $oldHome 'data/app.so')).Hash -cne (Get-FileHash -LiteralPath (Join-Path $newHome 'data/app.so')).Hash) { throw 'Candidate Portable AOT not installed' }
  Invoke-MangoSmoke $oldExe $oldData $true
  & python $fixture check $portableDb --webdav-cipher $davCipher
  if ($LASTEXITCODE -ne 0) { throw 'Portable overlay did not preserve synthetic profile' }
  Write-Output "Previous signed $PreviousVersion -> $CandidateVersion versioned Setup and Portable with synthetic note, attachment and WebDAV preservation passed."
  return
}
if ($ArchiveGoogleDrive) {
  if (!$PreviousPortableZip) { throw 'Archived-provider upgrade checks require the verified v1.12.5 Portable ZIP' }
  $davCipher = Seal-ArchiveFixture 'synthetic-webdav-upgrade-only'
  $driveCipher = Seal-ArchiveFixture '{"version":1,"id":"synthetic-archive-account","email":"synthetic@example.invalid","refreshToken":"synthetic-not-an-oauth-token"}'
  $cases = @('webdav-only', 'google-only', 'google-with-webdav',
             'webdav-with-google-history', 'local-with-google-history', 'google-pending')

  # The previous real Setup initializes six independent profiles; do not
  # launch the previous app after seeding active Google credentials.
  Install-Mango $PreviousSetup
  Save-LegacySetupEvidence
  $exe = Join-Path $install 'MANGOnotes.exe'
  if ($VersionedSetup) {
    Invoke-MangoSmoke $exe $installedDefaultProfile $true
    Invoke-ArchiveFixture 'seed' (Join-Path $installedDefaultProfile 'folio.sqlite') 'webdav-only'
  }
  foreach ($scenario in $cases) {
    $caseProfile = Join-Path $root "setup-$scenario"
    New-Item -ItemType Directory -Force $caseProfile | Out-Null
    Invoke-MangoSmoke $exe $caseProfile $false
    Invoke-ArchiveFixture 'seed' (Join-Path $caseProfile 'folio.sqlite') $scenario
  }
  Install-Mango $CandidateSetup
  $activePayload = Verify-VersionedSetup
  Test-CandidateTaskbar $install -Installed -PayloadHome $(if ($VersionedSetup) { $activePayload } else { '' })
  & python $archiveFixture binary $activePayload
  if ($LASTEXITCODE -ne 0) { throw 'Candidate Setup binary archive verification failed' }
  foreach ($scenario in $cases) {
    $caseProfile = Join-Path $root "setup-$scenario"
    $caseDb = Join-Path $caseProfile 'folio.sqlite'
    Invoke-MangoSmoke $exe $caseProfile $false $scenario $(if ($VersionedSetup) { $activePayload } else { '' })
    Invoke-ArchiveFixture 'check' $caseDb $scenario
    # A second launch cannot resume an archived Google provider silently.
    Invoke-MangoSmoke $exe $caseProfile $false $scenario $(if ($VersionedSetup) { $activePayload } else { '' })
    Invoke-ArchiveFixture 'check' $caseDb $scenario
  }

  if ($VersionedSetup) {
    $defaultDb = Join-Path $installedDefaultProfile 'folio.sqlite'
    Invoke-MangoSmoke $exe $installedDefaultProfile $true 'webdav-only' $activePayload
    Invoke-ArchiveFixture 'check' $defaultDb 'webdav-only'
    Invoke-MangoSmoke $exe $installedDefaultProfile $true 'webdav-only' $activePayload
    Invoke-ArchiveFixture 'check' $defaultDb 'webdav-only'
    Write-Output 'Actual default installed profile remained %APPDATA%\Folio; synthetic credentials, notes, attachments, tags and WebDAV baseline preserved.'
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
  if ($VersionedSetup) {
    if (Test-Path -LiteralPath (Join-Path $install 'MANGOnotes-update.pending')) { throw 'Unexpected pending update before disposable uninstall' }
    $uninstallers = @(Get-ChildItem -LiteralPath $install -File | Where-Object { $_.Name -match '^unins[0-9]{3}\.exe$' })
    if ($uninstallers.Count -ne 1) { throw 'Expected one known Inno uninstaller for same AppId' }
    $uninstaller = $uninstallers[0].FullName
    $task = Start-Process -FilePath $uninstaller -WindowStyle Hidden -Wait -PassThru -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NOCLOSEAPPLICATIONS')
    if ($task.ExitCode -ne 0) { throw "Disposable uninstall exited with $($task.ExitCode)" }
    foreach ($path in @($uninstallKey,$startShortcut,(Join-Path $install 'active-version.txt'),(Join-Path $install '.mango-update-root.lock'))) {
      if (Test-Path -LiteralPath $path) { throw "Uninstall retained app-owned registration or metadata: $path" }
    }
    if ((Get-FileHash -LiteralPath $legacySentinel -Algorithm SHA256).Hash -ne $legacySentinelHash) { throw 'Uninstall changed unknown legacy root file' }
    Invoke-ArchiveFixture 'check' $defaultDb 'webdav-only'
    Write-Output 'Disposable versioned Setup uninstall removed only known registration/metadata; unknown root file and default installed profile remained.'
  }
  Write-Output "Windows Setup $PreviousVersion (six profiles), real in-place Portable update/reopen, fresh Portable startup and archive binary checks passed."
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
