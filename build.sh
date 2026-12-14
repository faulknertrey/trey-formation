#!/bin/bash
# Builds Formation.app (Apple Silicon + Intel), installs it to /Applications, and makes
# Formation.zip for copying to your other Macs. Run from Terminal:  ./build.sh
#   --ci   build, sign and zip only (no certificate creation, install or launch). Used by GitHub Actions.
#          Set FORMATION_SIGN_ID to sign with a specific identity (name or SHA-1 hash).
set -euo pipefail
cd "$(dirname "$0")"

CI_MODE=0
for arg in "$@"; do
  case "$arg" in
    --ci) CI_MODE=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's Command Line Tools are needed once. Starting the installer..."
  xcode-select --install || true
  echo "When the installer finishes, run ./build.sh again."
  exit 1
fi

# Sign with a persistent self-signed certificate so macOS keeps the Accessibility grant
# across rebuilds. An ad hoc signature changes with every build and loses the grant.
SIGN_ID="${FORMATION_SIGN_ID:-Formation Signing}"
has_cert() {
  [ -n "${FORMATION_SIGN_ID:-}" ] && return 0
  security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""
}
if [ "$CI_MODE" = 0 ]; then has_cert || ./make-signing-cert.sh || true; fi
if has_cert; then
  SIGN_ARGS=(--sign "$SIGN_ID")
else
  echo "Warning: no '$SIGN_ID' certificate. Signing ad hoc; Accessibility must be re-granted after each rebuild."
  SIGN_ARGS=(--sign -)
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
rm -f build/Formation-arm64 build/Formation-x86_64
cp Info.plist "$APP/Contents/Info.plist"
# CFBundleShortVersionString is the one version number; mirror it into CFBundleVersion.
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
echo "Signing (the first time, macOS may ask to let codesign use the key: click Always Allow)..."
codesign --force "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict "$APP"

ditto -c -k --keepParent "$APP" build/Formation.zip

if [ "$CI_MODE" = 1 ]; then
  echo "Built $APP and build/Formation.zip (CI mode: not installed)."
  codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /Designated requirement: /p'
  exit 0
fi

echo "Installing to /Applications..."
pkill -x Formation 2>/dev/null || true
rm -rf /Applications/Formation.app
cp -R "$APP" /Applications/
open /Applications/Formation.app

echo
echo "Done. Formation is in your menu bar."
echo "First run: allow it in System Settings > Privacy & Security > Accessibility."
echo "Other Macs: install the latest GitHub release (see INSTALL.md); it updates itself."
