#!/usr/bin/env bash

set -euo pipefail

REPO="Glyphack/dotfiles"
DOTFILES="${DOTFILES:-$HOME/Programming/dotfiles}"
BREW="/opt/homebrew/bin/brew"
SCRATCH_REPO="Glyphack/scratch"

install_homebrew() {
    if [[ -x "$BREW" ]]; then
        return
    fi
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
}

clone_dotfiles() {
    if [[ -d "$DOTFILES" ]]; then
        return
    fi
    mkdir -p "$(dirname "$DOTFILES")"
    git clone "https://github.com/$REPO.git" "$DOTFILES"
}

connect_github() {
    eval "$(mise activate bash --shims)"
    if ! gh auth status >/dev/null 2>&1; then
        gh auth login --git-protocol ssh
    fi
    git -C "$DOTFILES" remote set-url origin "git@github.com:$REPO.git"
}

clone_scratch() {
    local scratch
    scratch="$(fish -lc 'echo $SCRATCH_DIR')"
    if [[ -z "$scratch" ]]; then
        echo "SCRATCH_DIR is not set in the fish config."
        return 1
    fi
    if [[ -d "$scratch" ]]; then
        return
    fi
    gh repo clone "$SCRATCH_REPO" "$scratch"
}

install_homebrew
eval "$("$BREW" shellenv)"
clone_dotfiles
"$DOTFILES/scripts/setup.sh"
connect_github
clone_scratch
exec fish
