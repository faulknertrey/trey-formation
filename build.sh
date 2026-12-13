#!/bin/bash
# Builds Formation.app (Apple Silicon + Intel), installs it to /Applications, and makes
# Formation.zip for copying to your other Macs. Run from Terminal:  ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are needed once. Starting the installer..."
  xcode-select --install || true
  echo "When the installer finishes, run ./build.sh again."
  exit 1
fi

APP="build/Formation.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"

for ARCH in arm64 x86_64; do
  echo "Compiling ($ARCH)..."
  xcrun swiftc -O -parse-as-library -target "$ARCH-apple-macos13.0" \
    Sources/Formation.swift -o "build/Formation-$ARCH"
done
lipo -create build/Formation-arm64 build/Formation-x86_64 -output "$APP/Contents/MacOS/Formation"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

ditto -c -k --keepParent "$APP" build/Formation.zip

echo "Installing to /Applications..."
pkill -x Formation 2>/dev/null || true
rm -rf /Applications/Formation.app
cp -R "$APP" /Applications/
open /Applications/Formation.app

echo
echo "Done. Formation is in your menu bar."
echo "First run: allow it in System Settings > Privacy & Security > Accessibility."
echo "For other Macs: copy build/Formation.zip over (or run this script there)."
