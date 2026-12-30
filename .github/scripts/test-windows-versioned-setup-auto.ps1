param(
  [string]$Fixture = $PSScriptRoot,
  [switch]$Worker,
  [switch]$Bootstrap,
  [switch]$Preflight,
  [string]$ExpectedWorkerSid,
  [string]$ExpectedUserProfile
)
$ErrorActionPreference = 'Stop'
# Only disposable CI. Fixture contains PUBLIC manifests/signatures and synthetic
# installers compiled against a throwaway test anchor; never a private key.
if (!$Worker -and $env:GITHUB_ACTIONS -cne 'true') { throw 'Disposable GitHub runner only' }
$asset = 'MANGOnotes-Windows-x64-Setup.exe'
$inventory = 'MANGOnotes-Windows-x64-Setup-inventory.json'
$manifest = 'MANGOnotes-update-manifest-v1.json'
$signature = 'MANGOnotes-update-manifest-v1.sig'
$required = @($asset,$inventory,$manifest,$signature)
$Fixture = (Resolve-Path -LiteralPath $Fixture).Path
function Is-Elevated {
  return ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
# Secondary Logon inherits the controller's environment on hosted runners.
# Before compiling P/Invoke (which uses TEMP), verify the actual token and the
# one CI-owned shared fixture folder. Do not write to runneradmin's TEMP.
if ($Worker) {
  $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
  $account = ($identity.Name -split '\\')[-1]
  $expectedShare = Join-Path (Join-Path $env:SystemDrive 'Users\Public\Documents') $account
  if ((Is-Elevated) -or !$ExpectedWorkerSid -or $identity.User.Value -cne $ExpectedWorkerSid -or
      $account -notmatch '^MangoQA_[0-9a-f]{10}$' -or
      ![string]::Equals([IO.Path]::GetFullPath($Fixture),[IO.Path]::GetFullPath($expectedShare),[StringComparison]::OrdinalIgnoreCase) -or
      ((Get-Item -LiteralPath $Fixture).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Worker temporary path requires the exact disposable account SID and fixture root'
  }
  $workerTemp = Join-Path $Fixture ('temp-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $workerTemp | Out-Null
  $env:TEMP = $workerTemp
  $env:TMP = $workerTemp
  Write-Output 'Verified disposable worker identity; isolated P/Invoke compilation temp prepared.'
}
# Official Windows user-profile APIs. Only called for the newly created CI
# account; never redirect or synthesize the application's production paths.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class MangoQAProfile {
 [DllImport("userenv.dll", CharSet=CharSet.Unicode, ExactSpelling=true, SetLastError=true)]
 public static extern bool GetUserProfileDirectoryW(IntPtr token, StringBuilder path, ref uint length);
}
'@
function Same-Path([string]$a,[string]$b) {
  return ($a -and $b -and [string]::Equals([IO.Path]::GetFullPath($a).TrimEnd('\'),[IO.Path]::GetFullPath($b).TrimEnd('\'),[StringComparison]::OrdinalIgnoreCase))
}
if (!$Worker) {
  if (!(Is-Elevated)) { throw 'Runner controller needs disposable local user provisioning permission' }
  if (!$env:RUNNER_TEMP) { throw 'Missing disposable runner temp' }
  $name = 'MangoQA_' + [Guid]::NewGuid().ToString('N').Substring(0,10)
  $share = Join-Path ([Environment]::GetFolderPath('CommonDocuments')) $name
  if (Test-Path -LiteralPath $share) { throw 'Unexpected shared fixture collision' }
  $password = ConvertTo-SecureString ('Qa!' + [Guid]::NewGuid().ToString('N') + 'Z9%') -AsPlainText -Force
  $created = $false
  try {
    New-LocalUser -Name $name -Password $password -AccountNeverExpires -PasswordNeverExpires -Description 'Disposable Mango Setup verification account' | Out-Null
    $created = $true
    $user = Get-LocalUser -Name $name
    $sid = $user.SID.Value
    $adminGroup = Get-LocalGroup -SID 'S-1-5-32-544'
    if (Get-LocalGroupMember $adminGroup | Where-Object { $_.SID.Value -eq $sid }) { throw 'Synthetic account must not be administrator' }
    $usersGroup = Get-LocalGroup -SID 'S-1-5-32-545'
    if (!(Get-LocalGroupMember $usersGroup | Where-Object { $_.SID.Value -eq $sid })) {
      Add-LocalGroupMember -Group $usersGroup -Member $user
    }
    # Let Secondary Logon create/load the genuinely new user's profile. The
    # independent CreateProfile RPC fails on hosted Server runners. Do not
    # substitute an invented directory or manually create a profile hive.
    $actualProfile = Join-Path (Join-Path $env:SystemDrive 'Users') $name
    $profileKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + $sid
    if ((Test-Path -LiteralPath $actualProfile) -or (Test-Path -LiteralPath $profileKey)) { throw 'New disposable user unexpectedly already has profile state' }
    Write-Output 'Secondary Logon will create/load exact fresh disposable profile.'
    New-Item -ItemType Directory -Path $share | Out-Null
    # Grant only this synthetic folder to the synthetic user.
    & icacls.exe $share /grant ("*" + $sid + ':(OI)(CI)M') | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant disposable fixture access' }
    Copy-Item -LiteralPath $PSCommandPath -Destination (Join-Path $share 'worker.ps1')
    if (!$Preflight) { foreach ($edition in @('old','next')) {
      $dest = New-Item -ItemType Directory -Path (Join-Path $share $edition)
      foreach ($file in $required) {
        Copy-Item -LiteralPath (Join-Path (Join-Path $Fixture $edition) $file) -Destination $dest.FullName
      }
    }
    }
    $cred = [Management.Automation.PSCredential]::new(("$env:COMPUTERNAME\" + $name),$password)
    function Invoke-Worker([string]$phase,[string[]]$extra,[string]$expectedResult) {
      $stdout = Join-Path $share ($phase + '-stdout.txt')
      $stderr = Join-Path $share ($phase + '-stderr.txt')
      $args = @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',('"' + (Join-Path $share 'worker.ps1') + '"'),'-Fixture',('"' + $share + '"'),'-Worker','-ExpectedWorkerSid',$sid,'-ExpectedUserProfile',('"' + $actualProfile + '"')) + $extra
      $runner = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Credential $cred -LoadUserProfile -PassThru -WindowStyle Hidden -WorkingDirectory $share -RedirectStandardOutput $stdout -RedirectStandardError $stderr -ArgumentList $args
      # Never terminate an in-progress Inno installation. Runner disposal owns
      # the isolation if a process hangs; job timeout is the outer bound.
      $runner.WaitForExit()
      Write-Output ("Worker {0} returned exit code {1}" -f $phase,$runner.ExitCode)
      foreach ($diagnostic in @($stdout,$stderr)) {
        if (Test-Path -LiteralPath $diagnostic -PathType Leaf) {
          Write-Output ("Worker diagnostics: {0}" -f (Split-Path -Leaf $diagnostic))
          Get-Content -LiteralPath $diagnostic | Write-Output
        }
      }
      $log = Join-Path $share 'result.txt'
      if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | Write-Output }
      if ($runner.ExitCode -ne 0 -or !(Test-Path -LiteralPath $log) -or !(Select-String -LiteralPath $log -SimpleMatch $expectedResult -Quiet)) { throw ("Non-elevated Setup worker failed in phase " + $phase) }
    }
    Invoke-Worker 'bootstrap' @('-Bootstrap') 'SETUP_PROFILE_BOOTSTRAP_PASS'
    $registeredProfile = [Environment]::ExpandEnvironmentVariables((Get-ItemProperty -LiteralPath $profileKey -Name ProfileImagePath).ProfileImagePath)
    if (!(Same-Path $registeredProfile $actualProfile) -or !(Test-Path -LiteralPath $actualProfile -PathType Container) -or ((Get-Item -LiteralPath $actualProfile).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
      throw 'Secondary Logon did not create the exact expected SID profile'
    }
    Write-Output 'Controller verified real SID ProfileList registration and profile directory.'
    if ($Preflight) { Invoke-Worker 'preflight' @('-Preflight') 'SETUP_PROFILE_PREFLIGHT_PASS' }
    else { Invoke-Worker 'native' @() 'SETUP_AUTO_QA_PASS' }
  } finally {
    # Never delete any normal system/user profile. This runner is disposable;
    # remove only the synthetic account it created, and retain its test evidence.
    if ($created) { Remove-LocalUser -Name $name }
  }
  return
}

& {
$log = Join-Path $Fixture 'result.txt'
function Log([string]$text) { Add-Content -LiteralPath $log -Value $text -Encoding UTF8 }
# Report errors even before the later native helper setup try/catch begins.
trap {
  try { Log ("FAIL before/during worker setup: " + $_.Exception.Message + " @ line " + $_.InvocationInfo.ScriptLineNumber) } catch { Write-Error -ErrorAction Continue $_ }
  Write-Error -ErrorAction Continue $_
  exit 1
}
Log ("Worker PowerShell {0}; identity verified below" -f $PSVersionTable.PSVersion)
if (Is-Elevated) { throw 'Setup fixture must actually execute unelevated' }
$who = [Security.Principal.WindowsIdentity]::GetCurrent()
if (!$ExpectedWorkerSid -or $who.User.Value -cne $ExpectedWorkerSid) { throw 'Worker SID does not match the disposable account created by the controller' }
if ([Security.Principal.WindowsIdentity]::GetCurrent().Name -notmatch '\\MangoQA_[0-9a-f]{10}$') { throw 'Unexpected worker identity' }
$profileBuffer = New-Object Text.StringBuilder 1024
[uint32]$profileLength = $profileBuffer.Capacity
if (![MangoQAProfile]::GetUserProfileDirectoryW($who.Token,$profileBuffer,[ref]$profileLength)) {
  throw ('Native GetUserProfileDirectoryW failed, Win32=' + [Runtime.InteropServices.Marshal]::GetLastWin32Error())
}
if (!(Same-Path $profileBuffer.ToString() $ExpectedUserProfile) -or !(Test-Path -LiteralPath $ExpectedUserProfile -PathType Container) -or ((Get-Item -LiteralPath $ExpectedUserProfile).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
  throw 'Native current token profile directory does not match the exact controller profile'
}
Log 'Secondary Logon has created/loaded the real expected profile for the exact non-admin SID.'
# Reflect the proven token profile, not the inherited controller USERPROFILE.
# No production folder overrides: KnownFolders still have to resolve natively.
$env:USERPROFILE = $profileBuffer.ToString()
$expectedRoaming = Join-Path $ExpectedUserProfile 'AppData\Roaming'
$expectedLocal = Join-Path $ExpectedUserProfile 'AppData\Local'
$expectedStart = Join-Path $expectedRoaming 'Microsoft\Windows\Start Menu'
$expectedPrograms = Join-Path $expectedStart 'Programs'
$expectedDesktop = Join-Path $ExpectedUserProfile 'Desktop'
$folders = [ordered]@{
  'AppData' = @{folder=[Environment+SpecialFolder]::ApplicationData;path=$expectedRoaming}
  'Local AppData' = @{folder=[Environment+SpecialFolder]::LocalApplicationData;path=$expectedLocal}
  'Start Menu' = @{folder=[Environment+SpecialFolder]::StartMenu;path=$expectedStart}
  'Programs' = @{folder=[Environment+SpecialFolder]::Programs;path=$expectedPrograms}
  'Desktop' = @{folder=[Environment+SpecialFolder]::DesktopDirectory;path=$expectedDesktop}
}
if ($Bootstrap) {
  # Initialize only the brand-new exact SID user hive, not a possibly foreign
  # inherited environment or any machine-wide Shell Folders registration.
  $hive = [Microsoft.Win32.Registry]::Users.OpenSubKey($ExpectedWorkerSid,$true)
  if (!$hive) { throw 'Synthetic SID user hive was not loaded by Secondary Logon' }
  try {
    $shellPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
    $key = $hive.CreateSubKey($shellPath)
    if (!$key) { throw 'Cannot initialize synthetic user Shell Folders' }
    try {
      foreach ($item in $folders.GetEnumerator()) {
        $path = $item.Value.path
        $actual = [Environment]::GetFolderPath($item.Value.folder,[Environment+SpecialFolderOption]::DoNotVerify)
        if (!(Same-Path $actual $path)) {
          # Absolute values only in this throwaway user's own hive avoid
          # inherited administrator %USERPROFILE% expansion in Secondary Logon.
          $key.SetValue($item.Key,$path,[Microsoft.Win32.RegistryValueKind]::ExpandString)
        }
        New-Item -ItemType Directory -Force -Path $path | Out-Null
        if ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Synthetic KnownFolder unexpectedly reparse point' }
      }
      $key.Flush()
    } finally { $key.Dispose() }
  } finally { $hive.Dispose() }
  Log 'SETUP_PROFILE_BOOTSTRAP_PASS'
  return
}
# Fresh process: production helper uses the same native KnownFolders. No
# environment patch or application override is permitted as a workaround.
foreach ($item in $folders.GetEnumerator()) {
  $actual = [Environment]::GetFolderPath($item.Value.folder,[Environment+SpecialFolderOption]::Create)
  if (!(Same-Path $actual $item.Value.path)) {
    Log ("Native KnownFolder mismatch: " + $item.Key + "; empty=" + [string]::IsNullOrWhiteSpace($actual))
    throw ("Native KnownFolder did not resolve exactly: " + $item.Key)
  }
  Log ("Native KnownFolder verified: " + $item.Key)
}
$localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
$roamingAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
# Use the actual verified standard-user login environment for child Inno and
# .NET processes. These values come from the native KnownFolders, not overrides.
$actualTemp = Join-Path $localAppData 'Temp'
New-Item -ItemType Directory -Force -Path $actualTemp | Out-Null
if ((Get-Item -LiteralPath $actualTemp).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Synthetic profile Temp unexpectedly reparse point' }
$env:TEMP = $actualTemp
$env:TMP = $actualTemp
$env:APPDATA = $roamingAppData
$env:LOCALAPPDATA = $localAppData
# Windows PowerShell may inherit a module path without Get-FileHash through
# Secondary Logon. Use the same SHA-256 over exact file bytes directly in .NET.
function Sha([string]$file) {
  $algorithm = [Security.Cryptography.SHA256]::Create()
  $stream = [IO.File]::OpenRead($file)
  try { return [BitConverter]::ToString($algorithm.ComputeHash($stream)).Replace('-','').ToLowerInvariant() }
  finally { $stream.Dispose(); $algorithm.Dispose() }
}
if ($Preflight) {
  $testPath = Join-Path $env:TEMP ('sha-test-' + [Guid]::NewGuid().ToString('N'))
  [IO.File]::WriteAllBytes($testPath,[Text.Encoding]::ASCII.GetBytes('abc'))
  if ((Sha $testPath) -cne 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') { throw 'Worker SHA-256 fixed-vector verification failed' }
  foreach ($command in @('Add-Type','Get-Content','ConvertFrom-Json','ConvertTo-Json','Get-ItemProperty','Get-ChildItem','Start-Process','Copy-Item','New-Item','Test-Path','Split-Path','Select-String','New-Object')) {
    if (!(Get-Command $command -ErrorAction SilentlyContinue)) { throw ('Worker required PowerShell command unavailable: ' + $command) }
  }
  Log 'Native worker SHA-256 fixed vector and required PowerShell commands verified.'
  Log 'SETUP_PROFILE_PREFLIGHT_PASS'
  return
}
$state = Join-Path $localAppData 'MANGOnotes\update\ready'
$profile = Join-Path $roamingAppData 'Folio'
Log 'Unelevated account, SID and AppData paths initialized.'
if (Test-Path -LiteralPath $profile) { throw 'Synthetic user profile already contains a library' }
function Exact([string]$file,[string]$value) {
  if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -cne [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($value))) { throw "Exact file identity mismatch: $(Split-Path -Leaf $file)" }
}
function Fixture-Edition([string]$name) {
  $dir = Join-Path $Fixture $name
  $meta = Get-Content -LiteralPath (Join-Path $dir $manifest) -Raw | ConvertFrom-Json
  $inv = Get-Content -LiteralPath (Join-Path $dir $inventory) -Raw | ConvertFrom-Json
  if ($meta.tag -cne $inv.tag -or $meta.keyId -cne $inv.keyId -or $inv.platform -cne 'windows-setup') { throw 'Fixture release/inventory identity mismatch' }
  $entry = @($meta.assets | Where-Object { $_.platform -ceq 'windows-setup' })
  if ($entry.Count -ne 1 -or $entry[0].name -cne $asset -or $entry[0].sha256 -cne (Sha (Join-Path $dir $asset)) -or $entry[0].packageManifestSha256 -cne (Sha (Join-Path $dir $inventory))) { throw 'Synthetic release manifest does not describe fixture bytes' }
  return @{dir=$dir;tag=$meta.tag;key=$meta.keyId;schema=[int]$inv.databaseSchema;inv=$inv;
    manifest=[Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $dir $manifest)));
    signature=[IO.File]::ReadAllText((Join-Path $dir $signature)).Trim()}
}
$old = Fixture-Edition 'old'
$next = Fixture-Edition 'next'
Log 'Signed fixture metadata parsed and artifact hashes matched.'
if ($old.key -cne $next.key -or $old.schema -ne $next.schema) { throw 'Fixture anchor/schema incompatibility' }
$regKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{8F6C1B5D-4A2E-4E8B-9D31-6F0E4F9C2B10}_is1'
$programs = [Environment]::GetFolderPath([Environment+SpecialFolder]::Programs,[Environment+SpecialFolderOption]::Create)
if (!$programs) { throw 'Disposable account Start Menu folder unavailable' }
$shortcut = Join-Path $programs 'MANGOnotes.lnk'
function Install([hashtable]$edition,[string]$root,[string[]]$extra=@(),[bool]$success=$true,[string]$flightStage='') {
  $args = @('/CURRENTUSER','/VERYSILENT','/SUPPRESSMSGBOXES','/SP-','/NORESTART','/NOCLOSEAPPLICATIONS','/NORESTARTAPPLICATIONS',('/DIR="' + $root + '"')) + $extra
  if ($flightStage) {
    # Faithfully simulate the helper interrupted after a real completed Inno
    # attempt and before pointer activation; the recovery journal is real PID/time.
    $token = [Guid]::NewGuid().ToString('N'); $prefix = Join-Path $flightStage ('installer-flight-' + $token)
    [IO.File]::WriteAllText(($prefix + '.intent.json'),(@{Token=$token;Mode='setup';CreatedTicks=[DateTime]::UtcNow.Ticks} | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    $p = Start-Process -FilePath (Join-Path $edition.dir $asset) -ArgumentList $args -PassThru -WindowStyle Hidden
    [IO.File]::WriteAllText(($prefix + '.started.json'),(@{Token=$token;Pid=$p.Id;StartTicks=$p.StartTime.ToUniversalTime().Ticks} | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    $p.WaitForExit()
    [IO.File]::WriteAllText(($prefix + '.finished.json'),(@{Token=$token;ExitCode=$p.ExitCode} | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
  } else {
    $p = Start-Process -FilePath (Join-Path $edition.dir $asset) -ArgumentList $args -PassThru -Wait -WindowStyle Hidden
  }
  if (($p.ExitCode -eq 0) -ne $success) { throw "Unexpected Inno installer outcome $($p.ExitCode)" }
}
function Check-Registration([string]$root,[string]$tag) {
  $r = Get-ItemProperty -LiteralPath $regKey
  if ($r.DisplayVersion -cne $tag.Substring(1) -or $r.InstallLocation.TrimEnd('\') -ne $root) { throw 'Registration changed incorrectly' }
  $ws = New-Object -ComObject WScript.Shell
  try {
    $l = $ws.CreateShortcut($shortcut)
    try { if ($l.TargetPath -ne (Join-Path $root 'MANGOnotes.exe')) { throw 'Stable shortcut target mismatch' } }
    finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($l) }
  } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($ws) }
}
function Check-Inventory([string]$root,[hashtable]$edition) {
  $embedded = Join-Path $root ("versions\" + $edition.tag + '\MANGOnotes-setup-package-manifest-v1.json')
  if ((Sha $embedded) -cne (Sha (Join-Path $edition.dir $inventory))) { throw 'External/embedded inventory differs' }
  foreach ($file in $edition.inv.files) {
    $path = Join-Path $root $file.path.Replace('/','\')
    if ((Get-Item -LiteralPath $path).Length -ne $file.size -or (Sha $path) -cne $file.sha256) { throw 'Installed managed file changed' }
  }
}
function Make-Stage([string]$root) {
  $stage = Join-Path $state ('payload-stage-' + [Guid]::NewGuid().ToString('N'))
  $helper = Join-Path $stage 'helper'
  $recover = Join-Path $stage 'recovery'
  New-Item -ItemType Directory -Force $helper,$recover | Out-Null
  Copy-Item -LiteralPath (Join-Path $next.dir $asset) -Destination $stage
  Copy-Item -LiteralPath (Join-Path $old.dir $asset) -Destination $recover
  Copy-Item -LiteralPath (Join-Path $next.dir $inventory) -Destination (Join-Path $stage 'target-inventory.json')
  Copy-Item -LiteralPath (Join-Path $old.dir $inventory) -Destination (Join-Path $stage 'recovery-inventory.json')
  $prefix = 'versions/' + $old.tag + '/'
  foreach ($file in $old.inv.files) {
    if (!$file.path.StartsWith($prefix,[StringComparison]::Ordinal)) { continue }
    $rel = $file.path.Substring($prefix.Length)
    if (!$rel.StartsWith('runtime/',[StringComparison]::Ordinal) -and ($rel.Contains('/') -or ($rel -notmatch '\.dll$' -and $rel -cnotin @('MANGOnotes.deps.json','MANGOnotes.runtimeconfig.json')))) { continue }
    $dest = Join-Path $helper $rel.Replace('/','\')
    New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
    Copy-Item -LiteralPath (Join-Path $root $file.path.Replace('/','\')) -Destination $dest
    if ((Sha $dest) -cne $file.sha256) { throw 'Helper copy hash mismatch' }
  }
  # The worker is not the application parent. Use a completed own-process
  # fixture, demonstrating the helper waits only on the exact PID/timestamp.
  $parent = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 2' -PassThru -WindowStyle Hidden
  $ticks = $parent.StartTime.ToUniversalTime().Ticks
  $parent.WaitForExit()
  $uninstallCommand = (Get-ItemProperty -LiteralPath $regKey).UninstallString
  if ($uninstallCommand -cnotmatch '^"(.+\\unins[0-9]{3}\.exe)"$' -or (Split-Path -Parent $Matches[1]) -ne $root) { throw 'Fixture cannot identify exact Inno uninstaller' }
  $uninstallerName = Split-Path -Leaf $Matches[1]
  $plan = [ordered]@{Root=$root;Profile=$profile;CurrentTag=$old.tag;TargetTag=$next.tag;UninstallerName=$uninstallerName;
    ManifestBase64=$next.manifest;SignatureBase64=$next.signature;KeyId=$next.key;
    RecoveryManifestBase64=$old.manifest;RecoverySignatureBase64=$old.signature;RecoveryKeyId=$old.key;
    ParentPid=$parent.Id;ParentStartedTicks=$ticks;ManualConsentNonce=$manualNonce}
  [IO.File]::WriteAllText((Join-Path $stage 'setup-update-plan.json'),($plan | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
  return $stage
}
function Arm([string]$stage) {
  $nonce = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
  $arm = @{Nonce=$nonce;PlanSha256=(Sha (Join-Path $stage 'setup-update-plan.json'));ExpiresTicks=[DateTime]::UtcNow.AddMinutes(4).Ticks}
  [IO.File]::WriteAllText((Join-Path $stage 'armed.json'),($arm | ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
  return $nonce
}
function Helper([string]$stage,[string]$nonce,[bool]$success,[switch]$Recover) {
  $dll = Join-Path $stage 'helper\MANGOnotes.dll'
  $args = @(('"' + $dll + '"'),$(if ($Recover) {'--recover-update-plan'} else {'--apply-update-plan'}),('"' + $stage + '"'))
  if (!$Recover) { $args += $nonce }
  $p = Start-Process (Join-Path $stage 'helper\runtime\dotnet.exe') -ArgumentList $args -PassThru -Wait -WindowStyle Hidden
  if (($p.ExitCode -eq 0) -ne $success) {
    Log ("Unexpected helper exit {0}; expected success={1}; recover={2}" -f $p.ExitCode,$success,$Recover)
    try {
      $plan = Get-Content -LiteralPath (Join-Path $stage 'setup-update-plan.json') -Raw | ConvertFrom-Json
      $root = $plan.Root
      $pointer = Join-Path $root 'active-version.txt'
      $marker = Join-Path $root 'MANGOnotes-update.pending'
      Log ("Pointer={0}; pending marker={1}" -f $(if (Test-Path -LiteralPath $pointer -PathType Leaf) { [IO.File]::ReadAllText($pointer) } else { '<missing>' }), (Test-Path -LiteralPath $marker))
      if (Test-Path -LiteralPath $regKey) { Log ("Registration version=" + (Get-ItemProperty -LiteralPath $regKey -Name DisplayVersion).DisplayVersion) }
      foreach ($file in (Get-ChildItem -LiteralPath $stage -File | Where-Object { $_.Name -match '^(status-[0-9a-f]+\.txt|installer-flight-[0-9a-f]+\.(intent|started|finished)\.json|pointer-flight-[0-9a-f]+\.json|(?:setup|repair)-[0-9a-f]+\.log)$' })) {
        Log ("Diagnostic " + $file.Name)
        Get-Content -LiteralPath $file.FullName -Tail 30 | ForEach-Object { Log $_ }
      }
    } catch { Log ("Diagnostic read failed: " + $_.Exception.Message) }
    throw "Unexpected native Setup helper outcome $($p.ExitCode)"
  }
}
function Uninstall([string]$root,[bool]$success=$true) {
  $unins = @(Get-ChildItem -LiteralPath $root -File | Where-Object {$_.Name -match '^unins[0-9]{3}\.exe$'})
  if ($unins.Count -ne 1) { throw 'Unknown uninstaller identity' }
  $p = Start-Process $unins[0].FullName -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/NOCLOSEAPPLICATIONS') -PassThru -Wait -WindowStyle Hidden
  if (($p.ExitCode -eq 0) -ne $success) { throw "Unexpected uninstall return $($p.ExitCode)" }
}
try {
  New-Item -ItemType Directory -Force $profile | Out-Null
  # Native Windows SQLite creates a real schema/consent DB without Python,
  # third-party dependencies, or reading/saving any actual note.
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MangoQADb {
 [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string f,out IntPtr d,int flags,IntPtr v);
 [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_exec(IntPtr d,[MarshalAs(UnmanagedType.LPUTF8Str)] string sql,IntPtr cb,IntPtr a,IntPtr e);
 [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr d);
 public static void Exec(string f,string sql) { IntPtr d=IntPtr.Zero; try { if(sqlite3_open_v2(f,out d,6,IntPtr.Zero)!=0 || sqlite3_exec(d,sql,IntPtr.Zero,IntPtr.Zero,IntPtr.Zero)!=0) throw new Exception("Synthetic DB failure"); } finally { if(d!=IntPtr.Zero) sqlite3_close(d); } }
}
'@
  $db = Join-Path $profile 'folio.sqlite'
  $manualNonce = [Guid]::NewGuid().ToString('N') + [Guid]::NewGuid().ToString('N')
  $manualVersion = $next.tag.Substring(1)
  [MangoQADb]::Exec($db,("PRAGMA user_version=" + $old.schema + "; CREATE TABLE settings(id TEXT PRIMARY KEY,value TEXT); INSERT INTO settings VALUES('automaticUpdateEnabled','true'); INSERT INTO settings VALUES('manualUpdateConsentV1','$manualVersion|$manualNonce'); CREATE TABLE synthetic_notes(data TEXT); INSERT INTO synthetic_notes VALUES('Mango QA immutable fixture');"))
  $dbHash = Sha $db
  $local = [Environment]::GetFolderPath('LocalApplicationData')
  $root = Join-Path $local 'MangoSetupQaSuccess'
  Install $old $root
  Exact (Join-Path $root 'active-version.txt') $old.tag
  Check-Inventory $root $old
  Check-Registration $root $old.tag
  $sentinel = Join-Path $root 'unknown-existing.txt'
  [IO.File]::WriteAllText($sentinel,'unknown root file',[Text.UTF8Encoding]::new($false))
  $stage = Make-Stage $root
  Helper $stage ('0' * 64) $false
  Exact (Join-Path $root 'active-version.txt') $old.tag
  if (Test-Path -LiteralPath (Join-Path $root ('versions\' + $next.tag))) { throw 'Unarmed helper mutated installation' }
  $nonce = Arm $stage
  Helper $stage $nonce $true
  Exact (Join-Path $root 'active-version.txt') $next.tag
  Check-Registration $root $next.tag
  Check-Inventory $root $old
  Check-Inventory $root $next
  Exact $sentinel 'unknown root file'
  if (Test-Path -LiteralPath (Join-Path $root 'MANGOnotes-update.pending')) { throw 'Successful update retained pending marker' }
  Helper $stage $nonce $false
  Exact (Join-Path $root 'active-version.txt') $next.tag
  if ((Sha $db) -cne $dbHash) { throw 'Native update changed synthetic DB' }
  Log 'Native armed helper installed exact synthetic signed next Setup, unarmed/replay denied, old payload/unknown file/profile preserved.'
  Uninstall $root
  if ((Test-Path -LiteralPath $regKey) -or (Test-Path -LiteralPath $shortcut) -or (Test-Path -LiteralPath (Join-Path $root 'active-version.txt')) -or (Test-Path -LiteralPath (Join-Path $root '.mango-update-root.lock'))) { throw 'Uninstall retained known application metadata' }
  Exact $sentinel 'unknown root file'
  if ((Sha $db) -cne $dbHash) { throw 'Uninstall changed profile' }

  # Simulate interruption after actual Inno auto mode changes registration
  # but before helper activation. The real recovery command (not fake pointer)
  # must repair the old registration and clear only the owned marker.
  $root = Join-Path $local 'MangoSetupQaRecovery'
  Install $old $root
  $stage = Make-Stage $root
  $pointer = Join-Path $root 'active-version.txt'
  $marker = Join-Path $root 'MANGOnotes-update.pending'
  Install $next $root @('/MANGO_AUTOUPDATE=1',('/MANGO_EXPECT_ACTIVE=' + $old.tag)) $false
  Exact $pointer $old.tag
  [IO.File]::WriteAllText($marker,$stage,[Text.UTF8Encoding]::new($false))
  Install $next $root @('/MANGO_AUTOUPDATE=1','/MANGO_EXPECT_ACTIVE=v0.0.0') $false
  Exact $pointer $old.tag
  Install $next $root @('/MANGO_AUTOUPDATE=1',('/MANGO_EXPECT_ACTIVE=' + $old.tag)) $true $stage
  Exact $pointer $old.tag
  Check-Registration $root $next.tag
  Check-Inventory $root $next
  Uninstall $root $false
  Exact $marker $stage
  Helper $stage '' $true -Recover
  Exact $pointer $old.tag
  Check-Registration $root $old.tag
  Check-Inventory $root $old
  Check-Inventory $root $next
  if (Test-Path -LiteralPath $marker) { throw 'Recovery retained pending marker' }
  if ((Sha $db) -cne $dbHash) { throw 'Recovery changed synthetic profile' }
  Uninstall $root
  Log 'Interrupted Setup registration repaired by actual native recovery; no-marker/wrong-pointer and unsafe uninstall refused.'
  Log 'SETUP_AUTO_QA_PASS'
} catch {
  Log ("FAIL: " + $_.Exception.Message)
  throw
}

}
