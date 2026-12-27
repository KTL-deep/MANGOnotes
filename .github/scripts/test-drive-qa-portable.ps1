param([Parameter(Mandatory=$true)][string]$PortableZip)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:RUNNER_TEMP "mango-drive-qa-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force $root | Out-Null
$extract = Join-Path $root 'portable'
Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $PortableZip).Path -DestinationPath $extract
$portable = Get-ChildItem -LiteralPath $extract -Recurse -Filter portable.mode -File | Select-Object -First 1
if (!$portable) { throw 'QA ZIP is missing portable.mode' }
$exe = Join-Path (Split-Path -Parent $portable.FullName) 'MANGOnotes.exe'
if (!(Test-Path -LiteralPath $exe)) { throw 'QA portable launcher missing' }
function Invoke-Qa([string]$Profile,[bool]$ExpectFresh) {
  $app = Start-Process -FilePath $exe -ArgumentList @('--portable','--data-dir',('"' + $Profile + '"')) -PassThru
  try {
    $db = Join-Path $Profile 'folio.sqlite'
    $marker = Join-Path $Profile '.mangonotes-drive-qa'
    if ($ExpectFresh) {
      for ($i=0; $i -lt 45; $i++) {
        if ($app.HasExited) { throw "QA app exited before initialization: $($app.ExitCode)" }
        if ((Test-Path -LiteralPath $db) -and (Test-Path -LiteralPath $marker)) {
          if ((Get-Content -LiteralPath $marker -Raw) -ne 'mangonotes-drive-qa-v1') { throw 'Invalid QA profile marker' }
          & python .github/scripts/upgrade_fixture.py ready $db
          if ($LASTEXITCODE -ne 0) { Start-Sleep -Seconds 1; continue }
          Start-Sleep -Seconds 2
          if ($app.HasExited) { throw 'QA app exited after initialization' }
          return
        }
        Start-Sleep -Seconds 1
      }
      throw 'QA app did not create an isolated profile'
    } else {
      Start-Sleep -Seconds 6
      if (Test-Path -LiteralPath $marker) { throw 'QA app incorrectly marked existing normal library' }
    }
  } finally {
    if (!$app.HasExited) {
      & taskkill.exe /PID $app.Id /T /F | Out-Null
      if (!$app.WaitForExit(15000)) { throw 'QA app did not stop' }
    }
  }
}
$fresh = Join-Path $root 'fresh-test-profile'
Invoke-Qa $fresh $true
Invoke-Qa $fresh $true
$normal = Join-Path $root 'synthetic-normal-profile'
New-Item -ItemType Directory -Force $normal | Out-Null
$normalDb = Join-Path $normal 'folio.sqlite'
& python -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute('create table sentinel (value text)'); c.execute('insert into sentinel values (?)',('synthetic normal library',)); c.commit();c.close()" $normalDb
if ($LASTEXITCODE -ne 0) { throw 'Could not create synthetic normal profile' }
$before = (Get-FileHash -LiteralPath $normalDb -Algorithm SHA256).Hash
Invoke-Qa $normal $false
if ((Get-FileHash -LiteralPath $normalDb -Algorithm SHA256).Hash -ne $before) { throw 'Normal library bytes changed during QA refusal test' }
Write-Output 'QA portable fresh/reopen profile works; synthetic normal database remained byte-identical.'
