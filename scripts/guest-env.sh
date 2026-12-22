# Sourced by the programs in ~/.glyphack/bin, see guest.sh.
export DOTFILES_GUEST="$HOME/.glyphack"

if [ "${XDG_CONFIG_HOME:-}" != "$DOTFILES_GUEST/config" ]; then
    [ -z "${XDG_CONFIG_HOME:-}" ] || export HOST_XDG_CONFIG_HOME="$XDG_CONFIG_HOME"
    [ -z "${XDG_DATA_HOME:-}" ] || export HOST_XDG_DATA_HOME="$XDG_DATA_HOME"
    [ -z "${XDG_STATE_HOME:-}" ] || export HOST_XDG_STATE_HOME="$XDG_STATE_HOME"
    [ -z "${XDG_CACHE_HOME:-}" ] || export HOST_XDG_CACHE_HOME="$XDG_CACHE_HOME"
fi
export XDG_CONFIG_HOME="$DOTFILES_GUEST/config" XDG_DATA_HOME="$DOTFILES_GUEST/data"
export XDG_STATE_HOME="$DOTFILES_GUEST/state" XDG_CACHE_HOME="$DOTFILES_GUEST/cache"

export MISE_CONFIG_DIR="$XDG_CONFIG_HOME/mise" MISE_DATA_DIR="$XDG_DATA_HOME/mise"
export MISE_STATE_DIR="$XDG_STATE_HOME/mise" MISE_CACHE_DIR="$XDG_CACHE_HOME/mise"
# Without this, mise also uses the mise config of this computer.
export MISE_CEILING_PATHS="$HOME"
export MISE_RUSTUP_HOME="$XDG_DATA_HOME/rustup" MISE_CARGO_HOME="$XDG_DATA_HOME/cargo"

export SHELL="$DOTFILES_GUEST/bin/fish"
export PATH="$DOTFILES_GUEST/bin:$MISE_DATA_DIR/shims:$PATH"
