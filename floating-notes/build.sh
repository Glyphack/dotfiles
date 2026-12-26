#!/bin/bash
# Makes the floating notes app in ~/Applications from the installed Obsidian.
# Run it again after an Obsidian update.
# setup_obsidian.py then points the app at the vault. scripts/setup.sh runs both.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APPS="$HOME/Applications"
SOURCE=/Applications/Obsidian.app
NAME="Notes Obsidian"
BUNDLE_ID=com.glyphack.notes.obsidian
APP="$APPS/$NAME.app"
LIBRARY=Contents/Frameworks/float.dylib

mkdir -p "$APPS"

# The app cannot be replaced while it is open, so it is quit first.
if pgrep -qf "^$APP/Contents/MacOS/"; then
  osascript -e "quit app id \"$BUNDLE_ID\""
  while pgrep -qf "^$APP/Contents/MacOS/"; do sleep 0.2; done
fi

# The app in use is only replaced once the new one is complete.
BUILD="$(mktemp -d "$APPS/.notes-build.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT
NEW="$BUILD/$NAME.app"
PLIST="$NEW/Contents/Info.plist"

# -c shares the disk blocks with the original, so the copy takes almost no space.
cp -Rc "$SOURCE" "$NEW"
xcrun --sdk macosx clang -dynamiclib -fobjc-arc -arch arm64 -arch x86_64 -framework Cocoa -o "$NEW/$LIBRARY" "$HERE/float.m"

plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
plutil -replace CFBundleDisplayName -string "$NAME" "$PLIST"
plutil -replace LSUIElement -bool true "$PLIST"
# Links and files keep opening in the original app.
plutil -remove CFBundleURLTypes "$PLIST" 2>/dev/null || true
plutil -remove CFBundleDocumentTypes "$PLIST" 2>/dev/null || true
plutil -insert LSEnvironment.DYLD_INSERT_LIBRARIES -string "$APP/$LIBRARY" "$PLIST"

codesign --force --deep --sign - "$NEW" 2>/dev/null

rm -rf "$APP"
mv "$NEW" "$APP"
echo "Built $APP"
