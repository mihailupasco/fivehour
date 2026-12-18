#!/bin/bash
# Renders the README images (docs/images/*.png) from the app's real SwiftUI views with the
# made-up accounts in Fivehour/Demo.swift. Nothing is read from this Mac's accounts.
set -euo pipefail

cd "$(dirname "$0")/.."
BUILD=build/screenshots
mkdir -p "$BUILD"
swiftc -parse-as-library -target "$(uname -m)-apple-macos13.0" \
    $(ls Fivehour/*.swift | grep -v FivehourApp.swift) Fivehour/Core/*.swift scripts/Screenshots.swift \
    -o "$BUILD/screenshots"
# Fixed time zone and locale, so the images don't change with the machine that renders them.
TZ=Europe/London "$BUILD/screenshots" docs/images -AppleLocale en_GB
