#!/bin/bash
# SnapMate.app 배포 번들 조립 스크립트
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

APP_DIR="dist/SnapMate.app"

echo "==> 릴리스 빌드 중 (swift build -c release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/SnapMate"

echo "==> 앱 번들 조립 중 ($APP_DIR)..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/SnapMate"
cp "Resources/Info.plist" "$APP_DIR/Contents/Info.plist"

# 앱 아이콘 (없으면 scripts/generate_icon.swift + iconutil 로 생성)
if [ ! -f "Resources/AppIcon.icns" ]; then
    echo "==> 앱 아이콘 생성 중..."
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    swift scripts/generate_icon.swift "$ICONSET_DIR"
    iconutil -c icns "$ICONSET_DIR" -o "Resources/AppIcon.icns"
fi
cp "Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

# 코드 서명: 사용 가능한 서명 ID 가 있으면 사용 (재빌드해도 화면 기록 권한 유지),
# 없으면 ad-hoc (재빌드 시 권한 재허용 필요).
# 특정 ID 강제: SNAPMATE_SIGN_IDENTITY="이름" ./scripts/build_app.sh
SIGN_IDENTITY="${SNAPMATE_SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/"/ {print $2; exit}')"
fi
if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> 코드 서명 중: $SIGN_IDENTITY"
    if ! codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"; then
        echo "==> 서명 실패 — ad-hoc 서명으로 대체합니다."
        codesign --force --deep --sign - "$APP_DIR"
    fi
else
    echo "==> ad-hoc 코드 서명 중... (참고: 재빌드할 때마다 화면 기록 권한을 다시 허용해야 합니다)"
    echo "    Keychain Access 에서 자체 서명 코드서명 인증서를 만들면 이 문제가 사라집니다."
    codesign --force --deep --sign - "$APP_DIR"
fi

echo ""
echo "완료: $APP_DIR 이(가) 생성되었습니다."
echo ""
echo "안내:"
echo "  1. dist/SnapMate.app 을 /Applications 폴더로 옮긴 뒤 실행하세요."
echo "  2. 최초 실행 시 화면 기록 권한을 허용해야 캡처가 동작합니다."
echo "     시스템 설정 → 개인정보 보호 및 보안 → 화면 및 시스템 오디오 녹음 에서"
echo "     SnapMate 를 허용한 뒤 앱을 다시 시작하세요."
