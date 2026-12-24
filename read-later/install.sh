#!/bin/bash
# Installs everything of Read later on this Mac, or updates it: Dots in the
# vault, the plugin on the Kobo when it is connected, and the API on your
# Cloudflare account.
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/read-later/install.sh)"
# To try a branch, take the script from there and name it: -- <owner/repo> <branch>
# The vault is $vault, from the shell or from your fish config. $KOBO is the
# drive of the Kobo, when it is not where a Mac puts it.
set -euo pipefail

repo="${1:-Glyphack/dotfiles}"
branch="${2:-master}"
folder="$HOME/.local/share/read-later"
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

echo "Downloading $branch of $repo"
download="$(mktemp -d)"
trap 'rm -rf "$download"' EXIT
curl -fsSL "https://codeload.github.com/$repo/tar.gz/refs/heads/$branch" | tar -xz -C "$download" --strip-components 1
[[ -f "$download/read-later/api/deploy.sh" ]] || stop "Read later is not in $branch of $repo."
# It stays there, because the reading server runs from it.
mkdir -p "$folder"
for part in obsidian kobo read-later; do
    rm -rf "${folder:?}/$part"
    mv "$download/$part" "$folder/"
done

echo "Installing Dots in $vault"
if ! output="$(cd "$folder/obsidian" && npm run install-vault 2>&1)"; then
    stop "$output"
fi

plugins="$KOBO/.adds/koreader/plugins"
if [[ -d "$plugins" ]]; then
    echo "Installing the plugin on the Kobo"
    rsync -rt --delete --exclude .DS_Store "$folder/kobo/readlater.koplugin/" "$plugins/readlater.koplugin/"
else
    echo "No Kobo with KOReader at $KOBO, so the plugin is not installed there. Connect it and run this again."
fi

echo "Putting the API on Cloudflare"
"$folder/read-later/api/deploy.sh"

cat << END

Installed. What is left:
- Obsidian: restart it, and turn on Dots at Settings, Community plugins if it is off.
- Kobo: eject it and restart KOReader. In Read later, Settings, choose API at Sync with.
- To sync over the Wi-Fi at home without the API, run this instead and choose Computer:
  $folder/read-later/server/start.sh pair
END
