if test -f ~/Programming/dotfiles/local.fish
    source ~/Programming/dotfiles/local.fish
end

set -gx VIMCONFIG $HOME/.config/nvim/
set -gx VISUAL nvim
set -gx EDITOR nvim

# Personal
set -gx PROGRAMMING_DIR ~/Programming
set -gx DOTFILES_DIR ~/Programming/dotfiles
set -gx DOTFILES ~/Programming/dotfiles
set -gx WORKTREES_DIR $PROGRAMMING_DIR/wk
set -gx SCRATCH_DIR $PROGRAMMING_DIR/scratch
# local.fish can set another vault
test -n "$vault"; or set -gx vault ~/Documents/vault

# Tools
set -gx GOPATH $HOME/go
set -gx GOBIN $GOPATH/bin
set -gx RUST_HOME $HOME/.cargo/bin
set -gx VIMDATA ~/.local/share/nvim
set -gx KUBECONFIG $HOME/.kube/config
set -gx HOME_BIN $HOME/bin
set -gx DOTFILES_BIN $DOTFILES_DIR/bin
set -gx ANDROID_HOME "$HOME/Library/Android/sdk"
set -gx NDK_HOME "$ANDROID_HOME/ndk/30.0.14904198"
if test -d "$HOME/flutter"
    set -gx FLUTTER_PATH $HOME/flutter/bin
else
    set -gx FLUTTER_PATH /Users/Shared/flutter/bin
end
set -gx BREWFILE_PATH "$HOME/Programming/dotfiles/Brewfile"

set -U fish_greeting
fish_add_path -g "$HOME/.rd/bin" \
    "/opt/homebrew/bin" \
    "$HOME_BIN" \
    "$DOTFILES_BIN" \
    "$PYENV_ROOT/bin" \
    "$GOBIN" \
    "$RUST_HOME" \
    "$FLUTTER_PATH" \
    "$HOME/.local/bin" \
    "$HOME_BIN/maelstrom" \
    "/opt/homebrew/opt/llvm/bin" \
    "$HOME/flutter/flutter/bin" \
    "$HOME/.gem/bin" \
    "/usr/local/opt/fzf/bin" \
    "/Applications/WezTerm.app/Contents/MacOS" \
    "/usr/local/go/bin" \
    "/usr/local/bin" \
    "/usr/bin" \
    "/bin" \
    "/usr/sbin" \
    "/sbin" \
    "/Applications/Obsidian.app/Contents/MacOS" \
    "$ANDROID_HOME/emulator" \
    "$ANDROID_HOME/platform-tools"

# Every executable in the dotfiles bin folder can be run by its name without
# the file extension, so bin/hue-on.sh runs as hue-on.
for script in $DOTFILES_BIN/*
    if not test -f $script; or not test -x $script
        continue
    end
    function (path change-extension '' (path basename $script)) --inherit-variable script
        $script $argv
    end
end

# I can quickly jump to my useful directories
set -gx FZF_DEFAULT_COMMAND "fd --hidden"
set -gx FZF_CTRL_T_COMMAND "$FZF_DEFAULT_COMMAND"
set -gx FZF_ALT_C_COMMAND 'begin; \
fd -t d . $PROGRAMMING_DIR -d 1 -E wk; \
for dir in (path filter -d ~/Work $WORKTREES_DIR); fd -t d . $dir -d 1; end; \
string join \\n (path filter -d ~/Downloads ~/Documents ~/Movies ~/Work ~/Programming $vault); end'

source "$__fish_config_dir/aliases.fish"

if status is-interactive
    bind -M insert \cf accept-autosuggestion
end

if test -x /opt/homebrew/bin/brew
    eval "$(/opt/homebrew/bin/brew shellenv fish)"
end
