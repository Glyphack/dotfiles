#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Game Mode
# @raycast.mode silent
# @raycast.packageName System

# Documentation:
# @raycast.author glyphack
# @raycast.description Toggle game mode. On turns off Karabiner key remaps, quits Hammerspoon 2, turns off Universal Control, and makes the pointer small. Off brings them back.

set -euo pipefail

KARABINER_CLI="/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_cli"
BIN_DIR="$(cd "$(dirname "$0")" && pwd)"
GAME_PROFILE="Empty Profile"
NORMAL_PROFILE="Generated Profile"

# Universal Control reads this setting when it starts, so it is restarted after each change.
set_universal_control_disabled() {
  defaults -currentHost write com.apple.universalcontrol Disable -bool "$1"
  pkill -x UniversalControl || true
}

game_mode_on() {
  "$KARABINER_CLI" --select-profile "$GAME_PROFILE"
  if pgrep -xq "Hammerspoon 2"; then
    osascript -e 'quit app "Hammerspoon 2"'
  fi
  set_universal_control_disabled true
  "$BIN_DIR/pointer-size.swift" small
  echo "Game mode on"
}

game_mode_off() {
  "$KARABINER_CLI" --select-profile "$NORMAL_PROFILE"
  open -a "Hammerspoon 2"
  set_universal_control_disabled false
  "$BIN_DIR/pointer-size.swift" big
  echo "Game mode off"
}

if [ "$("$KARABINER_CLI" --show-current-profile-name)" = "$GAME_PROFILE" ]; then
  game_mode_off
  exit 0
fi
game_mode_on
