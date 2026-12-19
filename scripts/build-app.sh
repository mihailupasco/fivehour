#!/bin/bash
# Builds Fivehour.app and prints its path. Used by install.sh and by the Homebrew formula.
#
#   scripts/build-app.sh            build with Xcode if present, else with swiftc (Command Line Tools)
#   scripts/build-app.sh --swiftc   force the swiftc build
#
# The version comes from MARKETING_VERSION in project.yml.
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="Fivehour"
BUNDLE_ID="io.github.mihailupasco.fivehour"
VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"
USE_SWIFTC=0
for arg in "$@"; do
    case "$arg" in
        --swiftc) USE_SWIFTC=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

# xcodebuild only works with full Xcode, not with the Command Line Tools alone.
if [[ $USE_SWIFTC == 0 ]] && ! xcodebuild -version >/dev/null 2>&1; then
    USE_SWIFTC=1
fi

if [[ $USE_SWIFTC == 0 ]]; then
    xcodebuild -project Fivehour.xcodeproj -scheme Fivehour -destination 'generic/platform=macOS' \
        -configuration Release -derivedDataPath build -quiet build >&2
    echo "$PWD/build/Build/Products/Release/$APP_NAME.app"
    exit 0
fi

BUILT="build/swiftc/$APP_NAME.app"
rm -rf "$BUILT"
mkdir -p "$BUILT/Contents/MacOS" "$BUILT/Contents/Resources"
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos13.0" \
    -module-cache-path build/swiftc/ModuleCache \
    Fivehour/*.swift Fivehour/Core/*.swift -o "$BUILT/Contents/MacOS/$APP_NAME" >&2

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
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$BUILT" >&2
echo "$PWD/$BUILT"
