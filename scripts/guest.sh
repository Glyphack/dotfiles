#!/usr/bin/env bash
#
# Sets up my shell, editor and Mac shortcuts on a computer without my full
# setup. Run it again to update:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/guest.sh)"
#
# Everything is in ~/.glyphack, which needs no admin rights. On a Mac, WezTerm
# and Hammerspoon get a link to the configs in there and Karabiner gets a
# profile of its own.
#
# Start the shell:  ~/.glyphack/bin/fish
# Undo everything:  ~/.glyphack/bin/guest remove
#
# DOTFILES_SRC takes the configs from a local folder, to test changes.

set -euo pipefail

ROOT="$HOME/.glyphack"
CONFIG="$ROOT/config"
CONFIGS=(fish nvim mise wezterm hammerspoon karabiner scripts)
MISE=v2026.12.14
FISH=aqua:fish-shell/fish-shell@4.10.0
NVIM=aqua:neovim/neovim@0.13.0

fetch_configs() {
    local new="$ROOT/config.new" host="${XDG_CONFIG_HOME:-$HOME/.config}" name
    rm -rf "$new"
    mkdir -p "$new"
    if [[ -n "${DOTFILES_SRC:-}" ]]; then
        (cd "$DOTFILES_SRC" && cp -R "${CONFIGS[@]}" "$new")
    else
        curl -fsSL https://codeload.github.com/Glyphack/dotfiles/tar.gz/refs/heads/master |
            tar -xzf - -C "$new" --strip-components=1 "${CONFIGS[@]/#/dotfiles-master/}"
    fi
    # Neovim runs with this config folder, and git and gh in it need their own.
    for name in git gh; do
        ln -s "$host/$name" "$new/$name"
    done
    rm -rf "$CONFIG"
    mv "$new" "$CONFIG"
}

# Puts a program that mise installed in bin, started with my folders.
wrap() {
    local name="$1" tool="$2" path
    path="$(mise where "$tool")"
    path="$(find "$path/" -name "$name" -type f -perm -100 | head -n 1)"
    printf '#!/bin/sh\n. "%s"\nexec "%s" "$@"\n' "$CONFIG/scripts/guest-env.sh" "$path" >"$ROOT/bin/$name"
    chmod +x "$ROOT/bin/$name"
}

install_tools() {
    # A mise config in the folder this starts from must not count.
    cd "$ROOT"
    if [[ ! -x "$ROOT/bin/mise" ]]; then
        curl -fsSL https://mise.run |
            MISE_VERSION="$MISE" MISE_QUIET=1 MISE_INSTALL_PATH="$ROOT/bin/mise" MISE_INSTALL_HELP=0 sh
    fi
    echo "Installing the tools"
    mise install --quiet --yes "$FISH" "$NVIM"
    mise install --quiet --yes || echo "Some tools failed to install, continuing the setup."
    mise reshim
    wrap fish "$FISH"
    wrap nvim "$NVIM"
    ln -sfn "$CONFIG/scripts/guest.sh" "$ROOT/bin/guest"
}

# Links one of my configs to where its app looks. What is there moves aside. A
# link to somewhere else leads to a dotfiles repo, so that stays.
link_config() {
    local source="$CONFIG/$1" target="$2"
    if [[ -L "$target" ]]; then
        if [[ "$(readlink "$target")" != "$source" ]]; then
            echo "Kept $target, it is a link to $(readlink "$target")"
        fi
        return
    fi
    if [[ -e "$target" ]]; then
        if [[ -e "$target.before-glyphack" ]]; then
            echo "Kept $target, because $target.before-glyphack already exists"
            return
        fi
        mv "$target" "$target.before-glyphack"
        echo "Moved $target to $target.before-glyphack"
    fi
    mkdir -p "$(dirname "$target")"
    ln -s "$source" "$target"
}

unlink_config() {
    local source="$CONFIG/$1" target="$2"
    if [[ "$(readlink "$target" || true)" != "$source" ]]; then
        return
    fi
    rm "$target"
    if [[ -e "$target.before-glyphack" ]]; then
        mv "$target.before-glyphack" "$target"
    fi
}

restart_hammerspoon() {
    pkill -x Hammerspoon || true
    sleep 1
    open -a Hammerspoon
}

karabiner() {
    "$ROOT/bin/nvim" -l "$CONFIG/karabiner/guest.lua" "$1"
}

setup_mac() {
    link_config wezterm "$HOME/.config/wezterm"
    if [[ -d /Applications/Hammerspoon.app ]]; then
        link_config hammerspoon "$HOME/.hammerspoon"
        restart_hammerspoon
    else
        echo "Skipped the Hammerspoon shortcuts, the app is not installed."
    fi
    karabiner add
}

remove() {
    if [[ "$(uname -s)" == Darwin ]]; then
        karabiner remove
        unlink_config wezterm "$HOME/.config/wezterm"
        if [[ "$(readlink "$HOME/.hammerspoon" || true)" == "$CONFIG/hammerspoon" ]]; then
            unlink_config hammerspoon "$HOME/.hammerspoon"
            restart_hammerspoon
        fi
    fi
    # Go makes its downloads read only.
    chmod -R u+w "$ROOT"
    rm -rf "$ROOT"
    echo "Removed $ROOT"
}

main() {
    if [[ "${1:-}" == remove ]]; then
        remove
        exit
    fi
    mkdir -p "$ROOT/bin"
    fetch_configs
    (
        # shellcheck source=guest-env.sh
        source "$CONFIG/scripts/guest-env.sh"
        install_tools
        echo "Installing the Neovim plugins"
        nvim --headless +qa >"$ROOT/nvim-install.log" 2>&1 || echo "This failed, see $ROOT/nvim-install.log"
    )
    if [[ "$(uname -s)" == Darwin ]]; then
        setup_mac
    fi
    echo "Done. Start the shell with ~/.glyphack/bin/fish, undo with ~/.glyphack/bin/guest remove"
    if [[ -t 1 ]] && (exec </dev/tty) 2>/dev/null; then
        exec "$ROOT/bin/fish" </dev/tty
    fi
}

main "$@"
