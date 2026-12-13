#!/bin/bash
# Double-click on another Mac after unzipping Formation.zip next to this file.
cd "$(dirname "$0")"
[ -d Formation.app ] || ditto -x -k Formation.zip .
pkill -x Formation 2>/dev/null || true
rm -rf /Applications/Formation.app
cp -R Formation.app /Applications/
xattr -dr com.apple.quarantine /Applications/Formation.app
open /Applications/Formation.app
echo "Installed. Allow Formation in System Settings > Privacy & Security > Accessibility."
