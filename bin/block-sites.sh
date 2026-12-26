#!/bin/bash
#
# Toggles blocking the sites below in /etc/hosts. Pass "block" or "unblock" to
# always do that instead of toggling.

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Block Sites
# @raycast.mode silent
# @raycast.icon 🚫

# Documentation:
# @raycast.author glyphack
# @raycast.description Toggle blocking the default list of sites in /etc/hosts

HOSTS_FILE="/etc/hosts"
SITES=("x.com" "instagram.com")

# Prints the hosts file lines that block each site and its www variant.
block_lines() {
    for site in "${SITES[@]}"; do
        echo "127.0.0.1 $site"
        echo "127.0.0.1 www.$site"
    done
}

is_blocked() {
    grep -qxFf <(block_lines) "$HOSTS_FILE"
}

is_every_site_blocked() {
    ! block_lines | grep -qvxFf "$HOSTS_FILE"
}

remove_block_lines() {
    local kept
    kept="$(mktemp)" || return 1
    # grep also fails when no line is left to keep.
    if ! grep -vxFf <(block_lines) "$HOSTS_FILE" > "$kept"; then
        rm "$kept"
        echo "Could not read the lines to keep, $HOSTS_FILE is not changed" >&2
        return 1
    fi
    cat "$kept" > "$HOSTS_FILE"
    rm "$kept"
}

flush_dns() {
    dscacheutil -flushcache
    killall -HUP mDNSResponder
}

block() {
    remove_block_lines || exit 1
    block_lines >> "$HOSTS_FILE"
    flush_dns
    echo "Blocked ${SITES[*]}"
}

unblock() {
    remove_block_lines || exit 1
    flush_dns
    echo "Unblocked ${SITES[*]}"
}

# Nothing to change, so the password dialog is not needed.
if [[ "$1" == "block" ]] && is_every_site_blocked; then
    echo "Already blocked ${SITES[*]}"
    exit 0
fi
if [[ "$1" == "unblock" ]] && ! is_blocked; then
    echo "Already unblocked ${SITES[*]}"
    exit 0
fi

# Changing /etc/hosts needs admin rights. When not running as root, the script
# asks for them with the macOS password dialog and runs itself again as root.
if [[ $EUID -ne 0 ]]; then
    exec osascript - "$(realpath "$0")" "$@" <<'EOF'
on run argv
    set command to ""
    repeat with arg in argv
        set command to command & quoted form of (arg as text) & " "
    end repeat
    set output to do shell script command with administrator privileges without altering line endings
    return text 1 thru -2 of output
end run
EOF
fi

case "$1" in
    "")
        if is_blocked; then
            unblock
        else
            block
        fi
        ;;
    block)
        block
        ;;
    unblock)
        unblock
        ;;
    *)
        echo "Usage: block-sites [block|unblock]"
        exit 1
        ;;
esac
