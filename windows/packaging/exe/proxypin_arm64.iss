; Inno Setup script for the Windows ARM64 installer, used by
; .github/workflows/windows-arm64.yml. Mirrors make_config.yaml / inno_setup.sas
; (same AppId, so it upgrades an existing ProxyPin install) but installs only on
; ARM64 Windows, in 64-bit mode.
;
; Pass on the ISCC command line:
;   /DAppVersion=1.4.2
;   /DSourceDir=<path to build\windows\arm64\runner\Release>
;   /DOutputDir=<where to write the installer>
;   /DOutputBaseFilename=proxypin-windows-arm64-1.4.2

#ifndef AppVersion
  #error AppVersion must be defined, e.g. /DAppVersion=1.4.2
#endif
#ifndef SourceDir
  #error SourceDir must be defined: the flutter build windows Release folder
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "proxypin-windows-arm64-" + AppVersion
#endif

#define AppName "ProxyPin"
#define AppPublisher "ProxyPin"
#define AppUrl "https://github.com/wanghongenpin/proxypin"
#define AppExeName "ProxyPin.exe"

[Setup]
AppId={{502cbca5-a7f1-4f8f-894d-9820bac2e36f}
AppVersion={#AppVersion}
AppName={#AppName}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}
AppUpdatesURL={#AppUrl}
DefaultDirName={autopf}\ProxyPin
DisableProgramGroupPage=yes
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
Compression=lzma
SolidCompression=yes
SetupIconFile=..\..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
WizardStyle=modern
CloseApplications=force
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#if FileExists(AddBackslash(CompilerPath) + "Languages\ChineseSimplified.isl")
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkablealone

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
