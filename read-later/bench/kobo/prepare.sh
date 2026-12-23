#!/usr/bin/env bash
# Puts the Kobo plugin and its bench in a folder, with a server of our own in
# place of wrangler: ./prepare.sh <folder>
# SERVER is that server: api-server, or computer-server for the one that reads
# the vault. Needs ../../kobo/bench/setup.sh to have run.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
READ_LATER="$(cd "$HERE/../.." && pwd)"
mkdir -p "$1"
cd "$1"
rm -rf kobo read-later worker
mkdir -p kobo read-later/kobo worker/node_modules/.bin
cp -r "$READ_LATER/../kobo/readlater.koplugin" kobo/
tar -C "$READ_LATER/kobo" --exclude=bench/koreader --exclude=bench/work -c bench | tar -x -C read-later/kobo
mkdir -p read-later/kobo/bench/work
ln -s "$(realpath "$READ_LATER/kobo/bench/koreader")" read-later/kobo/bench/koreader
cp -r "$READ_LATER/kobo/bench/work/tls" read-later/kobo/bench/work/
cp "$HERE/hand.lua" read-later/kobo/bench/scenarios/
for name in src migrations package.json tsconfig.json wrangler.jsonc; do
    ln -s "$READ_LATER/api/$name" worker/
done
ln -s "${SERVER:-$HERE/api-server}" worker/node_modules/.bin/wrangler
