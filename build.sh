#!/bin/zsh
# 로그뷰 빌드·설치: ./build.sh  (설치 없이 빌드만: ./build.sh --no-install)
set -e
cd "${0:A:h}"
APP=build/Memopad.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -o "$APP/Contents/MacOS/Memopad" Sources/*.swift -framework AppKit
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null
echo "빌드 완료: $APP"
if [ "$1" != "--no-install" ]; then
  # 실행 중이면 정상 종료(열린 탭·내용은 보관됨)
  if pgrep -x Memopad >/dev/null; then osascript -e 'tell application id "local.memopad" to quit'; sleep 1; fi
  rm -rf /Applications/Memopad.app "/Applications/로그뷰.app"
  cp -R "$APP" "/Applications/로그뷰.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/로그뷰.app"
  echo "설치 완료: /Applications/로그뷰.app"
fi
