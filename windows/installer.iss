#ifndef MyAppVersion
  #define MyAppVersion "1.1.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\packages\MANGOnotes-Windows"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
AppId={{8F6C1B5D-4A2E-4E8B-9D31-6F0E4F9C2B10}
AppName=MANGOnotes
AppVersion={#MyAppVersion}
AppPublisher=MANGOnotes
DefaultDirName={autopf}\MANGOnotes
DefaultGroupName=MANGOnotes
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir={#OutputDir}
OutputBaseFilename=MANGOnotes-Windows-x64-Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
SetupIconFile=app.ico
UninstallDisplayIcon={app}\MANGOnotes.exe
CloseApplications=yes
RestartApplications=no
UninstallLogMode=append
SetupMutex=MANGOnotes.Setup.Versioned,Global\MANGOnotes.Setup.Versioned

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Stable root launcher and icon are only changed by an explicitly manual install.
Source: "{#SourceDir}\MANGOnotes.exe"; DestDir: "{app}"; Flags: ignoreversion; Check: IsManualInstall
Source: "{#SourceDir}\MANGOnotes-taskbar-outline-v1.ico"; DestDir: "{app}"; Flags: ignoreversion; Check: IsManualInstall
; Manual install/repair has normal Inno overwrite semantics in the selected version.
Source: "{#SourceDir}\*"; DestDir: "{app}\versions\v{#MyAppVersion}"; Excludes: "portable.mode,MANGOnotes-package-manifest-v1.json,MANGOnotes-package-manifest-v1.sig"; Flags: ignoreversion recursesubdirs createallsubdirs; Check: IsManualInstall
; An automatic update uses a fresh version directory and never overwrites a file.
Source: "{#SourceDir}\*"; DestDir: "{app}\versions\v{#MyAppVersion}"; Excludes: "portable.mode,MANGOnotes-package-manifest-v1.json,MANGOnotes-package-manifest-v1.sig"; Flags: ignoreversion recursesubdirs createallsubdirs onlyifdoesntexist; Check: IsAutomaticUpdate

[Icons]
Name: "{autoprograms}\MANGOnotes"; Filename: "{app}\MANGOnotes.exe"; AppUserModelID: "MANGOnotes.App"; IconFilename: "{app}\MANGOnotes-taskbar-outline-v1.ico"; IconIndex: 0
Name: "{autodesktop}\MANGOnotes"; Filename: "{app}\MANGOnotes.exe"; AppUserModelID: "MANGOnotes.App"; IconFilename: "{app}\MANGOnotes-taskbar-outline-v1.ico"; IconIndex: 0; Tasks: desktopicon

[Run]
Filename: "{app}\MANGOnotes.exe"; Description: "{cm:LaunchProgram,MANGOnotes}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Only exact app-owned generated metadata; never recurse or delete recovery data.
Type: files; Name: "{app}\active-version.txt"
Type: files; Name: "{app}\.mango-update-root.lock"

[Code]
const
  InvalidAttributes = $FFFFFFFF;
  MoveReplaceExisting = $1;
  MoveWriteThrough = $8;

function GetFileAttributesW(FileName: String): Cardinal;
  external 'GetFileAttributesW@kernel32.dll stdcall';
function MoveFileExW(ExistingFileName, NewFileName: String; Flags: Cardinal): Boolean;
  external 'MoveFileExW@kernel32.dll stdcall';

function IsAutomaticUpdate: Boolean;
begin
  Result := ExpandConstant('{param:MANGO_AUTOUPDATE|0}') = '1';
end;

function IsMetadataRepair: Boolean;
begin
  Result := ExpandConstant('{param:MANGO_METADATA_ONLY|0}') = '1';
end;

function IsManualInstall: Boolean;
begin
  Result := not IsAutomaticUpdate and not IsMetadataRepair;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var Root, Pointer, Expected, VersionDir: String;
    Current: AnsiString;
begin
  Result := '';
  Root := ExpandConstant('{app}');
  { Setup must not be installed over a Portable profile or marker. }
  if (GetFileAttributesW(Root + '\portable.mode') <> InvalidAttributes) or
     (GetFileAttributesW(Root + '\portable-data') <> InvalidAttributes) then begin
    Result := 'Choose a separate installation folder; this folder contains a Portable installation.';
    exit;
  end;
  if IsManualInstall then begin
    if GetFileAttributesW(Root + '\MANGOnotes-update.pending') <> InvalidAttributes then
      Result := 'An update recovery is pending. Recover the previous installation first.';
    exit;
  end;
  Pointer := Root + '\active-version.txt';
  VersionDir := Root + '\versions\v{#MyAppVersion}';
  Expected := ExpandConstant('{param:MANGO_EXPECT_ACTIVE|}');
  { Automatic repair/install is restricted to an already versioned, current-user
    installation. The external helper owns the exclusive root lease and marker. }
  if IsAdminInstallMode or (IsAutomaticUpdate and IsMetadataRepair) or
     (Expected = '') or not FileExists(Root + '\MANGOnotes-update.pending') or
     not FileExists(Root + '\MANGOnotes.exe') or
     not LoadStringFromFile(Pointer, Current) or (Current <> Expected) then begin
    Result := 'Automatic update requires a verified current-user versioned installation.';
    exit;
  end;
  if IsAutomaticUpdate then begin
    if GetFileAttributesW(VersionDir) <> InvalidAttributes then
      Result := 'Candidate version path already exists. Manual recovery is required.';
  end else if not DirExists(VersionDir) or
      not FileExists(VersionDir + '\MANGOnotes-setup-package-manifest-v1.json') then
    Result := 'Previous version payload is unavailable for repair.';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var Root, Pointer, Temporary: String;
begin
  if CurStep <> ssPostInstall then
    exit;
  { Only an explicitly manual install activates its own version. Automatic
    updater switches this pointer only after validating the exact signed package,
    registration and shortcuts. Metadata repair never changes the pointer. }
  if not IsManualInstall then
    exit;
  Root := ExpandConstant('{app}');
  Pointer := Root + '\active-version.txt';
  Temporary := Root + '\.mango-active-version.tmp';
  if GetFileAttributesW(Temporary) <> InvalidAttributes then
    RaiseException('Version pointer temporary path already exists.');
  if not SaveStringToFile(Temporary, 'v{#MyAppVersion}', False) or
     not MoveFileExW(Temporary, Pointer, MoveReplaceExisting or MoveWriteThrough) then
    RaiseException('Could not activate installed version.');
  if not FileExists(Root + '\.mango-update-root.lock') then
    if not SaveStringToFile(Root + '\.mango-update-root.lock', '', False) then
      RaiseException('Could not create update lease.');
end;

function InitializeUninstall(): Boolean;
begin
  { Recovery state is not an owned install artifact. Do not remove active files
    or pointer/lease while an update transaction needs recovery. }
  Result := GetFileAttributesW(ExpandConstant('{app}') + '\MANGOnotes-update.pending') = InvalidAttributes;
  if not Result then
    Log('Uninstall refused: an update recovery is pending.');
end;