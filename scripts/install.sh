#!/bin/bash
# Builds Fivehour and installs it to /Applications (or ~/Applications if /Applications
# isn't writable), then launches it.
#
#   scripts/install.sh            build with Xcode if present, else with swiftc (Command Line Tools)
#   scripts/install.sh --swiftc   force the swiftc build
#   scripts/install.sh --login    also add it to Login Items (macOS asks to let Terminal control System Events)
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Fivehour"
USE_SWIFTC=0
ADD_LOGIN=0
for arg in "$@"; do
    case "$arg" in
        --swiftc) USE_SWIFTC=1 ;;
        --login) ADD_LOGIN=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

# xcodebuild only works with full Xcode, not with the Command Line Tools alone.
if [[ $USE_SWIFTC == 0 ]] && ! xcodebuild -version >/dev/null 2>&1; then
    echo "Xcode not found, building with swiftc."
    USE_SWIFTC=1
fi

if [[ $USE_SWIFTC == 0 ]]; then
    xcodebuild -project Fivehour.xcodeproj -scheme Fivehour \
        -configuration Release -derivedDataPath build -quiet build
    BUILT="build/Build/Products/Release/$APP_NAME.app"
else
    BUILT="build/swiftc/$APP_NAME.app"
    rm -rf "$BUILT"
    mkdir -p "$BUILT/Contents/MacOS" "$BUILT/Contents/Resources"
    swiftc -O -parse-as-library -target "$(uname -m)-apple-macos13.0" \
        Fivehour/*.swift Fivehour/Core/*.swift -o "$BUILT/Contents/MacOS/$APP_NAME"

    # Icon from the asset catalog PNGs (their names already match the .iconset layout).
    ICONSET="build/swiftc/AppIcon.iconset"
    rm -rf "$ICONSET"; mkdir -p "$ICONSET"
    cp Fivehour/Assets.xcassets/AppIcon.appiconset/*.png "$ICONSET/"
    iconutil -c icns "$ICONSET" -o "$BUILT/Contents/Resources/AppIcon.icns"

    cat > "$BUILT/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>io.github.mihailupasco.fivehour</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
    codesign --force --sign - "$BUILT"
fi

DEST_DIR=/Applications
[[ -w $DEST_DIR ]] || { DEST_DIR="$HOME/Applications"; mkdir -p "$DEST_DIR"; }
DEST="$DEST_DIR/$APP_NAME.app"

pkill -x "$APP_NAME" 2>/dev/null && sleep 1 || true
rm -rf "$DEST"
cp -R "$BUILT" "$DEST"
echo "Installed $DEST"

if [[ $ADD_LOGIN == 1 ]]; then
    osascript -e "tell application \"System Events\"
        if not (exists login item \"$APP_NAME\") then make login item at end with properties {path:\"$DEST\", hidden:false}
    end tell" >/dev/null
    echo "Added to Login Items."
fi

open "$DEST"
