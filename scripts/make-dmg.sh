#!/bin/bash
# Builds a universal (Apple silicon and Intel) Fivehour.app with Xcode and packs it into
# build/Fivehour-<version>.dmg, next to a link to Applications to drag it onto. Prints the path.
# The release workflow runs this for every tag; it needs Xcode, not just the Command Line Tools.
set -euo pipefail

cd "$(dirname "$0")/.."
VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"

if ! xcodebuild -version >/dev/null 2>&1; then
    echo "make-dmg.sh needs Xcode, for a universal build." >&2
    exit 1
fi
APP="$(scripts/build-app.sh)"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Fivehour")"
if [[ $ARCHS != *arm64* || $ARCHS != *x86_64* ]]; then
    echo "Expected a universal binary, got: $ARCHS" >&2
    exit 1
fi

STAGE=build/dmg
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="build/Fivehour-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Fivehour" -srcfolder "$STAGE" -fs HFS+ -format UDZO -quiet "$DMG"
echo "$PWD/$DMG"
