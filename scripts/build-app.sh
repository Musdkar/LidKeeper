#!/bin/zsh
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_CONFIGURATION="release"
APP_NAME="LidKeeper.app"
APP_PATH="$PROJECT_ROOT/outputs/$APP_NAME"
ICONSET_PATH="$PROJECT_ROOT/Resources/AppIcon.iconset"
ICON_PATH="$PROJECT_ROOT/Resources/AppIcon.icns"
WATCHDOG_PLIST="$PROJECT_ROOT/Resources/com.kalieri.LidKeeper.watchdog.plist"

cd "$PROJECT_ROOT"

swift scripts/generate-app-icon.swift "$ICONSET_PATH"
iconutil -c icns "$ICONSET_PATH" -o "$ICON_PATH"

swift build -c "$BUILD_CONFIGURATION" --arch arm64
BUILD_BIN_PATH="$(swift build -c "$BUILD_CONFIGURATION" --arch arm64 --show-bin-path)"
APP_BINARY="$BUILD_BIN_PATH/LidKeeperApp"
WATCHDOG_BINARY="$BUILD_BIN_PATH/LidKeeperWatchdog"

/bin/mkdir -p \
    "$APP_PATH/Contents/MacOS" \
    "$APP_PATH/Contents/Helpers" \
    "$APP_PATH/Contents/Resources"

/bin/cp "$APP_BINARY" "$APP_PATH/Contents/MacOS/LidKeeperApp"
/bin/cp "$WATCHDOG_BINARY" "$APP_PATH/Contents/MacOS/LidKeeperWatchdog"
/bin/chmod +x "$APP_PATH/Contents/MacOS/LidKeeperApp" "$APP_PATH/Contents/MacOS/LidKeeperWatchdog"

/bin/cp "$PROJECT_ROOT/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
/bin/cp "$ICON_PATH" "$APP_PATH/Contents/Resources/AppIcon.icns"
/bin/cp "$WATCHDOG_PLIST" "$APP_PATH/Contents/Resources/com.kalieri.LidKeeper.watchdog.plist"
/usr/bin/printf 'APPL????' > "$APP_PATH/Contents/PkgInfo"

# Local development build: create a verifiable ad-hoc bundle signature. A
# Developer ID identity can replace '-' in a release/notarization pipeline.
/usr/bin/codesign --force --deep --sign - --timestamp=none "$APP_PATH"

print "Built $APP_PATH"
print "App icon: $APP_PATH/Contents/Resources/AppIcon.icns"
print "Watchdog: $APP_PATH/Contents/MacOS/LidKeeperWatchdog"
