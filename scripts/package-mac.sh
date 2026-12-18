#!/bin/zsh
# 맥 설치 파일 만들기: scripts/package-mac.sh [버전]
# 결과: dist/LogView-<버전>-mac.dmg (인텔·애플 실리콘 겸용, 열면 Applications 로 끌어 넣는 창)
set -e
cd "${0:A:h}/.."
VER=${1:-$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)}
UNIVERSAL=1 ./build.sh --no-install
STAGE=build/dmg
rm -rf "$STAGE" && mkdir -p "$STAGE" dist
cp -R build/Memopad.app "$STAGE/로그뷰.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/처음 열 때 읽어 주세요.txt" <<'TXT'
로그뷰 설치

1. 로그뷰.app 을 옆의 Applications 폴더로 끌어다 놓습니다.
2. 처음 열 때 "Apple이 확인할 수 없습니다" 창이 뜨면 완료를 누르고,
   시스템 설정 > 개인정보 보호 및 보안 맨 아래에서 "그래도 열기"를 누릅니다.
   (개인이 만든 무료 앱이라 Apple 유료 서명이 없어서 그렇습니다. 인터넷 연결·계정 정보 사용 없음)

터미널이 편하면 대신 이렇게 해도 됩니다:
   xattr -dr com.apple.quarantine /Applications/로그뷰.app
TXT
OUT="dist/LogView-$VER-mac.dmg"
rm -f "$OUT"
hdiutil create -volname "로그뷰 $VER" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT" >/dev/null   # 실패 이유(stderr)는 남긴다
# 남겨 두면 macOS가 같은 앱으로 등록해서 "로그뷰로 열기"가 이 사본을 열 수 있다
rm -rf "$STAGE"
echo "맥 설치 파일: $OUT"
