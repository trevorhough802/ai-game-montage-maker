; Inno Setup script for the Windows installer. release.yml runs:
;   iscc /DAppVersion=0.2.0 /DSourceDir=...\\Release /DOutputDir=dist app\\windows\\installer.iss
; Everything the app needs (engine, FFmpeg with NVENC/QSV/AMF, media player
; libraries, Visual C++ runtime) is inside SourceDir, so nothing is downloaded
; later. Installs per user, so no admin prompt.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif

[Setup]
AppId={{6F1C3B5E-8D2A-4F7B-9C41-2E5A7D0B9F13}
AppName=Montage Maker
AppVersion={#AppVersion}
AppPublisher=Montage Maker
DefaultDirName={localappdata}\Programs\Montage Maker
DefaultGroupName=Montage Maker
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=MontageMaker-windows-x64-setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\montage_maker.exe
ChangesAssociations=yes
ChangesEnvironment=yes
CloseApplications=yes

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked
Name: "addtopath"; Description: "Add the gmm command-line tool to PATH"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Montage Maker"; Filename: "{app}\montage_maker.exe"
Name: "{autodesktop}\Montage Maker"; Filename: "{app}\montage_maker.exe"; Tasks: desktopicon

[Registry]
; Double-clicking a .gmmproj opens it in the app.
Root: HKCU; Subkey: "Software\Classes\.gmmproj"; ValueType: string; ValueData: "MontageMaker.Project"; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\MontageMaker.Project"; ValueType: string; ValueData: "Montage Maker project"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\MontageMaker.Project\DefaultIcon"; ValueType: string; ValueData: "{app}\montage_maker.exe,0"
Root: HKCU; Subkey: "Software\Classes\MontageMaker.Project\shell\open\command"; ValueType: string; ValueData: """{app}\montage_maker.exe"" ""%1"""

; Per-user PATH entry so `gmm` works in any new terminal (removed on uninstall).
Root: HKCU; Subkey: "Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Tasks: addtopath; Check: NeedsAddPath(ExpandConstant('{app}'))

[Run]
Filename: "{app}\montage_maker.exe"; Description: "Open Montage Maker"; Flags: nowait postinstall skipifsilent

[Code]
function NeedsAddPath(Dir: string): Boolean;
var
  Paths: string;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths) then
  begin
    Result := True;
    exit;
  end;
  Result := Pos(';' + Uppercase(Dir) + ';', ';' + Uppercase(Paths) + ';') = 0;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Paths, Dir: string;
  P: Integer;
begin
  if CurUninstallStep <> usPostUninstall then
    exit;
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths) then
    exit;
  Dir := ExpandConstant('{app}');
  P := Pos(';' + Uppercase(Dir), Uppercase(Paths));
  if P > 0 then
  begin
    Delete(Paths, P, Length(Dir) + 1);
    RegWriteExpandStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', Paths);
  end;
end;
