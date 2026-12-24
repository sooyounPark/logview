; 로그뷰 윈도우 설치 파일 (Inno Setup 6)
; 관리자 권한 없이 사용자 폴더에 설치하고, 시작 메뉴와 "연결 프로그램" 목록에 넣는다.
; 빌드: iscc /DAppVersion=1.1.0 /DSourceExe=..\build\win-x64\LogView.exe installer.iss

#ifndef AppVersion
  #define AppVersion "1.2.0"
#endif
#ifndef SourceExe
  #define SourceExe "..\build\win-x64\LogView.exe"
#endif

[Setup]
AppId={{6B0F3E2A-58C4-4F1B-9C55-2E7A4D1C9B21}
AppName=로그뷰
AppVersion={#AppVersion}
AppPublisher=LogView
AppPublisherURL=https://github.com/sooyounPark/logview
DefaultDirName={localappdata}\Programs\LogView
DefaultGroupName=로그뷰
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=LogView-{#AppVersion}-windows-setup
SetupIconFile=LogView\app.ico
UninstallDisplayIcon={app}\LogView.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
ChangesAssociations=yes
CloseApplications=yes

[Languages]
#if FileExists(AddBackslash(CompilerPath) + "Languages\Korean.isl")
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
#else
Name: "english"; MessagesFile: "compiler:Default.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "바탕 화면에 바로 가기 만들기"; Flags: unchecked

[Files]
Source: "{#SourceExe}"; DestDir: "{app}"; DestName: "LogView.exe"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\로그뷰"; Filename: "{app}\LogView.exe"
Name: "{autodesktop}\로그뷰"; Filename: "{app}\LogView.exe"; Tasks: desktopicon

[Registry]
; "연결 프로그램"에 로그뷰가 뜨게 한다. 기본 앱 지정은 윈도우 정책상 사용자가 직접 고른다.
Root: HKCU; Subkey: "Software\Classes\LogView.Document"; ValueType: string; ValueData: "텍스트 문서"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\LogView.Document\DefaultIcon"; ValueType: string; ValueData: """{app}\LogView.exe"",0"
Root: HKCU; Subkey: "Software\Classes\LogView.Document\shell\open\command"; ValueType: string; ValueData: """{app}\LogView.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "로그뷰"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\shell\open\command"; ValueType: string; ValueData: """{app}\LogView.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Classes\.txt\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".txt"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.log\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".log"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.json\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".json"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.xml\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".xml"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.yml\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".yml"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.yaml\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".yaml"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.sql\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".sql"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.csv\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".csv"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.tsv\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".tsv"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.ini\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".ini"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.conf\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".conf"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.cfg\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".cfg"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.properties\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".properties"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.md\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".md"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.out\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".out"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.err\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".err"; ValueData: ""
; 워드·엑셀·파워포인트 미리 보기(연결 프로그램 목록에만 추가)
Root: HKCU; Subkey: "Software\Classes\.docx\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".docx"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.xlsx\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".xlsx"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\.pptx\OpenWithProgids"; ValueType: string; ValueName: "LogView.Document"; ValueData: ""; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Classes\Applications\LogView.exe\SupportedTypes"; ValueType: string; ValueName: ".pptx"; ValueData: ""

[Run]
Filename: "{app}\LogView.exe"; Description: "로그뷰 실행"; Flags: nowait postinstall skipifsilent
