#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Game Mode
# @raycast.mode silent
# @raycast.packageName System

# Documentation:
# @raycast.author glyphack
# @raycast.description Toggle game mode. On turns off Karabiner key remaps, quits Hammerspoon, and makes the pointer small. Off brings them back.

set -euo pipefail

KARABINER_CLI="/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli"
BIN_DIR="$(cd "$(dirname "$0")" && pwd)"
GAME_PROFILE="Empty Profile"
NORMAL_PROFILE="Generated Profile"

game_mode_on() {
  "$KARABINER_CLI" --select-profile "$GAME_PROFILE"
  if pgrep -xq Hammerspoon; then
    osascript -e 'quit app "Hammerspoon"'
  fi
  "$BIN_DIR/pointer-size.swift" small
  echo "Game mode on"
}

game_mode_off() {
  "$KARABINER_CLI" --select-profile "$NORMAL_PROFILE"
  open -a Hammerspoon
  "$BIN_DIR/pointer-size.swift" big
  echo "Game mode off"
}

if [ "$("$KARABINER_CLI" --show-current-profile-name)" = "$GAME_PROFILE" ]; then
  game_mode_off
  exit 0
fi
game_mode_on
