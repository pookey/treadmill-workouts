#!/bin/bash
# Builds "Walking Pad.app" from this Swift package and signs it for this Mac.
# Usage: ./build-app.sh [install]   (install copies it to ~/Applications)
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/WalkingPad"

APP="build/Walking Pad.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/WalkingPad"
cp Info.plist "$APP/Contents/Info.plist"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sign with an Apple Development identity if there is one, otherwise ad hoc.
ID="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
codesign --force --sign "${ID:--}" "$APP"
echo "Built $APP (signed with ${ID:-ad hoc})"

if [ "${1:-}" = "install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Walking Pad.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/Walking Pad.app"
fi
