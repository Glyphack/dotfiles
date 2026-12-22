#!/usr/bin/env bash
#
# Links the configs listed in mise.toml, replacing what is there. With
# MISE_ENV=personal also the ones in mise.personal.toml.
#
# What gets replaced is first saved in this repo, as a commit in refs/replaced.
# That is not a branch, so git push does not send it anywhere.

set -euo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MISE="$(command -v mise || echo "$HOME/.local/bin/mise")"

# Prints the files and links that are about to be replaced, relative to home.
# Links into this repo are skipped, because their content is already in it.
list_replaced() {
    "$MISE" -C "$DOTFILES" dot status --json |
        awk -F'"' '$2 == "target" { target = $4 } $2 == "state" && $4 == "differs" { print target }' |
        while IFS= read -r target; do
            target="${target/#\~/$HOME}"
            find "${target#"$HOME"/}" -name .git -prune -o \
                \( -type f -o -type l ! -lname "*${DOTFILES#"$HOME"/}/*" \) -print0
        done
}

# Adds them to what was saved before, so the last commit has every saved file.
save_replaced() {
    local git=(git --git-dir="$DOTFILES/.git" --work-tree="$HOME" -c user.name=dotfiles -c user.email=dotfiles@localhost)
    local scratch parent commit
    scratch="$(mktemp -d)"
    cd "$HOME"
    list_replaced >"$scratch/files"
    if [[ ! -s "$scratch/files" ]]; then
        rm -r "$scratch"
        return
    fi
    export GIT_INDEX_FILE="$scratch/index"
    parent="$("${git[@]}" rev-parse --quiet --verify refs/replaced || true)"
    if [[ -n "$parent" ]]; then
        "${git[@]}" read-tree "$parent"
    fi
    "${git[@]}" update-index -z --add --replace --stdin <"$scratch/files"
    commit="$("${git[@]}" commit-tree "$("${git[@]}" write-tree)" ${parent:+-p "$parent"} -m "Configs replaced on $(date '+%Y-%m-%d %H:%M')")"
    "${git[@]}" update-ref refs/replaced "$commit"
    unset GIT_INDEX_FILE
    rm -r "$scratch"
    echo "Saved the configs that were here. See them with: git -C $DOTFILES show --stat replaced"
}

"$MISE" trust --quiet "$DOTFILES"
save_replaced
"$MISE" -C "$DOTFILES" dot apply --force --yes
