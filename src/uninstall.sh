#!/bin/bash
LEGACY="$HOME/Library/LaunchAgents/com.pranjul.hourbreak.plist"
launchctl unload "$LEGACY" 2>/dev/null || true
rm -f "$LEGACY"
if [ -x /Applications/HourBreak.app/Contents/MacOS/HourBreak ]; then
  /Applications/HourBreak.app/Contents/MacOS/HourBreak --unregister-login-item || true
fi
pkill -x HourBreak 2>/dev/null || true
rm -rf /Applications/HourBreak.app
echo "HourBreak removed."
