if [ -x /opt/homebrew/bin/brew ]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
fi

FISH_ALIASES="$HOME/.config/fish/aliases.fish"

if [ -f $FISH_ALIASES ]; then
  source $FISH_ALIASES
fi

# Added by Obsidian
export PATH="$PATH:/Applications/Obsidian.app/Contents/MacOS"
