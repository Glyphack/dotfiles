#!/bin/bash
# Starts the reading server for your vault. Also: ./start.sh pair, kobos, forget <name>.
# The vault is $vault, from the shell or from your fish config.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -z "${vault:-}" ]] && command -v fish > /dev/null; then
    vault="$(fish -lc 'echo $vault')"
fi
command -v node > /dev/null || { echo "Node is missing: https://nodejs.org" >&2; exit 1; }
vault="${vault:-}" exec node reading-server.mjs "$@"
