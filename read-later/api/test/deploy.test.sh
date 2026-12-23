#!/bin/bash
# Runs deploy.sh in a copy of this folder, with stand-ins for Cloudflare, the
# Keychain and npm. Nothing leaves this computer: ./test/deploy.test.sh
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
export STATE="$root/state" vault="$root/vault" KOBO="$root/kobo"
bin="$root/bin"
mkdir -p "$bin" "$root/api"
cp "$here/deploy.sh" "$root/api/"

cat > "$bin/npm" <<'STUB'
#!/bin/bash
echo "npm $*" >> "$STATE/calls"
case "$*" in
    *db:remote) grep -q '"database_id": "real-id"' wrangler.jsonc ;;
    *deploy)
        [[ ! -e "$STATE/no-deploy" ]] || { echo "deploy failed" >&2; exit 1; }
        echo '{"type":"deploy","targets":["'"$(cat "$STATE/target")"'"]}' > "$WRANGLER_OUTPUT_FILE_PATH" ;;
esac
STUB
cat > "$bin/npx" <<'STUB'
#!/bin/bash
shift 2
echo "wrangler $*" >> "$STATE/calls"
case "$*" in
    "whoami --json") [[ -e "$STATE/login" ]] ;;
    login) touch "$STATE/login" ;;
    "d1 list --json") [[ -e "$STATE/db" ]] && echo '[{"name":"other","uuid":"x"},{"name":"reading-mailbox","uuid":"real-id"}]' || echo '[{"name":"other","uuid":"x"}]' ;;
    "d1 create reading-mailbox") touch "$STATE/db" ;;
    "secret list") [[ -e "$STATE/secret" ]] && echo '[{"name":"TOKEN","type":"secret_text"}]' || echo '[]' ;;
    "secret put TOKEN") tr -d '\n' > "$STATE/secret" ;;
    *) exit 1 ;;
esac
STUB
cat > "$bin/security" <<'STUB'
#!/bin/bash
echo "security $*" >> "$STATE/calls"
if [[ "$1" == -i ]]; then sed 's/.* -w //' > "$STATE/keychain"; else cat "$STATE/keychain" 2> /dev/null; fi
STUB
cat > "$bin/curl" <<'STUB'
#!/bin/bash
echo "curl $*" >> "$STATE/calls"
if grep -qF "Bearer $(cat "$STATE/secret")\"" ; then echo '{"waiting":[],"articles":[]}'; else echo '{"error":"The token is missing or wrong."}'; fi
STUB
printf '#!/bin/bash\n' > "$bin/sleep"
chmod +x "$bin"/*

fresh() {
    rm -rf "$STATE" "$vault" "$KOBO"
    mkdir -p "$STATE" "$vault/.obsidian/plugins/dots" "$KOBO"
    echo reading-mailbox.me.workers.dev > "$STATE/target"
    cp "$here/wrangler.jsonc" "$root/api/"
}
run() {
    : > "$STATE/calls"
    code=0
    out="$(PATH="$bin:$PATH" "$root/api/deploy.sh" 2>&1)" || code=$?
}
failed=0
check() {
    if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failed=1; echo "$out" | sed 's/^/     /'; fi
}
called() { grep -q -- "$1" "$STATE/calls"; }
settings="$vault/.obsidian/plugins/dots/data.json"
address=https://reading-mailbox.me.workers.dev

fresh; run
token="$(cat "$STATE/keychain")"
check "the first time it logs in, makes the database and deploys" '[[ $code == 0 ]] && called "wrangler login" && called "d1 create" && called deploy'
check "the token is 64 characters, the same at Cloudflare and in the Keychain" '[[ ${#token} == 64 && "$(cat "$STATE/secret")" == "$token" ]]'
check "the token is never shown or in the arguments of a command" '[[ "$out" != *"$token"* ]] && ! called "$token"'
check "it checks that the Worker answers" '[[ "$out" == *"It works"* ]]'
check "Dots has the address" 'grep -qF "\"readingServer\": \"$address\"" "$settings"'
check "the Kobo has the address and the token" '[[ "$(cat "$KOBO/read-later-token.txt")" == "$address
$token" ]]'

rm "$KOBO/read-later-token.txt"
echo '{"readingServer":"'"$address"'","other":[1]}' > "$settings"
cp "$here/wrangler.jsonc" "$root/api/"
run
check "the next time, also from a new folder, it updates" '[[ $code == 0 ]] && called db:remote && called deploy'
check "with the same database and token" '! called "d1 create" && ! called "secret put" && ! called login && [[ "$(cat "$STATE/secret")" == "$token" ]]'
check "the other settings of Dots stay" 'grep -qF "\"other\":[1]" "$settings"'

fresh; touch "$STATE/login" "$STATE/db"; printf by-hand > "$STATE/secret"; rm -r "$KOBO"; run
check "a token made by hand stays, also without a Kobo" '[[ $code == 0 && "$(cat "$STATE/secret")" == by-hand && ! -e "$STATE/keychain" && "$out" == *"token already"* ]]'

fresh; echo '{"readingServer":"https://other.workers.dev"}' > "$settings"; run
check "another address in Dots stays, and it says so" '[[ $code == 0 && "$out" == *"another address: https://other.workers.dev"* ]] && grep -q other.workers.dev "$settings"'

fresh; touch "$STATE/no-deploy"; run
check "a deploy that fails stops it" '[[ $code != 0 && "$out" == *"deploy failed"* && ! -e "$STATE/secret" && ! -e "$settings" ]]'

fresh; rm -r "$vault/.obsidian"; run
check "without Dots in the vault it changes nothing" '[[ $code != 0 && ! -s "$STATE/calls" ]]'
exit $failed
