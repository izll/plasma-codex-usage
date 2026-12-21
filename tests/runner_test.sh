#!/bin/sh
# Tests contents/scripts/usage_report.sh against tests/fake-codex.sh.
# Run: sh tests/runner_test.sh   (exit status 0 when every check passes)

HERE=$(cd "$(dirname "$0")" && pwd -P)
SCRIPT="$HERE/../contents/scripts/usage_report.sh"
FAKE="$HERE/fake-codex.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/codex-runner-test.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/run" "$WORK/home/.codex" "$WORK/cfg-a" "$WORK/cfg-b"
chmod 700 "$WORK/run"
STATE="$WORK/run/codex-usage-widget"

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $*"; }
check() { # name, command...
    name=$1; shift
    if "$@"; then ok; else bad "$name"; fi
}
has() { printf '%s\n' "$OUT" | grep -q -- "$1"; }
hasnt() { ! printf '%s\n' "$OUT" | grep -q -- "$1"; }
line() { printf '%s\n' "$OUT" | grep -- "^$1" | head -n 1; }
runs() { [ -f "$WORK/log" ] && grep -c '^run' "$WORK/log" || echo 0; }
reports() { ls "$STATE"/*.report 2>/dev/null | wc -l | tr -d ' '; }
leftovers() { ls -A "$STATE" 2>/dev/null | grep -c '^\.' ; }

# Clean environment: no real codex, no real runtime dir or Codex home.
# EXEC=exec makes a background subshell become the runner, so its $! is the
# runner's own pid.
runner() {
    if [ "${CLI+set}" = set ]; then cli=$CLI; else cli=$FAKE; fi
    $EXEC env -i PATH=/usr/bin:/bin HOME="$WORK/home" ${NORUNTIME:-XDG_RUNTIME_DIR="$WORK/run"} \
        ${cli:+CODEX_USAGE_CLI="$cli"} CODEX_USAGE_HOME_LOOKUP="${LOOKUP:-0}" \
        CODEX_USAGE_CLI_TTL="${CLITTL:-300}" FAKE_LOG="$WORK/log" \
        FAKE_MODE="${MODE:-ok}" CODEX_USAGE_TTL="${TTL:-60}" CODEX_USAGE_TIMEOUT="${TMO:-20}" \
        ${CHOME:+CODEX_HOME="$CHOME"} ${CCFG:+CODEX_CONFIG_DIR="$CCFG"} sh "$SCRIPT" "$@"
}
reset_state() { rm -rf "$STATE" "$WORK/log"; }

chmod +x "$FAKE"

# 1. No Codex CLI
OUT=$(CLI="$WORK/nonexistent" runner poll)
check "nocli output" [ "$OUT" = "NOCLI" ]

# 2. No runtime folder: nothing runs
reset_state
OUT=$(NORUNTIME=XDG_RUNTIME_DIR= runner poll)
check "noruntime output" [ "$OUT" = "ERROR noruntime" ]
check "noruntime no run" [ "$(runs)" = "0" ]

# 3. No Codex home: nothing runs, nothing is created
reset_state
OUT=$(CHOME="$WORK/missing" runner poll)
check "nohome output" [ "$OUT" = "ERROR nohome" ]
check "nohome not created" [ ! -e "$WORK/missing" ]
check "nohome no run" [ "$(runs)" = "0" ]

# 4. Signed in, first poll asks the app-server
reset_state
OUT=$(runner poll)
check "version line" [ "$(line VERSION)" = "VERSION 9.9.9" ]
check "account line" has '^ACCOUNT {"id":2,"result":{"account":{"type":"chatgpt"'
check "result line" has '^RESULT {"id":3,"result":{"ordinaryUsageAllowed":true'
check "no notifications" hasnt 'configWarning'
check "no error" hasnt '^ERROR'
check "status fresh" [ "$(line STATUS)" = "STATUS 0 0 0" ]
check "one run" [ "$(runs)" = "1" ]
check "default home not passed" grep -q '^run home=unset$' "$WORK/log"
check "method order" [ "$(grep '^method' "$WORK/log" | tr '\n' ' ')" = "method initialize method initialized method account/read method account/rateLimits/read " ]
check "state mode 700" [ "$(stat -c %a "$STATE")" = "700" ]
check "report mode 600" [ "$(stat -c %a "$STATE"/*.report)" = "600" ]
check "no temp files" [ "$(leftovers)" = "0" ]

# 5. A second poll within the TTL shares the report
OUT=$(runner poll)
check "cached status" has '^STATUS 0 1 [0-9]'
check "cached result" has '^RESULT {"id":3'
check "still one run" [ "$(runs)" = "1" ]

# 6. force and TTL 0 always ask
OUT=$(runner force)
check "force fresh" [ "$(line STATUS)" = "STATUS 0 0 0" ]
check "force ran" [ "$(runs)" = "2" ]
OUT=$(TTL=0 runner poll)
check "ttl0 ran" [ "$(runs)" = "3" ]

# 7. Concurrent polls: one run under the lock, the other reads its report
reset_state
runner poll >"$WORK/out1" &
P1=$!
sleep 0.3
OUT=$(MODE=slowstart runner poll)
wait "$P1"
check "lock second got result" has '^RESULT {"id":3'
check "lock first got result" grep -q '^RESULT {"id":3' "$WORK/out1"
check "lock one run" [ "$(runs)" = "1" ]
reset_state
MODE=slowstart runner poll >"$WORK/out1" &
P1=$!
sleep 0.5
OUT=$(MODE=slowstart runner poll)
wait "$P1"
check "lock waits for slow run" [ "$(runs)" = "1" ]
check "lock shares slow run" has '^STATUS 0 1 '

# 8. A slow first start within the timeout still answers
reset_state
OUT=$(MODE=slowstart runner poll)
check "slowstart result" has '^RESULT {"id":3'

# 9. Timeout: no answer, nothing cached, no temp files, bounded time
reset_state
T0=$(date +%s)
OUT=$(MODE=slow TMO=2 runner poll)
T1=$(date +%s)
check "timeout marker" has '^ERROR timeout$'
check "timeout status" has '^STATUS 12[44] 0 0$\|^STATUS 137 0 0$'
check "timeout no cache" [ "$(reports)" = "0" ]
check "timeout no temp files" [ "$(leftovers)" = "0" ]
check "timeout bounded" [ $((T1 - T0)) -le 8 ]

# 10. A server that dies at once: quick, scrubbed, nothing cached
reset_state
T0=$(date +%s)
OUT=$(MODE=dies runner poll)
T1=$(date +%s)
check "dies marker" has '^ERROR noresponse 2$'
check "dies stderr" has '^STDERR error: unrecognized subcommand'
check "dies no jwt" hasnt 'eyJhbGci'
check "dies no key" hasnt 'sk-proj'
check "dies quick" [ $((T1 - T0)) -le 3 ]
check "dies no cache" [ "$(reports)" = "0" ]

# 11. Signed out (what the real server answers with an empty CODEX_HOME)
reset_state
OUT=$(MODE=signedout runner poll)
check "signedout marker" has '^ERROR signedout$'
check "signedout account null" has '^ACCOUNT {"id":2,"result":{"account":null'
check "signedout raw error" has '^RESULT {"error":{"code":-32600'
check "signedout cached" [ "$(reports)" = "1" ]
reset_state
OUT=$(MODE=apikey runner poll)
check "apikey marker" has '^ERROR signedout$'

# 12. Other JSON-RPC errors
reset_state
OUT=$(MODE=rpcerror runner poll)
check "rpc marker" has '^ERROR rpc -32603$'

# 13. Codex home: CODEX_HOME, then the old CODEX_CONFIG_DIR; one report each
reset_state
OUT=$(CHOME="$WORK/cfg-a" runner poll)
check "CODEX_HOME passed" grep -q "^run home=$WORK/cfg-a\$" "$WORK/log"
OUT=$(CCFG="$WORK/cfg-b" runner poll)
check "CODEX_CONFIG_DIR as CODEX_HOME" grep -q "^run home=$WORK/cfg-b\$" "$WORK/log"
OUT=$(runner poll)
check "one report per home" [ "$(reports)" = "3" ]
check "three runs" [ "$(runs)" = "3" ]

# 14. A state folder that is a link is refused
reset_state
mkdir -p "$WORK/elsewhere"
ln -s "$WORK/elsewhere" "$STATE"
OUT=$(runner poll)
check "symlink state refused" has '^ERROR state '
check "symlink no run" [ "$(runs)" = "0" ]
rm -f "$STATE"
mkdir -m 755 "$STATE"
OUT=$(runner poll)
check "loose mode fixed" [ "$(stat -c %a "$STATE")" = "700" ]
check "loose mode result" has '^RESULT {"id":3'

# 15. Stopped from outside mid-run: it exits 143 once the app-server talk
# ends, writes no report and leaves no temp files, also not later
reset_state
(MODE=slowstart EXEC=exec runner force >"$WORK/out2") &
P2=$!
sleep 0.7
kill -TERM "$P2"
wait "$P2"
RC=$?
check "term exit 143" [ "$RC" = "143" ]
check "term no output" [ ! -s "$WORK/out2" ]
check "term no report" [ "$(reports)" = "0" ]
check "term no temp files" [ "$(leftovers)" = "0" ]
sleep 1
check "term nothing later" [ "$(reports)" = "0" ] && [ "$(leftovers)" = "0" ]

# 16. Only the read-only methods were ever sent, in any test above
reset_state
for m in ok signedout rpcerror slowstart apikey; do MODE=$m TTL=0 runner poll >/dev/null; done
check "methods seen" [ -s "$WORK/log" ]
check "only allowed methods" sh -c "! grep '^method' \"\$1\" | grep -vqxE 'method (initialize|initialized|account/read|account/rateLimits/read)'" _ "$WORK/log"
# ...the script's messages carry no other method...
check "script messages" sh -c "! grep '^MSG_' \"\$1\" | grep -o '\"method\":\"[^\"]*\"' | grep -vqxE '\"method\":\"(initialize|initialized|account/read|account/rateLimits/read)\"'" _ "$SCRIPT"
check "four messages" [ "$(grep -c '^MSG_' "$SCRIPT")" = "4" ]
# ...and its send() passes exactly the four messages and nothing else, not
# even a mutating method with a read-only one nested inside it
{ echo 'WIDGET_VERSION=1.0'; grep '^MSG_' "$SCRIPT"; sed -n '/^send() {/,/^}/p' "$SCRIPT"; } >"$WORK/send.sh"
sends() { sh -c '. "$1"; send "$2"' _ "$WORK/send.sh" "$1" 2>/dev/null; }
for v in MSG_INIT MSG_INITIALIZED MSG_ACCOUNT MSG_LIMITS; do
    MSG=$(sh -c '. "$1"; eval "printf %s \"\$$2\""' _ "$WORK/send.sh" "$v")
    OUT=$(sends "$MSG")
    check "send passes $v" [ "$OUT" = "$MSG" ]
done
for MSG in \
    '{"jsonrpc":"2.0","id":9,"method":"account/rateLimitResetCredit/consume","params":{"x":{"method":"account/read"}}}' \
    '{"jsonrpc":"2.0","id":9,"method":"account/rateLimitResetCredit/consume"}' \
    '{"jsonrpc":"2.0","id":9,"method":"account/logout"}' \
    '{"jsonrpc":"2.0","id":9,"method":"account/login/start"}' \
    '{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}' \
    '{"jsonrpc":"2.0","id":2,"method":"account/read","params":{"refreshToken":true}}' \
    ''; do
    OUT=$(sends "$MSG")
    RC=$?
    check "send refuses $MSG" [ "$RC" -ne 0 ] && [ -z "$OUT" ]
done

# 17. Key order and spacing do not matter; a notification carrying "id":3
# and "result" is not the answer
reset_state
OUT=$(MODE=reordered runner poll)
check "reordered version" [ "$(line VERSION)" = "VERSION 9.9.9" ]
check "reordered account" has '^ACCOUNT {"result": {"requiresOpenaiAuth": true'
check "reordered result" has '^RESULT { "result": {"ordinaryUsageAllowed":true'
check "reordered no decoy" hasnt 'decoy'
check "reordered no error" hasnt '^ERROR'

# 18. Only the authentication-required answer means signed out
reset_state
OUT=$(MODE=authother runner poll)
check "auth mention is temporary" [ "$(line ERROR)" = "ERROR rpc -32603" ]

# 19. A fresh shared report is printed without looking for codex at all
reset_state
runner poll >/dev/null
OUT=$(CLI="$WORK/nonexistent" runner poll)
check "cache before lookup" has '^RESULT {"id":3'
check "cache before lookup status" has '^STATUS 0 1 '

# 20. The codex lookup is kept: found, and not found
reset_state
mkdir -p "$WORK/home/.local/bin" "$WORK/alt"
cp "$FAKE" "$WORK/home/.local/bin/codex"
OUT=$(CLI= LOOKUP=1 runner force)
check "lookup found" has '^RESULT {"id":3'
check "lookup kept" [ "$(cat "$STATE/cli")" = "$WORK/home/.local/bin/codex" ]
check "lookup file mode" [ "$(stat -c %a "$STATE/cli")" = "600" ]
cp "$FAKE" "$WORK/alt/codex"
printf '%s\n' "$WORK/alt/codex" >"$STATE/cli"
rm -f "$WORK/home/.local/bin/codex"
OUT=$(CLI= LOOKUP=1 runner force)
check "kept path used" has '^RESULT {"id":3'
rm -f "$WORK/alt/codex"
OUT=$(CLI= LOOKUP=0 runner force)
check "kept path gone, looks again" [ "$OUT" = "NOCLI" ]
check "not found kept" [ "$(cat "$STATE/cli")" = "none" ]
cp "$FAKE" "$WORK/home/.local/bin/codex"
rm -f "$STATE"/*.report
OUT=$(CLI= LOOKUP=1 runner poll)
check "not found stays within its TTL" [ "$OUT" = "NOCLI" ]
OUT=$(CLI= LOOKUP=1 runner force)
check "force looks again" has '^RESULT {"id":3'
printf 'none\n' >"$STATE/cli"
rm -f "$STATE"/*.report
OUT=$(CLI= LOOKUP=1 CLITTL=0 runner poll)
check "lookup TTL expires" has '^RESULT {"id":3'
rm -f "$WORK/home/.local/bin/codex"

# 21. Temp files of a killed run are removed after five minutes, fresh ones stay
reset_state
runner poll >/dev/null
for n in raw err report done cli; do
    : >"$STATE/.$n.OLD123"
    touch -d '10 minutes ago' "$STATE/.$n.OLD123"
done
: >"$STATE/.raw.NEW123"
OUT=$(runner force)
check "old temp files removed" [ "$(ls -A "$STATE" | grep -c 'OLD123')" = "0" ]
check "fresh temp file kept" [ -e "$STATE/.raw.NEW123" ]
check "report kept" [ "$(reports)" = "1" ]

# 22. Several installs: the highest `codex --version` wins, not the first one
# found (an old nvm Node version next to a newer ~/.local/bin install)
reset_state
mkdir -p "$WORK/home/.nvm/versions/node/v18.0.0/bin" "$WORK/home/.local/bin"
mkwrap() { # path version
    printf '#!/bin/sh\nif [ "$1" = "--version" ]; then echo "codex-cli %s"; exit 0; fi\nexec "%s" "$@"\n' "$2" "$FAKE" >"$1"
    chmod +x "$1"
}
mkwrap "$WORK/home/.nvm/versions/node/v18.0.0/bin/codex" 0.136.0
mkwrap "$WORK/home/.local/bin/codex" 0.174.0
OUT=$(CLI= LOOKUP=1 runner force)
check "newest install chosen" [ "$(head -n 1 "$STATE/cli")" = "$WORK/home/.local/bin/codex" ]
check "newest install answers" has '^RESULT {"id":3'
rm -f "$STATE/cli"
mkwrap "$WORK/home/.nvm/versions/node/v18.0.0/bin/codex" 0.180.1
OUT=$(CLI= LOOKUP=1 runner force)
check "newer nvm install chosen" [ "$(head -n 1 "$STATE/cli")" = "$WORK/home/.nvm/versions/node/v18.0.0/bin/codex" ]
rm -rf "$WORK/home/.nvm" "$WORK/home/.local/bin/codex"

echo "runner_test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
