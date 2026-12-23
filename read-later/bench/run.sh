#!/bin/sh
# Builds Dots and runs a scenario: ./run.sh check | links | traps | phone | sync | both | both-random [seed] | computer-pair | computer | computer-random [seed] | computer-html | drawing
set -e
cd "$(dirname "$0")"
(cd "${DOTS:-../../obsidian}" && npm run build --silent)
name="$1"
shift
exec node --experimental-websocket --no-warnings "$name.mjs" "$@"
