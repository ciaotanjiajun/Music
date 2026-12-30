#define AppName "音乐"
; 版本号口径：CalVer 日期版 / 序号版（见 src\lib\src\app_version.dart）
; 日期版只有日期（2026.12.19）；序号版在日期后加 .N（N = 当天第 N 版，如 2026.12.19.2）。
; 一律用 _setup\set_version.ps1 -Channel release|debug 写入，勿手改。
; AppFull = 用户可见版本（文件名用）；AppVer4 = 安装包资源四段版本（日期版补 .0）。
#define AppVersion "2026.12.31"
#define AppFull "2026.12.31.1"
#define AppVer4 "2026.12.31.1"
#define AppExeName "music.exe"
#define SrcDir "D:\music\程序"

[Setup]
AppId={{8B5CF6C1-2026-1206-PLAYER-A1B2C3D4E5F6}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=Rinagi
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
; 直接产出更新通道约定的资产名（ASCII、带版本），不再手工改名
OutputDir=D:\music\发布\release
OutputBaseFilename=Music-Setup-{#AppFull}-x64
Compression=lzma2
SolidCompression=yes
; 升级方式：装之前强制关闭正在运行的播放器（解除文件占用），装完自动重启它；
; 若检测到已装旧版，[Code] 会先自动静默卸载旧版再全新安装，杜绝旧文件残留。
CloseApplications=force
RestartApplications=yes
ArchitecturesInstallIn64BitMode=x64
SetupIconFile=..\src\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName},0
WizardStyle=modern
; 安装包自身的版本资源（四段纯数字，Windows 属性页与卸载列表读取）
VersionInfoVersion={#AppVer4}
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppVer4}
VersionInfoCompany=Rinagi
VersionInfoDescription={#AppName} 安装程序
VersionInfoCopyright=Copyright (C) 2026 Rinagi

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "附加快捷方式："

[Files]
Source: "{#SrcDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
; 显式指定 IconFilename/IconIndex：快捷方式不能留空 IconLocation，否则更新覆盖 exe 后
; 容易回退成系统默认白页图标或命中旧 Shell 图标缓存。
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"; IconIndex: 0
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; IconFilename: "{app}\{#AppExeName}"; IconIndex: 0; Tasks: desktopicon

; ==== 音频文件关联：「打开方式 / 选择应用」里出现「音乐」，双击直接播放 ====
; Root: HKA 随 PrivilegesRequired=lowest 落到 HKCU（绿色 per-user 安装，不需要管理员）。
[Registry]
; 1) 在「打开方式」对话框注册可执行程序（这是「选择应用」列表的来源）
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "{#AppName}"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\shell\open\command"; ValueType: string; ValueData: """{app}\{#AppExeName}"" ""%1"""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".mp3"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".flac"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".wav"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".m4a"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".aac"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".ogg"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".opus"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\{#AppExeName}\SupportedTypes"; ValueType: string; ValueName: ".wma"; ValueData: ""
; 2) ProgId：双击音频 → 启动 {app}\music.exe "%1"（main() 接参数直接播放）
Root: HKA; Subkey: "Software\Classes\Music.audio"; ValueType: string; ValueData: "{#AppName} 音频文件"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Music.audio\DefaultIcon"; ValueType: string; ValueData: "{app}\{#AppExeName},0"
Root: HKA; Subkey: "Software\Classes\Music.audio\shell\open\command"; ValueType: string; ValueData: """{app}\{#AppExeName}"" ""%1"""
; 2b) 历史 ProgId 兼容：旧版曾注册 CloudPlayer.audio，用户早先点「始终使用」留下的
;     UserChoice 仍指向它；补齐该 ProgId 后这些受系统保护的 UserChoice 立即重新生效
;    （不改写 UserChoice 与它的 Hash，只补齐 ProgId 本体与 OpenWithProgids）。
Root: HKA; Subkey: "Software\Classes\CloudPlayer.audio"; ValueType: string; ValueData: "{#AppName} 音频文件"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\CloudPlayer.audio\DefaultIcon"; ValueType: string; ValueData: "{app}\{#AppExeName},0"
Root: HKA; Subkey: "Software\Classes\CloudPlayer.audio\shell\open\command"; ValueType: string; ValueData: """{app}\{#AppExeName}"" ""%1"""
Root: HKA; Subkey: "Software\Classes\.mp3\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.flac\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.wav\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.m4a\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.aac\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.ogg\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.opus\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.wma\OpenWithProgids"; ValueType: string; ValueName: "CloudPlayer.audio"; ValueData: ""; Flags: uninsdeletevalue
; 3) 各扩展名挂 OpenWithProgids → 保证出现在「选择应用」并可设为默认
Root: HKA; Subkey: "Software\Classes\.mp3\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.flac\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.wav\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.m4a\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.aac\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.ogg\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.opus\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.wma\OpenWithProgids"; ValueType: string; ValueName: "Music.audio"; ValueData: ""; Flags: uninsdeletevalue
; 4) RegisteredApplications + Capabilities → 「设置 → 默认应用」里可搜到「音乐」
Root: HKA; Subkey: "Software\Music\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "{#AppName}"
Root: HKA; Subkey: "Software\Music\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "{#AppName}——本地与网易云音乐播放器"
Root: HKA; Subkey: "Software\Music\Capabilities"; ValueType: string; ValueName: "ApplicationIcon"; ValueData: "{app}\{#AppExeName},0"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".mp3"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".flac"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wav"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".m4a"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".aac"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".ogg"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".opus"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\Music\Capabilities\FileAssociations"; ValueType: string; ValueName: ".wma"; ValueData: "Music.audio"
Root: HKA; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "{#AppName}"; ValueData: "Software\Music\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#AppExeName}"; Description: "启动 {#AppName}"; Flags: nowait postinstall skipifsilent

[Code]
// ==== 重复安装：自动静默卸载旧版 → 全新安装（避免旧 DLL / 旧界面逻辑残留）====
function GetUninstallString(): String;
var
  sUnInstPath: String;
  sUnInstallString: String;
begin
  // 本程序 AppId = {8B5CF6C1-2026-1206-PLAYER-A1B2C3D4E5F6}，卸载信息固定在 <AppId>_is1
  sUnInstPath := 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{8B5CF6C1-2026-1206-PLAYER-A1B2C3D4E5F6}_is1';
  sUnInstallString := '';
  if not RegQueryStringValue(HKCU, sUnInstPath, 'UninstallString', sUnInstallString) then
    RegQueryStringValue(HKLM, sUnInstPath, 'UninstallString', sUnInstallString);
  Result := sUnInstallString;
end;

function IsUpgrade(): Boolean;
begin
  Result := GetUninstallString() <> '';
end;

procedure UnInstallOldVersion();
var
  sUnInstallString: String;
  iResultCode: Integer;
begin
  sUnInstallString := GetUninstallString();
  if sUnInstallString <> '' then begin
    sUnInstallString := RemoveQuotes(sUnInstallString);
    // 静默卸载旧版：不提示、不重启；卸载器清掉旧文件后，本安装即为全新安装
    Exec(sUnInstallString, '/SILENT /NORESTART /SUPPRESSMSGBOXES', '', SW_HIDE, ewWaitUntilTerminated, iResultCode);
  end;
end;

procedure SHChangeNotify(wEventId: Longint; uFlags: Cardinal; dwItem1, dwItem2: Longint);
  external 'SHChangeNotify@shell32.dll stdcall';

procedure RefreshShellIcons();
var
  iResultCode: Integer;
begin
  // 更新覆盖 exe 后主动通知 Shell 刷新关联/快捷方式图标缓存；再调 ie4uinit 刷新图标缓存。
  SHChangeNotify($08000000, $1000, 0, 0);
  if FileExists(ExpandConstant('{sys}\ie4uinit.exe')) then
    Exec(ExpandConstant('{sys}\ie4uinit.exe'), '-show', '', SW_HIDE, ewNoWait, iResultCode);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then begin
    if IsUpgrade() then
      UnInstallOldVersion();
  end else if CurStep = ssPostInstall then begin
    RefreshShellIcons();
  end;
end;
