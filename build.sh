#!/bin/bash
# Copyright (C) 2026 Mark Ambrus
# SPDX-License-Identifier: GPL-3.0-only
#
# Usage: bash build.sh [--no-open] [--universal]
#   --no-open     do not start the app afterwards
#   --universal   build for Apple silicon and Intel, not only for this Mac
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.0.1"
APP="Unfilm.app"
OPEN=yes
ARCHS=("$(uname -m)")
for option in "$@"; do
  case "$option" in
    --no-open) OPEN=no ;;
    --universal) ARCHS=(arm64 x86_64) ;;
    *) echo "Unknown option: $option"; exit 1 ;;
  esac
done

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's command line tools are missing. Confirm the installer window, then run this script again."
  xcode-select --install || true
  exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/Unfilm.icns LICENSE "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Unfilm</string>
<key>CFBundleIconFile</key><string>Unfilm</string>
<key>CFBundleIdentifier</key><string>io.github.byambrus.unfilm</string>
<key>CFBundleName</key><string>Unfilm</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.video</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Mark Ambrus. Free software under the GNU General Public License, version 3, without any warranty. Source code: github.com/byambrus/unfilm</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Video</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.movie</string></array>
</dict></array>
</dict></plist>
PLIST

echo "Compiling..."
parts="$(mktemp -d)"
trap 'rm -rf "$parts"' EXIT
for arch in "${ARCHS[@]}"; do
  xcrun swiftc -O -swift-version 5 -suppress-warnings -parse-as-library \
    -target "$arch-apple-macos13.0" Sources/*.swift -o "$parts/$arch"
done
xcrun lipo -create "$parts"/* -output "$APP/Contents/MacOS/Unfilm"
codesign --force --sign - "$APP"
echo "Done: $(pwd)/$APP"

if [ "$OPEN" = yes ]; then open "$APP"; fi
