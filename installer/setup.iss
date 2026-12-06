#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{7B1F3C52-5C0E-4B7B-9A55-0A1B2C3D4E5F}
AppName=PharmShop VPN
AppVersion={#AppVersion}
AppPublisher=PharmShop
DefaultDirName={autopf}\PharmShop VPN
DefaultGroupName=PharmShop VPN
OutputDir=..
OutputBaseFilename=PharmShop-VPN-Setup-{#AppVersion}
SetupIconFile=..\assets\app_icon.ico
UninstallDisplayIcon={app}\pharmshop_vpn.exe
Compression=lzma2
SolidCompression=yes
PrivilegesRequired=admin
MinVersion=6.1
CloseApplications=yes
RestartApplications=no
ArchitecturesInstallIn64BitMode=x64compatible

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Ярлык на рабочем столе"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\PharmShop VPN"; Filename: "{app}\pharmshop_vpn.exe"
Name: "{autodesktop}\PharmShop VPN"; Filename: "{app}\pharmshop_vpn.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\pharmshop_vpn.exe"; Description: "Запустить PharmShop VPN"; Flags: nowait postinstall skipifsilent
