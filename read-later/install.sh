#!/bin/bash
# Installs everything of Read later on this Mac, or updates it: Dots in the
# vault, the plugin on the Kobo when it is connected, and the program that
# syncs the two.
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/read-later/install.sh)"
# To try a branch, take the script from there and name it: -- <owner/repo> <branch>
# The vault is $vault, from the shell or from your fish config. $KOBO is the
# drive of the Kobo, when it is not where a Mac puts it.
set -euo pipefail

repo="${1:-Glyphack/dotfiles}"
branch="${2:-master}"
export KOBO="${KOBO:-/Volumes/KOBOeReader}"

stop() {
    echo "$1" >&2
    exit 1
}

if [[ -z "${vault:-}" ]] && command -v fish > /dev/null; then
    vault="$(fish -lc 'echo $vault')"
fi
export vault="${vault:-}"
[[ -d "$vault/.obsidian" ]] || stop "There is no Obsidian vault at '$vault'. Put vault=~/path/to/your/vault in front of the command."
command -v npm > /dev/null || stop "Node is missing: https://nodejs.org"
command -v go > /dev/null || stop "Go is missing: https://go.dev/dl"

echo "Downloading $branch of $repo"
download="$(mktemp -d)"
trap 'rm -rf "$download"' EXIT
curl -fsSL "https://codeload.github.com/$repo/tar.gz/refs/heads/$branch" | tar -xz -C "$download" --strip-components 1
[[ -d "$download/read-later/server" ]] || stop "Read later is not in $branch of $repo."

echo "Installing Dots in $vault"
if ! output="$(cd "$download/obsidian" && npm run install-vault 2>&1)"; then
    stop "$output"
fi

plugins="$KOBO/.adds/koreader/plugins"
if [[ -d "$plugins" ]]; then
    echo "Installing the plugin on the Kobo"
    rm -rf "$plugins/readlater.koplugin"
    cp -R "$download/kobo/readlater.koplugin" "$plugins/"
else
    echo "No Kobo with KOReader at $KOBO, so the plugin is not installed there. Connect it and run this again."
fi

echo "Installing Cobble in ~/.local/bin"
mkdir -p "$HOME/.local/bin"
(cd "$download/read-later/server" && go build -o "$HOME/.local/bin/cobble" .)
# Hammerspoon starts the new one.
pkill -x cobble || true

cat << END

Installed. What is left:
- Obsidian: restart it, and turn on Dots at Settings, Community plugins if it is off.
- Kobo: eject it and restart KOReader.
- The first time, pair the two. On the Mac:
    pkill cobble; cobble pair "$vault"
  On the Kobo: the Read later menu, pair. Type the code it shows into the terminal.
- The first time, reload Hammerspoon. It keeps Cobble running from then on.
  Without Hammerspoon, start it yourself: cobble "$vault"
END
