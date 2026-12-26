#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Notify me
# @raycast.mode silent
# @raycast.icon 🔔

# Optional parameters:
# @raycast.argument1 { "type": "text", "placeholder": "delay (e.g. 30min, 2h)" }
# @raycast.argument2 { "type": "text", "placeholder": "message" }

DELAY="$1"
MESSAGE="$2"

if [ -z "$DELAY" ] || [ -z "$MESSAGE" ]; then
  echo "Usage: notify <delay> <message>"
  exit 1
fi

if ! fish -c 'ntfy $argv' -- "$DELAY" "$MESSAGE"; then
  echo "Notification not scheduled"
  exit 1
fi

echo "Notification scheduled in $DELAY"
