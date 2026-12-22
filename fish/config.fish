# The repo this config lives in, also when ~/.config/fish is a link to it.
set -gx DOTFILES_DIR (path resolve $__fish_config_dir/..)

if test -f $DOTFILES_DIR/local.fish
    source $DOTFILES_DIR/local.fish
end

set -g fish_greeting

set -gx FZF_DEFAULT_COMMAND "fd --hidden"
set -gx FZF_CTRL_T_COMMAND "$FZF_DEFAULT_COMMAND"
set -gx FZF_ALT_C_COMMAND "fd -t d . $HOME -d 2"

# scripts/guest-env.sh sets DOTFILES_GUEST on a computer without my full setup.
if set -q DOTFILES_GUEST
    fish_add_path --path --move $DOTFILES_GUEST/bin
else
    source "$__fish_config_dir/personal.fish"
end

if type -q nvim; or not set -q DOTFILES_GUEST
    set -gx VIMCONFIG $HOME/.config/nvim/
    set -gx VISUAL nvim
    set -gx EDITOR nvim
    source "$__fish_config_dir/aliases.fish"
end

if status is-interactive
    bind -M insert \cf accept-autosuggestion
end
