
param(
  [Parameter(Mandatory=$true)][string]$AppHome,
  [Parameter(Mandatory=$true)][string]$SourceIcon,
  [string]$ShortcutPath = '',
  [string]$ExpectedIconName = 'MANGOnotes-taskbar-outline-v1.ico',
  [string]$PayloadHome = '',
  [switch]$AllowLocalIsolated,
  [string]$ScratchRoot = ''
)
$ErrorActionPreference = 'Stop'
# Windows PowerShell supplies the Win32-compatible System.Drawing and
# Shell COM implementations needed by this test. CI normally invokes pwsh.
if ($PSVersionTable.PSEdition -eq 'Core') {
  $argsForWinPS = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$PSCommandPath,
    '-AppHome',$AppHome,'-SourceIcon',$SourceIcon,'-ExpectedIconName',$ExpectedIconName)
  if ($ShortcutPath) { $argsForWinPS += @('-ShortcutPath',$ShortcutPath) }
  if ($PayloadHome) { $argsForWinPS += @('-PayloadHome',$PayloadHome) }
  if ($ScratchRoot) { $argsForWinPS += @('-ScratchRoot',$ScratchRoot) }
  if ($AllowLocalIsolated) { $argsForWinPS += '-AllowLocalIsolated' }
  & powershell.exe @argsForWinPS
  if ($LASTEXITCODE -ne 0) { throw 'Windows taskbar icon runtime probe failed' }
  return
}
$ci = $env:GITHUB_ACTIONS -eq 'true' -and ![string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)
if (!$ci -and (!$AllowLocalIsolated -or !$ScratchRoot)) {
  throw 'Use this probe on a disposable GitHub runner, or explicitly point -AllowLocalIsolated -ScratchRoot at a new isolated local QA directory.'
}
$appDir = (Resolve-Path -LiteralPath $AppHome).Path
$source = (Resolve-Path -LiteralPath $SourceIcon).Path
if (!$ScratchRoot) { $ScratchRoot = $env:RUNNER_TEMP }
$scratch = (Resolve-Path -LiteralPath $ScratchRoot).Path.TrimEnd('\')
$scratchPrefix = $scratch + '\'
if (!$ci) {
  if ($scratch -eq $env:USERPROFILE -or $scratch -eq [IO.Path]::GetPathRoot($scratch).TrimEnd('\') -or
      !$appDir.StartsWith($scratchPrefix,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Local app and scratch paths are not isolated'
  }
  if (Test-Path -LiteralPath (Join-Path $appDir 'portable-data')) {
    throw 'Local package already contains a profile; use a fresh package'
  }
  if ($ShortcutPath -and !((Resolve-Path -LiteralPath $ShortcutPath).Path.StartsWith($scratchPrefix,[StringComparison]::OrdinalIgnoreCase))) {
    throw 'Never inspect a real installed or pinned shortcut in local mode'
  }
}
if ($ExpectedIconName -ne [IO.Path]::GetFileName($ExpectedIconName) -or
    !$ExpectedIconName.EndsWith('.ico',[StringComparison]::OrdinalIgnoreCase)) {
  throw 'Expected a plain sidecar icon filename'
}
$launcher = Join-Path $appDir 'MANGOnotes.exe'
$payloadDir = if ($PayloadHome) { (Resolve-Path -LiteralPath $PayloadHome).Path } else { $appDir }
if ($PayloadHome) {
  # The root selector and shortcut remain stable, while the actual child
  # process comes from exactly one versioned Setup payload.
  $pointer = Join-Path $appDir 'active-version.txt'
  if (!(Test-Path -LiteralPath $pointer -PathType Leaf)) { throw 'Missing versioned Setup pointer' }
  $tag = [IO.File]::ReadAllText($pointer)
  if ($tag -cnotmatch '^v(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$' -or
      ![string]::Equals($payloadDir,[IO.Path]::GetFullPath((Join-Path $appDir "versions\$tag")),[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Taskbar probe payload does not match the active Setup pointer'
  }
  if ((Get-Item -LiteralPath $payloadDir).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unsafe Setup payload reparse point' }
}
$childExe = Join-Path $payloadDir 'runtime\dotnet.exe'
$sidecar = Join-Path $appDir $ExpectedIconName
foreach ($file in @($launcher,$childExe,$sidecar,$source)) {
  if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Required taskbar test artifact missing: $file" }
}
$sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
$sidecarHash = (Get-FileHash -LiteralPath $sidecar -Algorithm SHA256).Hash
if ($sourceHash -ne $sidecarHash) { throw 'Packaged sidecar differs from source windows/app.ico' }
Write-Output "Taskbar sidecar SHA256 matches source: $sidecarHash"
$runScratch = if ($ci) { $scratch } else { Join-Path $scratch 'build' }
New-Item -ItemType Directory -Force $runScratch | Out-Null
$root = Join-Path $runScratch ('mango-taskbar-icon-' + [Guid]::NewGuid().ToString('N'))
$profile = Join-Path $root 'synthetic-library'
New-Item -ItemType Directory -Force $profile | Out-Null
if (Test-Path -LiteralPath (Join-Path $profile 'folio.sqlite')) { throw 'Expected a fresh synthetic profile' }

Add-Type -AssemblyName System.Drawing
if (!('MangoTaskbarIconProbe' -as [type])) {
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Text;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

public static class MangoTaskbarIconProbe {
  private delegate bool EnumProc(IntPtr hwnd,IntPtr lParam);
  [DllImport("user32.dll")]private static extern bool EnumWindows(EnumProc cb,IntPtr lParam);
  [DllImport("user32.dll")]private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)]private static extern int GetWindowText(IntPtr hwnd,StringBuilder s,int n);
  [DllImport("user32.dll",CharSet=CharSet.Unicode)]private static extern int GetClassName(IntPtr hwnd,StringBuilder s,int n);
  [DllImport("user32.dll",SetLastError=true)]private static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint msg,IntPtr wp,IntPtr lp,uint flags,uint timeout,out IntPtr result);
  [DllImport("user32.dll")]private static extern IntPtr CopyIcon(IntPtr h);
  [DllImport("user32.dll")]private static extern bool DestroyIcon(IntPtr h);
  [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)]private static extern IntPtr LoadImage(IntPtr h,string name,uint t,int cx,int cy,uint flags);
  [DllImport("shell32.dll",CharSet=CharSet.Unicode)]private static extern uint ExtractIconEx(string file,int n,IntPtr[] big,IntPtr[] small,uint count);
  public static IntPtr[] ForPid(uint expected) {
    var handles=new List<IntPtr>();
    EnumWindows((hwnd,lp)=>{uint p;GetWindowThreadProcessId(hwnd,out p);if(p==expected)handles.Add(hwnd);return true;},IntPtr.Zero);
    return handles.ToArray();
  }
  public static string Title(IntPtr h){var s=new StringBuilder(1024);GetWindowText(h,s,s.Capacity);return s.ToString();}
  public static string ClassName(IntPtr h){var s=new StringBuilder(256);GetClassName(h,s,s.Capacity);return s.ToString();}
  public static IntPtr GetIcon(IntPtr h,int kind){IntPtr result;return SendMessageTimeout(h,0x007F,new IntPtr(kind),IntPtr.Zero,2,3000,out result)==IntPtr.Zero?IntPtr.Zero:result;}
  public static Bitmap BitmapFor(IntPtr h){if(h==IntPtr.Zero)return null;IntPtr copy=CopyIcon(h);if(copy==IntPtr.Zero)return null;try{using(var i=Icon.FromHandle(copy)){return i.ToBitmap();}}finally{DestroyIcon(copy);}}
  public static Bitmap Expected(string f,int s){IntPtr h=LoadImage(IntPtr.Zero,f,1,s,s,16);if(h==IntPtr.Zero)throw new Exception("LoadImage expected failed");try{using(var i=Icon.FromHandle(h)){return i.ToBitmap();}}finally{DestroyIcon(h);}}
  public static Bitmap Extract(string f,bool small){var b=new IntPtr[1];var s=new IntPtr[1];uint n=ExtractIconEx(f,0,b,s,1);if(n==0)return null;try{return BitmapFor(small?s[0]:b[0]);}finally{if(b[0]!=IntPtr.Zero)DestroyIcon(b[0]);if(s[0]!=IntPtr.Zero)DestroyIcon(s[0]);}}
  public static string RequireMatch(Bitmap actual,Bitmap expected){
    int w=actual.Width,h=actual.Height;
    if(w!=expected.Width||h!=expected.Height||w!=h)throw new Exception("Unexpected icon dimensions");
    int exact=0,overlap=0,union=0;double alphaError=0,rgbError=0;
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){
      Color p=actual.GetPixel(x,y),q=expected.GetPixel(x,y);
      bool pe=p.A>16,qe=q.A>16;
      if(p.ToArgb()==q.ToArgb()||p.A==0&&q.A==0)exact++;
      if(pe||qe){union++;alphaError+=Math.Abs(p.A-q.A);}
      if(pe&&qe){overlap++;rgbError+=(Math.Abs(p.R-q.R)+Math.Abs(p.G-q.G)+Math.Abs(p.B-q.B))/3.0;}
    }
    if(union==0||overlap==0)throw new Exception("Empty icon");
    double iou=(double)overlap/union,mae=alphaError/union,colorMae=rgbError/overlap;
    string result=string.Format("size={0}x{1}; pixels={2}/{3}; alpha-mask IoU={4:F4}; alpha MAE={5:F2}; RGB MAE={6:F2}",w,h,exact,w*h,iou,mae,colorMae);
    // Exact pixel comparison at every intrinsic icon size. At other system
    // DPI sizes Windows may resample HICONs; still require matching silhouette
    // and source color instead of incorrectly passing any nonempty icon.
    bool intrinsic=w==16||w==24||w==32||w==48||w==64||w==128||w==256;
    if(intrinsic?exact!=w*h:(iou<0.90||mae>20||colorMae>8))throw new Exception("Icon pixels differ from source: "+result);
    if(actual.GetPixel(0,0).A!=0||actual.GetPixel(w-1,0).A!=0||actual.GetPixel(0,h-1).A!=0||actual.GetPixel(w-1,h-1).A!=0)
      throw new Exception("Expected transparent icon corners");
    return result;
  }

  [StructLayout(LayoutKind.Sequential)]struct PropertyKey {public Guid fmtid;public uint pid;}
  [StructLayout(LayoutKind.Explicit)]struct PropVariant {[FieldOffset(0)]public ushort vt;[FieldOffset(8)]public IntPtr pwszVal;[FieldOffset(16)]public IntPtr pad;}
  [ComImport,Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {[PreserveSig]int GetCount(out uint n);[PreserveSig]int GetAt(uint n,out PropertyKey k);[PreserveSig]int GetValue(ref PropertyKey k,out PropVariant pv);[PreserveSig]int SetValue(ref PropertyKey k,ref PropVariant pv);[PreserveSig]int Commit();}
  [ComImport,Guid("00021401-0000-0000-C000-000000000046")]class ShellLink{}
  [DllImport("shell32.dll")]static extern int SHGetPropertyStoreForWindow(IntPtr hwnd,ref Guid iid,[MarshalAs(UnmanagedType.Interface)]out IPropertyStore store);
  [DllImport("ole32.dll")]static extern int PropVariantClear(ref PropVariant pv);
  static string ReadValue(IPropertyStore store,uint pid){
    var k=new PropertyKey{fmtid=new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),pid=pid};PropVariant v;
    int hr=store.GetValue(ref k,out v);if(hr!=0)Marshal.ThrowExceptionForHR(hr);
    try{
      // Inno Setup persists PKEY_AppUserModel_ID as VT_BSTR (8), while
      // the live window property uses VT_LPWSTR (31). Both carry Unicode
      // strings, but BSTR must be decoded with its length prefix.
      if(v.pwszVal==IntPtr.Zero)return null;
      if(v.vt==31)return Marshal.PtrToStringUni(v.pwszVal);
      if(v.vt==8)return Marshal.PtrToStringBSTR(v.pwszVal);
      return null;
    }finally{PropVariantClear(ref v);}
  }
  public static string ReadWindowProperty(IntPtr h,uint pid){
    var iid=new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");IPropertyStore store;
    int hr=SHGetPropertyStoreForWindow(h,ref iid,out store);if(hr!=0)Marshal.ThrowExceptionForHR(hr);
    if(store==null)throw new Exception("Window IPropertyStore unavailable");
    try{return ReadValue(store,pid);}finally{Marshal.ReleaseComObject(store);}
  }
  public static string ReadShortcutAppId(string path){
    object link=new ShellLink();
    try{
      var persist=(IPersistFile)link;
      persist.Load(path,0); // STGM_READ
      var store=(IPropertyStore)link;
      return ReadValue(store,5);
    }finally{Marshal.FinalReleaseComObject(link);}
  }
}
"@
}
function Require-Icon([string]$Label,[System.Drawing.Bitmap]$Bitmap) {
  if ($null -eq $Bitmap) { throw "Required $Label icon was unavailable" }
  $reference = [MangoTaskbarIconProbe]::Expected($source,$Bitmap.Width)
  try {
    Write-Output ("$Label : " + [MangoTaskbarIconProbe]::RequireMatch($Bitmap,$reference))
    # Only the icon pixels, never the applications or desktop screenshot.
    $Bitmap.Save((Join-Path $root ($Label + '.png')),[System.Drawing.Imaging.ImageFormat]::Png)
  } finally { $reference.Dispose(); $Bitmap.Dispose() }
}
function Require-Path([string]$Actual,[string]$Expected,[string]$Label) {
  if ([string]::IsNullOrWhiteSpace($Actual) -or
      ![string]::Equals([IO.Path]::GetFullPath($Actual.Trim().Trim('"')),[IO.Path]::GetFullPath($Expected),[StringComparison]::OrdinalIgnoreCase)) {
    throw "$Label does not reference the expected file"
  }
}
function Require-IconLocation([string]$Actual,[string]$Expected,[string]$Label) {
  if ([string]::IsNullOrWhiteSpace($Actual)) { throw "$Label was empty" }
  $comma = $Actual.LastIndexOf(',')
  if ($comma -lt 0) { throw "$Label is missing the icon index" }
  $index = 0
  if (![int]::TryParse($Actual.Substring($comma+1).Trim(),[ref]$index) -or $index -ne 0) {
    throw "$Label must use the sidecar icon index 0"
  }
  Require-Path ($Actual.Substring(0,$comma)) $Expected $Label
}
$parent = Start-Process -FilePath $launcher -WorkingDirectory $appDir -ArgumentList @('--qa','--secondary-qa','--data-dir',('"'+$profile+'"')) -WindowStyle Hidden -PassThru
$hostPid = $null
try {
  $deadline = (Get-Date).AddSeconds(90)
  $db = Join-Path $profile 'folio.sqlite'
  $form = $null
  do {
    Start-Sleep -Seconds 2
    $parent.Refresh()
    $hostProcess = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($parent.Id)" |
      Where-Object { $_.ExecutablePath -eq $childExe } | Select-Object -First 1
    if ($hostProcess) { $hostPid = [uint32]$hostProcess.ProcessId }
    $windows = if ($hostPid) { [MangoTaskbarIconProbe]::ForPid($hostPid) } else { @() }
    $form = $windows | Where-Object {
      [MangoTaskbarIconProbe]::ClassName($_) -like 'WindowsForms*' -and [MangoTaskbarIconProbe]::Title($_)
    } | Select-Object -First 1
  } while (!$parent.HasExited -and (!$form -or !(Test-Path -LiteralPath $db)) -and (Get-Date) -lt $deadline)
  if ($parent.HasExited -or !$form -or !(Test-Path -LiteralPath $db)) { throw 'Synthetic packaged host window/database did not initialize' }
  Start-Sleep -Seconds 2
  if ([MangoTaskbarIconProbe]::ReadWindowProperty($form,5) -ne 'MANGOnotes.App') { throw 'Window AppUserModelID changed' }
  Require-Path ([MangoTaskbarIconProbe]::ReadWindowProperty($form,2)) $launcher 'RelaunchCommand'
  Require-IconLocation ([MangoTaskbarIconProbe]::ReadWindowProperty($form,3)) $sidecar 'RelaunchIconResource'
  if ([MangoTaskbarIconProbe]::ReadWindowProperty($form,4) -ne 'MANGOnotes') { throw 'Window relaunch display name changed' }
  Write-Output 'Runtime AppUserModelID, relaunch command, independent .ico, and display name verified.'
  Require-Icon 'WM_GETICON_BIG' ([MangoTaskbarIconProbe]::BitmapFor([MangoTaskbarIconProbe]::GetIcon($form,1)))
  Require-Icon 'WM_GETICON_SMALL' ([MangoTaskbarIconProbe]::BitmapFor([MangoTaskbarIconProbe]::GetIcon($form,0)))
  $small2 = [MangoTaskbarIconProbe]::GetIcon($form,2)
  if ($small2 -ne [IntPtr]::Zero) { Require-Icon 'WM_GETICON_SMALL2' ([MangoTaskbarIconProbe]::BitmapFor($small2)) }
  Require-Icon 'Launcher_resource_big' ([MangoTaskbarIconProbe]::Extract($launcher,$false))
  Require-Icon 'Launcher_resource_small' ([MangoTaskbarIconProbe]::Extract($launcher,$true))
  Require-Icon 'Sidecar_resource_big' ([MangoTaskbarIconProbe]::Extract($sidecar,$false))
  Require-Icon 'Sidecar_resource_small' ([MangoTaskbarIconProbe]::Extract($sidecar,$true))
} finally {
  if (!$parent.HasExited) {
    $children = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($parent.Id)" |
      Where-Object { $_.ExecutablePath -eq $childExe }
    foreach ($child in $children) {
      $cp = Get-Process -Id $child.ProcessId -ErrorAction SilentlyContinue
      if ($cp -and !$cp.HasExited) {
        if ($cp.CloseMainWindow()) { [void]$cp.WaitForExit(6000) }
        if (!$cp.HasExited) { Stop-Process -Id $cp.Id }
      }
    }
    if (!$parent.WaitForExit(5000)) { Stop-Process -Id $parent.Id }
  }
}

if ($ShortcutPath) {
  $link = (Resolve-Path -LiteralPath $ShortcutPath).Path
  $shell = New-Object -ComObject WScript.Shell
  $shortcut = $shell.CreateShortcut($link) # read-only: do not call Save()
  try {
    Require-Path $shortcut.TargetPath $launcher 'Start shortcut TargetPath'
    Require-IconLocation $shortcut.IconLocation $sidecar 'Start shortcut IconLocation'
    try {
      $id = [MangoTaskbarIconProbe]::ReadShortcutAppId($link)
      if ($id -ne 'MANGOnotes.App') { throw 'Start shortcut AppUserModelID changed or missing' }
      Write-Output 'Start shortcut AppUserModelID=MANGOnotes.App verified.'
    } catch [System.Runtime.InteropServices.COMException] {
      # Older shell implementations may not expose IPropertyStore. This is
      # the only optional assertion; an accessible but empty/wrong ID fails.
      Write-Warning ('Start shortcut AppUserModelID property inaccessible: ' + $_.Exception.HResult)
    }
    Write-Output 'Start shortcut target and sidecar resource verified; shortcut not modified.'
  } finally {
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut)
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)
  }
}
Write-Output "Windows taskbar runtime/sidecar verification PASS. Isolated icon-only evidence: $root"
