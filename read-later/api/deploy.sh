#!/bin/bash
# Puts the API on your Cloudflare account, or updates it. Nothing runs this by
# itself. It needs a Mac, because it keeps the token in the Keychain.
# The vault is $vault, from the shell or from your fish config. $KOBO is the
# drive of the Kobo, when it is not where a Mac puts it.
set -euo pipefail
cd "$(dirname "$0")"

stop() {
    echo "$1" >&2
    exit 1
}

if [[ -z "${vault:-}" ]] && command -v fish > /dev/null; then
    vault="$(fish -lc 'echo $vault')"
fi
settings="${vault:-}/.obsidian/plugins/dots/data.json"
[[ -d "$(dirname "$settings")" ]] || stop "Dots is not installed in the vault '${vault:-}'. Run: vault=~/path/to/your/vault ./deploy.sh"
command -v npm > /dev/null || stop "Node is missing: https://nodejs.org"
command -v security > /dev/null || stop "This needs a Mac, because the token is kept in the Keychain."
kobo="${KOBO:-/Volumes/KOBOeReader}"

# Writes the address in the settings of Dots when there is none, and prints
# the one that is there.
dots_address() {
    node -e '
        const fs = require("fs");
        const [file, address] = process.argv.slice(1);
        const settings = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : {};
        if (!settings.readingServer) {
            settings.readingServer = address;
            fs.writeFileSync(file, JSON.stringify(settings, null, 2));
        }
        console.log(settings.readingServer);
    ' "$settings" "$1"
}

wrangler() {
    npx --no-install wrangler "$@"
}

# The token is in the Keychain, so that it is never on the screen or in a file.
token() {
    security find-generic-password -a reading-mailbox -s obsidian-reader -w 2> /dev/null
}

make_token() {
    # Over stdin, because other programs can see the arguments of a command.
    printf 'add-generic-password -a reading-mailbox -s obsidian-reader -w %s\n' "$(openssl rand -hex 32)" |
        security -i > /dev/null
    token > /dev/null || stop "The token could not be saved in the Keychain."
}

database_id() {
    wrangler d1 list --json | node -e '
        const all = JSON.parse(require("fs").readFileSync(0, "utf8"));
        console.log(all.find((one) => one.name === "reading-mailbox")?.uuid ?? "");
    '
}

if ! output="$(npm ci 2>&1)"; then
    stop "$output"
fi
wrangler whoami --json > /dev/null 2>&1 || wrangler login

id="$(database_id)"
if [[ -z "$id" ]]; then
    wrangler d1 create reading-mailbox < /dev/null
    id="$(database_id)"
fi
[[ -n "$id" ]] || stop "The database reading-mailbox is not in your Cloudflare account."
node -e '
    const fs = require("fs");
    const [file, id] = process.argv.slice(1);
    const config = fs.readFileSync(file, "utf8");
    fs.writeFileSync(file, config.replace(/("database_id": ")[^"]*/, (_, key) => key + id));
' wrangler.jsonc "$id"
# Without a keyboard it does not ask if it may change the database.
npm run --silent db:remote < /dev/null

result="$(mktemp)"
WRANGLER_OUTPUT_FILE_PATH="$result" npm run --silent deploy
address="$(grep -oE '[a-z0-9.-]+\.workers\.dev' "$result" | tail -1 || true)"
rm -f "$result"
[[ -n "$address" ]] || stop "Cloudflare did not give the address of the API."
address="https://$address"

# A token that is there stays, because Dots and the Kobo have it too.
output="$(wrangler secret list)"
if [[ "$output" != *'"TOKEN"'* ]]; then
    token > /dev/null || make_token
    token | wrangler secret put TOKEN
fi

echo "The API is at $address"
if token > /dev/null; then
    for try in 1 2 3 4 5 6 7 8 9 10; do
        output="$(printf 'header = "Authorization: Bearer %s"\n' "$(token)" |
            curl -s -m 10 -K - "$address/inbox" || true)"
        [[ "$output" != *'"articles"'* ]] || break
        sleep 3
    done
    if [[ "$output" == *'"articles"'* ]]; then
        echo "It works: it knows its token, and it has its database."
    else
        echo "It does not work yet. It answers: $output. A new address can take some minutes: run this again then."
    fi
fi

output="$(dots_address "$address")"
[[ "$output" == "$address" ]] || echo "Dots uses another address: $output. Change it at Settings, Dots, Reading server."
if token > /dev/null; then
    echo "Paste the token at Settings, Dots, Reading server token, on the Mac and on the iPhone. This copies it:"
    echo "  security find-generic-password -a reading-mailbox -s obsidian-reader -w | pbcopy"
    if [[ -d "$kobo" ]]; then
        printf '%s\n%s\n' "$address" "$(token)" > "$kobo/read-later-token.txt"
        echo "The Kobo has the address and the token too. The plugin takes them when you open Read later, and removes the file."
    fi
else
    echo "The API has its token already, the one you made before. It stays the same."
fi
