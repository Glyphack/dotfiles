#!/usr/bin/env bash
# Runs one scenario inside the real KOReader (off screen) and prints its JSON
# result. Exit code: the scenario's (0 passed, 1 failed check, 2 Lua error,
# 3 scenario timeout), 124 when the hard timeout killed KOReader, 4 when no
# result was written, 5 for a bench problem.
#
#   bench/run.sh [options] bench/scenarios/<name>.lua
#     --home DIR      reuse this run folder (KOReader settings, books, plugin
#                     data persist between runs: a "restart" of KOReader)
#     --timeout SEC   hard timeout (default: scenario's, else 180)
#     --screen WxH    screen size (default 1264x1680, a Kobo Libra Colour)
#     --x11           use the X server on $DISPLAY (default :99) instead of
#                     SDL's offscreen driver
#     --quiet         print only the result, not where things are
#     --plugin DIR    test this readlater.koplugin folder instead of
#                     kobo/readlater.koplugin at the top of this repository
#     --also DIR      load this other plugin folder too (may be repeated)
#
# A scenario asks for things in comment lines anywhere in it:
#   -- bench: worker=real         start the server of the API (worker_server.py)
#   -- bench: timeout=120
#   -- bench: also=ereader-dashboard   the plugin of that name next to this one
set -uo pipefail

# The real path, as on a Kobo: reached through a link, KOReader would keep two
# notes about one book (one per path), and Reset would not be offered.
BENCH="$(cd "$(dirname "$0")" && pwd -P)"
APP="$BENCH/koreader/lib/koreader"
PLUGIN="$(realpath -m "$BENCH/../../../kobo/readlater.koplugin")"

HOME_DIR="" TIMEOUT="" SCREEN="1264x1680" X11=0 QUIET=0 ALSO=()
while [ $# -gt 0 ]; do
    case "$1" in
        --home) HOME_DIR="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --screen) SCREEN="$2"; shift 2 ;;
        --x11) X11=1; shift ;;
        --quiet) QUIET=1; shift ;;
        --plugin) PLUGIN="$(realpath "$2")"; shift 2 ;;
        --also) ALSO+=("$(realpath "$2")"); shift 2 ;;
        -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
        -*) echo "run: unknown option $1" >&2; exit 5 ;;
        *) break ;;
    esac
done
[ $# -eq 1 ] || { echo "usage: bench/run.sh [options] <scenario.lua>" >&2; exit 5; }
SCENARIO="$(realpath "$1")"
[ -f "$SCENARIO" ] || { echo "run: no such scenario: $1" >&2; exit 5; }
[ -x "$APP/luajit" ] || { echo "run: KOReader missing; run bench/setup.sh first" >&2; exit 5; }
[ -s "$BENCH/work/tls/ca.pem" ] || { echo "run: TLS files missing; run bench/setup.sh first" >&2; exit 5; }

# What the scenario asks for.
directive() { grep -oE -- "^-- bench:.*\b$1=[^ ]+" "$SCENARIO" | head -1 | sed -E "s/.*\b$1=([^ ]+).*/\1/"; }
[ -n "$TIMEOUT" ] || TIMEOUT="$(directive timeout)"
[ -n "$TIMEOUT" ] || TIMEOUT=180
NEEDS="$(directive also)"
[ -z "$NEEDS" ] || ALSO+=("$(dirname "$PLUGIN")/$NEEDS.koplugin")
for DIR in "$PLUGIN" "${ALSO[@]}"; do
    [ -f "$DIR/main.lua" ] || { echo "run: no plugin in $DIR" >&2; exit 5; }
done

NAME="$(basename "$SCENARIO" .lua)"
if [ -n "$HOME_DIR" ]; then
    RUN="$(mkdir -p "$HOME_DIR" && cd "$HOME_DIR" && pwd -P)"
else
    RUN="$BENCH/work/runs/$NAME-$(date +%Y%m%d-%H%M%S)-$$"
fi
mkdir -p "$RUN/home" "$RUN/ko/plugins" "$RUN/docs" "$RUN/out"
rm -f "$RUN/out/result.json"

# KOReader settings for a quiet start: no quickstart guide, file manager
# in the books folder, 300 dpi like the Kobo. Kept when the run folder is reused.
if [ ! -f "$RUN/ko/settings.reader.lua" ]; then
    cat > "$RUN/ko/settings.reader.lua" <<EOF
-- written by bench/run.sh
return {
    ["quickstart_shown_version"] = 999999999999,
    ["start_with"] = "filemanager",
    ["home_dir"] = "$RUN/docs",
    ["lastdir"] = "$RUN/docs",
    ["screen_dpi"] = 300,
    ["color_rendering"] = true,
}
EOF
fi
# The plugins are linked into this KOReader's user plugins folder.
ln -sfn "$PLUGIN" "$RUN/ko/plugins/readlater.koplugin"
ln -sfn "$BENCH/benchdriver.koplugin" "$RUN/ko/plugins/benchdriver.koplugin"
for DIR in "${ALSO[@]}"; do
    ln -sfn "$DIR" "$RUN/ko/plugins/$(basename "$DIR")"
done

SERVER_PID="" KO_PID=""
cleanup() {
    if [ -n "$KO_PID" ] && kill -0 "$KO_PID" 2>/dev/null; then
        kill -TERM -- "-$KO_PID" 2>/dev/null; sleep 1; kill -KILL -- "-$KO_PID" 2>/dev/null
    fi
    [ -z "$SERVER_PID" ] || { kill "$SERVER_PID" 2>/dev/null && wait "$SERVER_PID" 2>/dev/null; }
}
trap cleanup EXIT
trap 'exit 130' INT TERM

SERVER_ENV=() WORKER="$(directive worker)"
if [ -n "$WORKER" ]; then
    # Until the end of the run; it writes the ready file once it answers.
    READY="$RUN/out/worker.json" LOG="$RUN/out/worker.log"
    rm -f "$READY"
    python3 -I "$BENCH/worker_server.py" --run "$RUN" --ready-file "$READY" > "$LOG" 2>&1 &
    SERVER_PID="$!"
    for _ in $(seq 900); do [ -s "$READY" ] && break; sleep 0.1; done
    [ -s "$READY" ] || { echo "run: the server did not start:" >&2; cat "$LOG" >&2; exit 5; }
    ready() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$READY" "$1"; }
    SERVER_ENV+=(BENCH_WORKER_URL="$(ready api_url)" BENCH_WORKER_CONTROL_URL="$(ready control_url)"
        BENCH_WORKER_TOKEN="$(ready token)")
fi

VIDEO=offscreen
[ "$X11" = 1 ] && VIDEO=x11
W="${SCREEN%x*}" H="${SCREEN#*x}"
[ "$QUIET" = 1 ] || echo "run: $NAME in $RUN (server: ${WORKER:-none}, timeout ${TIMEOUT}s)" >&2

# KOReader with a clean environment: its own HOME and settings folder, never
# the user's. setsid makes it a process group we can kill as a whole.
(
    cd "$APP" || exit 5
    exec setsid env -i \
        PATH=/usr/local/bin:/usr/bin:/bin \
        HOME="$RUN/home" KO_HOME="$RUN/ko" XDG_DOCUMENTS_DIR="$RUN/docs" \
        LC_ALL=C.UTF-8 LANG=C.UTF-8 \
        DISPLAY="${DISPLAY:-:99}" SDL_VIDEODRIVER="$VIDEO" SDL_AUDIODRIVER=dummy \
        EMULATE_READER_W="$W" EMULATE_READER_H="$H" \
        BENCH_SCENARIO="$SCENARIO" BENCH_RESULT="$RUN/out/result.json" BENCH_OUT="$RUN/out" \
        BENCH_DOCS="$RUN/docs" BENCH_DIR="$BENCH" BENCH_PLUGIN_DIR="$PLUGIN" \
        BENCH_CA_FILE="$BENCH/work/tls/ca.pem" BENCH_TIMEOUT="$((TIMEOUT > 15 ? TIMEOUT - 10 : (TIMEOUT > 4 ? TIMEOUT - 3 : 1)))" \
        "${SERVER_ENV[@]}" \
        timeout -k 5 "$TIMEOUT" ./luajit reader.lua
) > "$RUN/out/koreader.log" 2>&1 &
KO_PID=$!
wait "$KO_PID"
KO_EXIT=$?
KO_PID_DONE="$KO_PID"
# Anything left in KOReader's process group goes.
kill -KILL -- "-$KO_PID_DONE" 2>/dev/null
KO_PID=""

if [ -s "$RUN/out/result.json" ]; then
    cat "$RUN/out/result.json"
    CODE="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8", errors="replace")).get("exit_code") or 0)' "$RUN/out/result.json" 2>/dev/null)"
    [ -n "$CODE" ] || { echo "run: result.json is not valid JSON" >&2; CODE=4; }
else
    echo "run: no result (KOReader exit $KO_EXIT). Last lines of $RUN/out/koreader.log:" >&2
    tail -30 "$RUN/out/koreader.log" >&2
    if [ "$KO_EXIT" = 124 ] || [ "$KO_EXIT" = 137 ]; then CODE=124; else CODE=4; fi
fi
[ "$QUIET" = 1 ] || echo "run: exit $CODE; log $RUN/out/koreader.log" >&2
exit "$CODE"
