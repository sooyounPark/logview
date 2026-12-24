# 로그뷰

수 GB짜리 로그도 바로 열리는 맥·윈도우용 텍스트 편집기입니다. 가볍고, 앱을 껐다 켜도 열어 둔 탭과 저장하지 않은 내용이 그대로 남습니다.

![로그뷰 화면](docs/screenshot.png)

## 이런 때 쓰려고 만들었습니다

- json·xml·로그 파일을 더블클릭할 때마다 Xcode 같은 무거운 앱이 떠서 메모리를 잡는 게 싫을 때
- 서버에서 받은 1GB 넘는 로그를 열어 원하는 줄을 찾아야 할 때
- EUC-KR로 저장된 옛 한글 파일이 깨져 보일 때

## 기능

**큰 파일**
- 32MB가 넘는 파일은 읽기 전용 보기로 엽니다. 파일 전체를 메모리에 올리지 않고 화면에 보이는 줄만 읽습니다.
- 1.1GB·1200만 줄 로그 기준으로 줄 세기 약 0.3초, 메모리 약 70MB(M 시리즈 맥, 파일이 디스크 캐시에 있을 때).
- 검색(이전·다음, 끝에 닿으면 처음부터, 대소문자 무시는 검색칸 돋보기 메뉴), 줄 번호로 이동, 여러 줄 골라 복사.
- **끝까지 따라가기**: 계속 쌓이는 로그의 새 줄을 실시간으로 보여 줍니다. 위로 스크롤하면 저절로 멈추고 새로 붙은 줄 수를 알려 주며, ⌘↓로 맨 아래에 가면 다시 따라갑니다. 로그가 교체(rotate)되면 다시 열고 안내합니다.
- **로그 단계 색**(보기 메뉴, 기본 끔): ERROR·FATAL은 빨강, WARN은 주황 글자로 보여 줍니다. 일반 편집기에서도 같습니다.

**껐다 켜도 그대로**
- 열린 탭, 저장하지 않은 글, 커서 위치를 1초 안에 따로 보관하고 다음 실행 때 되살립니다.
- 앱을 끌 때 "저장할까요?"라고 묻지 않습니다. 탭을 직접 닫을 때만 묻습니다.
- 보관 위치: `~/Library/Application Support/Memopad/`

**한글·인코딩**
- UTF-8, UTF-8 BOM, EUC-KR(CP949), UTF-16을 자동으로 알아봅니다. 다른 인코딩으로 다시 읽을 수도 있습니다.
- 저장할 때 원래 인코딩과 줄 끝(LF/CRLF)을 그대로 지킵니다. 원래 인코딩으로 못 쓰는 글자가 있으면 UTF-8로 저장할지 묻습니다.

**편집**
- 탭, 줄 번호, 찾기·바꾸기, 줄로 이동, 자동 줄 바꿈 켜고 끄기, 글자 크기 조절.
- 창에 파일을 끌어다 놓으면 새 탭으로 열립니다.

**그림**
- png·jpg·gif·bmp·tiff·heic 같은 그림 파일은 글자 대신 그림으로 보여 줍니다. 처음에는 창에 맞춰 보이고, 확대·축소 단축키(맥 ⌘+ ⌘- ⌘0, 윈도우 Ctrl+휠·Ctrl± Ctrl+0)로 크기를 바꿉니다. svg는 글자 편집기로 엽니다.

**워드·엑셀·파워포인트**
- docx·xlsx·pptx 같은 오피스 문서를 Word·Excel·PowerPoint를 띄우지 않고 미리 봅니다. 확대·축소(⌘/Ctrl+휠, ⌘± / Ctrl±)와 찾기(⌘F / Ctrl+F)가 됩니다.
- 미리 보기라 글꼴·쪽 나눔·칸 너비가 원본과 다를 수 있습니다. 위쪽 버튼으로 원래 앱에서 열 수 있습니다.
- 맥에서는 Word 문서의 글자를 바로 고쳐 저장할 수 있습니다(표·그림·서식은 그대로 둠).

## 설치

[Releases](https://github.com/sooyounPark/logview/releases) 에서 받습니다.

**맥** (macOS 14 이상, 인텔·애플 실리콘 모두)
1. `LogView-<버전>-mac.dmg` 를 열고 로그뷰를 Applications 폴더로 끌어다 놓습니다.
2. 처음 열 때 "Apple이 확인할 수 없습니다" 창이 뜨면 **완료**를 누르고, 시스템 설정 > 개인정보 보호 및 보안 맨 아래에서 **그래도 열기**를 누릅니다. 개인이 만든 앱이라 Apple 유료 서명이 없어서 한 번 거치는 단계입니다.

**윈도우** (윈도우 10·11, 64비트)
1. `LogView-<버전>-windows-setup.exe` 를 실행합니다. 관리자 권한 없이 내 사용자 폴더에 설치되고, 시작 메뉴와 "연결 프로그램" 목록에 들어갑니다.
2. "Windows의 PC 보호" 창이 뜨면 **추가 정보** > **실행**을 누릅니다(코드 서명 인증서가 없어서 뜹니다).
3. 설치 없이 쓰려면 `LogView-<버전>-windows-portable.zip` 을 풀어 `LogView.exe` 를 실행합니다.

### 기본 앱으로 쓰기

- 맥: Finder에서 파일을 고르고 ⌘I(정보 가져오기) > "다음으로 열기"에서 로그뷰 선택 > **모두 변경**.
- 윈도우: 파일을 오른쪽 클릭 > 연결 프로그램 > 다른 앱 선택 > 로그뷰 > **항상**.

### Orca 플러그인

[Orca](https://orca.dev) 를 쓴다면 설정 → 플러그인에서 **로그뷰**를 찾아 설치하세요([orca-logview](https://github.com/sooyounPark/orca-logview)). 오른쪽 칸에 지금 작업공간의 로그·텍스트·그림 파일이 최근 바뀐 순으로 나오고, 누르면 로그뷰에서 탭으로 열립니다.

### 다른 프로그램의 "Open in" 메뉴에 넣기 (Orca 등)

Orca: 설정 > Open in menu > **Custom app** 에서 이름 `로그뷰`, 명령은 아래처럼 넣으면 파일 탐색기 오른쪽 클릭 > Open in > 로그뷰 로 열립니다. 로그뷰가 떠 있으면 그 창에 탭으로 열립니다. 폴더를 이렇게 열면 그 폴더에 저장할 새 문서가 열립니다(⌘S/Ctrl+S 하면 그 폴더가 먼저 보임).

- 맥: `open -a "/Applications/로그뷰.app"`
- 윈도우: `%LOCALAPPDATA%\Programs\LogView\LogView.exe` 를 펼친 전체 경로(예: `C:\Users\<이름>\AppData\Local\Programs\LogView\LogView.exe`)

### 직접 빌드

```sh
git clone https://github.com/sooyounPark/logview.git
cd logview
./build.sh                      # 맥: 빌드 후 /Applications/로그뷰.app 에 설치 (Xcode 명령행 도구만 있으면 됨)
scripts/package-mac.sh          # 맥: dist/ 에 .dmg 만들기(인텔·애플 실리콘 겸용)
dotnet publish windows/LogView -c Release -r win-x64 --self-contained -p:PublishSingleFile=true   # 윈도우(.NET 10 SDK)
```

`v1.2.0` 처럼 v로 시작하는 태그를 올리면 GitHub Actions 가 맥·윈도우 설치 파일을 만들어 Releases 에 붙입니다.

## 단축키

| 기능 | 맥 | 윈도우 |
|---|---|---|
| 새 탭 | ⌘T | Ctrl+N 또는 Ctrl+T |
| 열기 | ⌘O | Ctrl+O |
| 저장 / 다른 이름으로 저장 | ⌘S / ⇧⌘S | Ctrl+S / Ctrl+Shift+S |
| 탭 닫기 | ⌘W | Ctrl+W, 가운데 클릭 |
| 찾기 / 찾아 바꾸기 | ⌘F / ⌥⌘F | Ctrl+F / Ctrl+H |
| 다음 / 이전 찾기 | ⌘G / ⇧⌘G | F3 / Shift+F3 |
| 줄로 이동 | ⌘L | Ctrl+G |
| 맨 아래 (따라가기 다시 켜기) | ⌘↓ | Ctrl+End |
| 자동 줄 바꿈 | ⌥⌘W | Alt+Z |
| 글자 크게 / 작게 / 기본 | ⌘+ / ⌘- / ⌘0 | Ctrl++ / Ctrl+- / Ctrl+0 |

## 한계

- 32MB가 넘는 파일은 보기만 됩니다(편집 불가).
- 코드 색 구분은 없습니다.
- 맥·윈도우 모두 유료 서명이 없어서 처음 실행할 때 확인 창이 한 번 뜹니다.
- 윈도우판은 화면을 WPF로 따로 만들었습니다. 기능은 같고 모양은 윈도우 11에 맞췄습니다. 윈도우판 편집기의 줄 간격은 기본값입니다(대용량 보기는 맥과 같음).

## 구조

| 파일 | 하는 일 |
|---|---|
| `Sources/App.swift` | 탭 창 관리, 파일 열기, 세션 저장·복원 |
| `Sources/Editor.swift` | 일반 편집기(NSTextView)와 줄 번호 |
| `Sources/LargeView.swift` | 대용량 보기: 보이는 줄만 그리는 뷰, 검색, 파일 감시 |
| `Sources/LineIndex.swift` | 1024줄마다 위치만 기억하는 줄 색인, `pread` 기반 읽기·검색 |
| `Sources/TextCodec.swift` | 인코딩·줄 끝 판별과 변환 |
| `Sources/Session.swift` | 세션 파일, 설정, 공용 함수 |
| `Sources/Style.swift` | 두 화면이 같이 쓰는 모양 값(줄 간격, 줄 번호 칸), 상태 줄, 안내 줄 |
| `windows/LogView/` | 윈도우판(C# WPF): `Core/` 는 인코딩·줄 색인·세션, `LargeTab.cs` 는 대용량 보기, `EditorTab.cs` 는 편집기(AvalonEdit) |
| `windows/CoreTest/` | 윈도우판 핵심 로직 시험(맥·리눅스에서도 `dotnet run`) |
| `windows/installer.iss` | 윈도우 설치 파일(Inno Setup) |
| `scripts/package-mac.sh` | 맥 .dmg 만들기 |
| `.github/workflows/release.yml` | 태그를 올리면 두 설치 파일을 만들어 Releases 에 붙임 |
| `tools/make-icon.swift` | 앱 아이콘 그리기 (`swift tools/make-icon.swift AppIcon.iconset` 후 `iconutil`) |

화면 없이 색인·검색만 시험하려면:

```sh
build/Memopad.app/Contents/MacOS/Memopad --selftest <파일> [찾을 말]
```

## 라이선스

MIT
