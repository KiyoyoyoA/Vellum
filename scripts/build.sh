#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Vellum"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
SIGN_ID="${SIGN_IDENTITY:-}"
SIGN_EXPLICIT=0
INSTALL_APP=0
RESTART_APP=0

for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL_APP=1
            ;;
        --restart)
            RESTART_APP=1
            ;;
        --sign=*)
            SIGN_ID="${arg#--sign=}"
            SIGN_EXPLICIT=1
            ;;
        -h|--help)
            cat << 'USAGE'
Usage: ./scripts/build.sh [--install] [--restart] [--sign=<identity>]

Options:
  --install          Copy the built Vellum.app into /Applications/Vellum.app
  --restart          Quit any running Vellum instance and launch the newly built/installed app
  --sign=<identity>  Code signing identity (default: "-", ad-hoc; can also set SIGN_IDENTITY env var)
USAGE
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

if [ -z "$SIGN_ID" ] && [ "$SIGN_EXPLICIT" -eq 0 ]; then
    AUTO_ID="$(security find-identity -p codesigning 2>/dev/null | sed -n 's/.*"\([^"]*LocalDev[^"]*\)".*/\1/p' | head -n 1 || true)"
    if [ -n "$AUTO_ID" ]; then
        SIGN_ID="$AUTO_ID"
    else
        SIGN_ID="-"
    fi
fi

echo "🧹 清理旧构建产物..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

echo "🔨 编译 Vellum 原生 Swift 可执行文件..."
SDK_PATH="$(xcrun --show-sdk-path)"
xcrun swiftc \
    -O \
    -sdk "$SDK_PATH" \
    "$ROOT_DIR/Sources"/*.swift \
    -framework Cocoa \
    -framework AVFoundation \
    -framework CoreGraphics \
    -framework QuartzCore \
    -framework ScreenCaptureKit \
    -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "📦 组装 App Bundle（Info.plist + AppIcon.icns）..."
cp "$ROOT_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "✍️  签名 App Bundle（证书: ${SIGN_ID}）..."
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"
touch "$APP_BUNDLE"

TARGET_APP="$APP_BUNDLE"
if [ "$INSTALL_APP" -eq 1 ]; then
    echo "🚀 安装到 /Applications/$APP_NAME.app..."
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.3
    rm -rf "/Applications/$APP_NAME.app"
    ditto "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    codesign --force --deep --sign "$SIGN_ID" "/Applications/$APP_NAME.app"
    touch "/Applications/$APP_NAME.app"
    TARGET_APP="/Applications/$APP_NAME.app"
fi

if [ "$RESTART_APP" -eq 1 ]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.3
    open "$TARGET_APP"
fi

echo "✅ 完成：$TARGET_APP"
