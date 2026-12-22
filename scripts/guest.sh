#!/usr/bin/env bash
#
# Sets up my shell, Neovim and Mac shortcuts on another computer, Mac or Linux:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/guest.sh)"
#
# Unlike setup.sh it needs no admin rights, installs no Mac apps and leaves the
# git config and the login shell alone. My other configs replace what is there.
# Run it again to update.

set -euo pipefail

DOTFILES="$HOME/Programming/dotfiles"
MISE="$HOME/.local/bin/mise"

fetch_dotfiles() {
    if [[ ! -d "$DOTFILES" ]]; then
        git clone --quiet --depth 1 https://github.com/Glyphack/dotfiles.git "$DOTFILES"
        return
    fi
    if [[ ! -f "$DOTFILES/scripts/link.sh" ]]; then
        echo "$DOTFILES exists, but is something else or an old version of my dotfiles. Nothing was changed. Rename it and run this again." >&2
        exit 1
    fi
    git -C "$DOTFILES" pull --quiet --ff-only ||
        echo "Kept $DOTFILES as it is, because it has changes that do not fit the update."
}

install_mise() {
    if [[ ! -x "$MISE" ]]; then
        curl -fsSL https://mise.run | MISE_QUIET=1 MISE_INSTALL_PATH="$MISE" sh
    fi
}

install_tools() {
    # My Macs have these from the Brewfile, so they are only listed here.
    local tools="$DOTFILES/mise/config.local.toml"
    if [[ ! -f "$tools" ]]; then
        printf '[tools]\n"aqua:fish-shell/fish-shell" = "latest"\n"aqua:neovim/neovim" = "latest"\n' >"$tools"
    fi
    echo "Installing the tools"
    "$MISE" -C "$HOME" install --quiet --yes || echo "Some tools failed to install, continuing the setup."
    echo "Installing the Neovim plugins"
    "$MISE" -C "$HOME" exec -- nvim --headless +qa >/dev/null 2>&1 || echo "Some plugins failed to install, start nvim to see why."
}

# Lets the Mac apps read the new configs.
restart_apps() {
    launchctl kickstart -k "gui/$(id -u)/org.pqrs.service.agent.Karabiner-Console-User-Server-v3" 2>/dev/null ||
        echo "Karabiner-Elements is not running, its shortcuts work once you install and open it."
    if [[ -d /Applications/Hammerspoon.app ]]; then
        pkill -x Hammerspoon || true
        sleep 1
        open -a Hammerspoon
    else
        echo "Hammerspoon is not installed, its shortcuts work once you install and open it."
    fi
}

main() {
    fetch_dotfiles
    install_mise
    bash "$DOTFILES/scripts/link.sh"
    install_tools
    if [[ "$(uname -s)" == Darwin ]]; then
        restart_apps
    fi
    echo "Done. WezTerm opens fish. In another terminal, start it with: ~/.local/share/mise/shims/fish"
}

main "$@"
