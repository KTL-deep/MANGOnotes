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

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Excludes: "portable.mode"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\MANGOnotes"; Filename: "{app}\MANGOnotes.exe"; AppUserModelID: "MANGOnotes.App"; IconFilename: "{app}\MANGOnotes-taskbar-outline-v1.ico"; IconIndex: 0
Name: "{autodesktop}\MANGOnotes"; Filename: "{app}\MANGOnotes.exe"; AppUserModelID: "MANGOnotes.App"; IconFilename: "{app}\MANGOnotes-taskbar-outline-v1.ico"; IconIndex: 0; Tasks: desktopicon

[Run]
Filename: "{app}\MANGOnotes.exe"; Description: "{cm:LaunchProgram,MANGOnotes}"; Flags: nowait postinstall skipifsilent
