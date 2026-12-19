#!/bin/bash
# Build from source, test, install to /Applications and start HourBreak.
# The app adds its own login item on first start (System Settings > Login Items).
set -euo pipefail
cd "$(dirname "$0")"
APP="HourBreak.app"
DEST="/Applications/$APP"
LEGACY="$HOME/Library/LaunchAgents/com.pranjul.hourbreak.plist"

echo "Building HourBreak (needs Xcode Command Line Tools)..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -o "$APP/Contents/MacOS/HourBreak" main.swift -framework Cocoa -framework Carbon -framework ServiceManagement
echo "Running HourBreak tests..."
"$APP/Contents/MacOS/HourBreak" --test
xattr -cr "$APP"
codesign --force --sign - "$APP"

echo "Stopping the previous HourBreak..."
if [ -f "$LEGACY" ]; then   # 1.2.0 LaunchAgent, replaced by a login item
  launchctl unload "$LEGACY" 2>/dev/null || true
  rm -f "$LEGACY"
fi
pkill -x HourBreak || true

echo "Installing to /Applications..."
rm -rf "$DEST"
ditto --noextattr --norsrc "$APP" "$DEST"
open "$DEST"

echo ""
echo "Done. HourBreak is running and adds itself to Login Items."
echo "If macOS asks, allow it in System Settings > General > Login Items."
echo "Break: after 60 minutes of continuous use, screen dark for 60 seconds."
echo "Press Ctrl+Option+Cmd+B during the dark minute to come back early."
