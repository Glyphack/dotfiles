# Everything that only makes sense on my own computers. Not loaded for a guest.

set -g __g_branch_prefix shaygan-

set -gx PROGRAMMING_DIR ~/Programming
set -gx DOTFILES $DOTFILES_DIR
set -gx WORKTREES_DIR $PROGRAMMING_DIR/wk
set -gx SCRATCH_DIR $PROGRAMMING_DIR/scratch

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
set -gx BREWFILE_PATH $DOTFILES_DIR/Brewfile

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
set -gx FZF_ALT_C_COMMAND "begin; \
fd -t d . $PROGRAMMING_DIR -d 1 -E wk 2>/dev/null; \
fd -t d . $HOME/Work -d 1 2>/dev/null; \
fd -t d . $WORKTREES_DIR -d 1 2>/dev/null; \
echo $HOME/Downloads\n$HOME/Documents\n$HOME/Movies\n$HOME/Work\n$HOME/Programming\n$vault/; end"

if test -x /opt/homebrew/bin/brew
    eval "$(/opt/homebrew/bin/brew shellenv fish)"
end
