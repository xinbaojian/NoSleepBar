#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
APP_NAME="NoSleepBar"
APP_BUNDLE="$ROOT/$APP_NAME.app"
ARCHS="${ARCHS:-arm64 x86_64}"
VERSION="${VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"

ARCH_FLAGS=()
for arch in ${=ARCHS}; do
    ARCH_FLAGS+=(--arch "$arch")
done

echo "==> 编译 $APP_NAME (架构: $ARCHS)"
swift build --package-path "$ROOT" -c release "${ARCH_FLAGS[@]}" --disable-sandbox
BIN_DIR="$(swift build --package-path "$ROOT" -c release "${ARCH_FLAGS[@]}" --disable-sandbox --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "错误: 未找到编译产物 $BIN_PATH" >&2
    exit 1
fi

echo "==> 组装 App Bundle"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

if [[ -n "$VERSION" ]]; then
    CLEAN_VERSION="${VERSION#v}"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CLEAN_VERSION" "$APP_BUNDLE/Contents/Info.plist"
fi

if [[ -n "$BUILD_NUMBER" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
fi

echo "==> ad-hoc 签名"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> 架构检查"
lipo -info "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "==> 完成: $APP_BUNDLE"
