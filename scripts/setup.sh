#!/usr/bin/env bash
#
# Sets up this Mac from the dotfiles.

set -euo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DOTFILES
LOCAL_SETUP="${LOCAL_SETUP:-$DOTFILES/setup.local.sh}"

install_packages() {
    local output
    if ! output="$(HOMEBREW_NO_AUTO_UPDATE=1 brew bundle install --quiet --file=Brewfile 2>&1)"; then
        echo "$output"
        echo "Some Brewfile packages failed to install, continuing the setup."
    fi
}

run_local_setup() {
    if [[ ! -x "$LOCAL_SETUP" ]]; then
        return
    fi
    "$LOCAL_SETUP"
}

# Links the configs listed in mise.toml and mise.personal.toml, replacing what
# is there.
link() {
    run_local_setup
    mise trust --quiet "$DOTFILES"
    MISE_ENV=personal mise dot apply --force --yes
}

# Installs the tools listed in the mise config and puts them on PATH.
install_tools() {
    mise install
    eval "$(mise activate bash --shims)"
}

build_karabiner() {
    uv run karabiner/build.py
    launchctl kickstart -k "gui/$(id -u)/org.pqrs.service.agent.Karabiner-Console-User-Server-v3" || true
}

# Installs the Obsidian plugin into the vault set by the fish config.
install_vault_plugin() {
    local vault
    vault="$(fish -lc 'echo $vault')"
    if [[ -z "$vault" ]]; then
        echo "Skipping the Obsidian plugin because vault is not set."
        return
    fi
    local output
    if ! output="$(cd obsidian && vault="$vault" npm run install-vault 2>&1)"; then
        echo "$output"
        return 1
    fi
    echo "Installed the Obsidian plugin into $vault."
}

cd "$DOTFILES"
install_packages
bash scripts/mac-settings.sh
link
install_tools
build_karabiner
install_vault_plugin
