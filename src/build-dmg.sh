#!/bin/bash
# Build only. Does not install, stop apps, or enable login items.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
OUT="$ROOT/out"
APP="$OUT/HourBreak.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
DMG="$OUT/HourBreak-$VERSION-Intel.dmg"
rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
echo "[20%] Compiling HourBreak $VERSION for Intel macOS."
swiftc -O -target x86_64-apple-macos13.0 -o "$APP/Contents/MacOS/HourBreak" main.swift \
  -framework Cocoa -framework Carbon -framework ServiceManagement
echo '[45%] Running timer and settings regression tests.'
"$APP/Contents/MacOS/HourBreak" --test
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
file "$APP/Contents/MacOS/HourBreak"
lipo "$APP/Contents/MacOS/HourBreak" -verify_arch x86_64
plutil -lint "$APP/Contents/Info.plist"
echo '[60%] Creating drag-to-Applications disk image.'
mkdir -p "$OUT/staging"
ditto "$APP" "$OUT/staging/HourBreak.app"
ln -s /Applications "$OUT/staging/Applications"
cp DMG-README.txt "$OUT/staging/READ ME.txt"
hdiutil create -volname "HourBreak $VERSION" -srcfolder "$OUT/staging" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"
echo '[80%] Verifying app inside actual disk image.'
MOUNT="$OUT/verify-mount"
mkdir -p "$MOUNT"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT"
trap 'hdiutil detach "$MOUNT" || true' EXIT
cmp "$APP/Contents/MacOS/HourBreak" "$MOUNT/HourBreak.app/Contents/MacOS/HourBreak"
codesign --verify --deep --strict "$MOUNT/HourBreak.app"
"$MOUNT/HourBreak.app/Contents/MacOS/HourBreak" --test
test -L "$MOUNT/Applications"
hdiutil detach "$MOUNT"
trap - EXIT
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > SHA256.txt)
echo "dmg=$DMG"
echo '[100%] DMG build and package checks passed. Interactive device behavior is a separate check.'
