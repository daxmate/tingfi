; TingFi Spike — Inno Setup 6 脚本（per-user 安装，非 MSIX）
; 用法：iscc tingfi-spike.iss
;       iscc /DPublishDir=C:\path\to\publish /DOutputDir=C:\path\to\out tingfi-spike.iss
; 相对路径以本 .iss 所在目录（windows/installer）为基准。

#define AppName "TingFi Spike"
#define AppVersion "0.1.0"

#ifndef PublishDir
  #define PublishDir "..\publish"
#endif

#ifndef OutputDir
  #define OutputDir "Output"
#endif

[Setup]
AppId={{3F1B8C42-5D7A-4E61-9B2C-0A6D5E8F4173}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=TingFi
DefaultDirName={localappdata}\Programs\TingFiSpike
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir={#OutputDir}
OutputBaseFilename=TingFi-Spike-Setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayName={#AppName} {#AppVersion}
UninstallDisplayIcon={app}\TingFi.Spike.exe
MinVersion=10.0.17763

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加任务："; Flags: unchecked

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\TingFi.Spike.exe"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\TingFi.Spike.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\TingFi.Spike.exe"; Description: "启动 {#AppName}"; Flags: nowait postinstall skipifsilent
