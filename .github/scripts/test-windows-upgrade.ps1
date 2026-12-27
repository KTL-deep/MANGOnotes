param(
  [Parameter(Mandatory=$true)][string]$PreviousSetup,
  [Parameter(Mandatory=$true)][string]$CandidateSetup,
  [Parameter(Mandatory=$true)][string]$PortableZip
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
New-Item -ItemType Directory -Force $root, $profile | Out-Null

function Install-Mango([string]$Setup) {
  $setupFile = (Resolve-Path -LiteralPath $Setup).Path
  $task = Start-Process -FilePath $setupFile -Wait -PassThru -ArgumentList @(
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER',
    ('/DIR="' + $install + '"')
  )
  if ($task.ExitCode -ne 0) { throw "Setup exited with $($task.ExitCode)" }
}

function Invoke-MangoSmoke([string]$Exe, [string]$DataDirectory, [bool]$UsePortableDefault) {
  $start = @{
    FilePath = $Exe; WorkingDirectory = (Split-Path -Parent $Exe); PassThru = $true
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
Invoke-MangoSmoke $exe $profile $false
& python $fixture check $db --webdav-cipher $cipher
if ($LASTEXITCODE -ne 0) { throw 'The Setup upgrade did not retain the synthetic note, WebDAV credential/config/baseline or tag color' }

Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PortableZip).Path -DestinationPath $portableRoot
$marker = Get-ChildItem -LiteralPath $portableRoot -Recurse -Filter portable.mode -File | Select-Object -First 1
if (!$marker) { throw 'ZIP is missing portable.mode' }
$portableHome = Split-Path -Parent $marker.FullName
$portableExe = Join-Path $portableHome 'MANGOnotes.exe'
$portableData = Join-Path $portableHome 'portable-data'
Invoke-MangoSmoke $portableExe $portableData $true
if (!(Test-Path "$(Join-Path $portableData 'folio.sqlite')")) { throw 'Portable data directory not created' }
Write-Output 'Windows Setup in-place upgrade and isolated Portable startup verified.'
