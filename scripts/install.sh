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
BUILD_ARGS=()
ADD_LOGIN=0
for arg in "$@"; do
    case "$arg" in
        --swiftc) BUILD_ARGS+=(--swiftc) ;;
        --login) ADD_LOGIN=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

BUILT="$(scripts/build-app.sh ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"})"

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
