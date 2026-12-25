#!/bin/bash
# The whole way once, with the real programs: an article of a made up vault goes
# from Cobble to KOReader, is highlighted there with a note, and both come back
# into the vault.
#   KOREADER=<folder with KOReader's reader.lua> read-later/e2e/run.sh
# KOReader for Linux or a Mac: https://github.com/koreader/koreader/releases
# Port 7323 has to be free, so stop your own Cobble first.
set -euo pipefail

cd "$(dirname "$0")/.."
[[ -f "${KOREADER:-}/reader.lua" ]] || { echo "Set KOREADER to the folder with KOReader's reader.lua" >&2; exit 1; }

run="$(mktemp -d)"
cobble=""
finish() {
    [[ -z "$cobble" ]] || kill "$cobble" 2> /dev/null || true
    rm -rf "$run"
}
trap finish EXIT

mkdir -p "$run/vault/.obsidian" "$run/vault/Reading/Inbox" "$run/home" "$run/koreader/plugins" "$run/books"
cat > "$run/vault/Reading/Inbox/The Lighthouse.md" << END
---
title: "The Lighthouse"
source: "https://example.com/lighthouse"
author:
  - "[[Ann Lee]]"
---
The keeper lit the **lantern** before dark, and it was a clear evening.

Nobody came that night.
END
cat > "$run/koreader/settings.reader.lua" << END
-- No first start messages.
return { quickstart_shown_version = 999999999999, color_rendering = true, start_with = "filemanager", home_dir = "$run/books", lastdir = "$run/books" }
END
ln -s "$PWD/../kobo/readlater.koplugin" "$PWD/e2e/e2e.koplugin" "$run/koreader/plugins/"

(cd server && go build -o "$run/cobble" .)
# The test types the code of the Kobo into this pipe.
mkfifo "$run/terminal"
HOME="$run/home" "$run/cobble" pair "$run/vault" <> "$run/terminal" > "$run/cobble.log" 2>&1 &
cobble=$!

if ! (cd "$KOREADER" && E2E="$run" HOME="$run/home" KO_HOME="$run/koreader" SDL_VIDEODRIVER=offscreen \
    ./luajit reader.lua > "$run/koreader.log" 2>&1); then
    tail -n 30 "$run/koreader.log" "$run/cobble.log"
    exit 1
fi
echo "Passed. In the vault:"
cat "$run/vault/Reading/Highlights/"*.md
