#!/usr/bin/env bash
#
# Sets up this Mac from the dotfiles.
#
# With --guest it sets up only my shell, Neovim and Mac shortcuts on another
# computer, Mac or Linux. That needs no admin rights, installs no Mac apps and
# leaves the git config and the login shell alone. Run it again to update.
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/setup.sh)" -- --guest

set -euo pipefail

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

# Links the configs listed in mise.toml, replacing what is there. With
# MISE_ENV=personal also the ones in mise.personal.toml. mise stops when a
# folder to link is missing, and hammerspoon2/build is not in git.
link() {
    mise trust --quiet "$DOTFILES"
    mkdir -p hammerspoon2/build
    mise dot apply --force --yes
}

restart_karabiner() {
    launchctl kickstart -k "gui/$(id -u)/org.pqrs.service.agent.Karabiner-Console-User-Server-v3" ||
        echo "Karabiner-Elements is not running, its shortcuts work once you open it."
}

# Installs the tools listed in the mise config and puts them on PATH.
install_tools() {
    mise install
    eval "$(mise activate bash --shims)"
}

install_vault_plugin() {
    local vault="$1"
    local output
    if ! output="$(cd obsidian && vault="$vault" npm run install-vault 2>&1)"; then
        echo "$output"
        return 1
    fi
    echo "Installed the Obsidian plugin into $vault."
}

fetch_dotfiles() {
    if [[ ! -d "$DOTFILES" ]]; then
        git clone --quiet --depth 1 https://github.com/Glyphack/dotfiles.git "$DOTFILES"
        return
    fi
    if [[ ! -f "$DOTFILES/mise.personal.toml" ]]; then
        echo "$DOTFILES exists, but is something else or an old copy of my dotfiles. Nothing was changed. Rename it and run this again." >&2
        exit 1
    fi
    git -C "$DOTFILES" pull --quiet --ff-only ||
        echo "Kept $DOTFILES as it is, because it has changes that do not fit the update."
}

install_mise() {
    export PATH="$HOME/.local/bin:$PATH"
    if [[ ! -x "$HOME/.local/bin/mise" ]]; then
        curl -fsSL https://mise.run | MISE_QUIET=1 MISE_INSTALL_PATH="$HOME/.local/bin/mise" sh
    fi
}

install_guest_tools() {
    # My Macs have these from the Brewfile, so they are only listed here.
    if [[ ! -f mise/config.local.toml ]]; then
        printf '[tools]\n"aqua:fish-shell/fish-shell" = "latest"\n"aqua:neovim/neovim" = "latest"\n' >mise/config.local.toml
    fi
    echo "Installing the tools"
    mise -C "$HOME" install --quiet --yes || echo "Some tools failed to install, continuing the setup."
    echo "Installing the Neovim plugins"
    mise -C "$HOME" exec -- nvim --headless +qa >/dev/null 2>&1 || echo "Some plugins failed to install, start nvim to see why."
}

# Makes hammerspoon2/build, the folder Hammerspoon 2 loads, from the TypeScript
# config. The types of its API come with the app.
build_hammerspoon2() {
    local types="/Applications/Hammerspoon 2.app/Contents/Resources/hammerspoon.d.ts"
    if [[ ! -f "$types" ]]; then
        echo "Hammerspoon 2 is not installed, its config is compiled once you install it and run this again."
        return
    fi
    ln -sf "$types" hammerspoon2/hammerspoon.d.ts
    mise run hs2-build
}

# Installs the newest KoboDraw: its hub, its Spoon in hammerspoon2/build and,
# when the Kobo is plugged in over USB, its KOReader plugin.
install_kobodraw() {
    curl -fsSL https://github.com/glyphack-morph/kobo-draw/releases/latest/download/install.sh | bash
}

setup_guest() {
    DOTFILES="$HOME/Programming/dotfiles"
    fetch_dotfiles
    cd "$DOTFILES"
    install_mise
    link
    install_guest_tools
    if [[ "$(uname -s)" == Darwin ]]; then
        restart_karabiner
        build_hammerspoon2
    fi
    echo "Done. WezTerm opens fish. In another terminal, start it with: ~/.local/share/mise/shims/fish"
}

setup_mac() {
    DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    export DOTFILES
    LOCAL_SETUP="${LOCAL_SETUP:-$DOTFILES/setup.local.sh}"
    cd "$DOTFILES"
    install_packages
    bash scripts/mac-settings.sh
    run_local_setup
    MISE_ENV=personal link
    install_tools
    uv run karabiner/build.py
    restart_karabiner
    local vault
    vault="$(fish -lc 'echo $vault')"
    mkdir -p "$vault"
    install_vault_plugin "$vault"
    floating-notes/build.sh
    uv run floating-notes/setup_obsidian.py "$vault"
    mise run cobble
    build_hammerspoon2
    install_kobodraw
}

case "${1:-}" in
    --guest) setup_guest ;;
    "") setup_mac ;;
    *)
        echo "Usage: setup.sh [--guest]" >&2
        exit 1
        ;;
esac
