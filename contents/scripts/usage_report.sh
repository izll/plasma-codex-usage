#!/bin/sh
# Asks the Codex CLI itself for the live usage limits, through the local
# JSON-RPC protocol of `codex app-server` over stdio (the one the IDE
# extensions use). `account/rateLimits/read` calls no model and uses no
# tokens. The widget never reads Codex's auth.json or its tokens.
#
# Usage: usage_report.sh [poll|force]
#   poll   reuse a report younger than CODEX_USAGE_TTL seconds (default 60)
#   force  always ask the app-server (the Refresh button)
#
# SAFETY: only the read-only methods in send() below are ever sent:
# initialize, initialized, account/read and account/rateLimits/read. Never
# add a mutating method (account/rateLimitResetCredit/consume spends the
# user's free limit reset; account/logout, account/login/*, config writes,
# thread/* ...), and never pass options such as --startup-sign-out.
#
# Order: runtime folder, Codex home, private state folder, lock, shared
# report (a fresh one is printed without looking for codex at all), codex
# lookup (kept for a while), then the app-server.
#
# The account is Codex's own: CODEX_HOME if set, else the widget's older
# CODEX_CONFIG_DIR, else ~/.codex. Several widgets on one account share one
# run per interval: the report is kept in
# $XDG_RUNTIME_DIR/codex-usage-widget/<hash of the Codex home>.report under a
# flock, written atomically.
#
# Output, one item per line (parsed by contents/ui/usageparse.js):
#   NOCLI                     the Codex CLI was not found; nothing else follows
#   ERROR noruntime           no XDG_RUNTIME_DIR; nothing was run
#   ERROR nohome              the Codex home folder does not exist (never ran)
#   ERROR state <reason>      no private state folder; nothing was run
#   BUSY                      another run held the lock too long
#   VERSION <x.y.z>           Codex version, from the initialize answer
#   ACCOUNT <json>            the account/read response line, as received
#   RESULT <json>             the account/rateLimits/read response line
#   ERROR signedout           Codex is not signed in (or uses an API key)
#   ERROR rpc <code>          the rate-limit read answered with another error
#   ERROR timeout             no answer in time (nothing cached)
#   ERROR noresponse <exit>   the app-server ended without an answer
#   STDERR <text>             start of its error output (one line, scrubbed)
#   STATUS <exit> <cached 0|1> <age_s>
#
# Test hooks: CODEX_USAGE_CLI (path of codex), CODEX_USAGE_TTL,
# CODEX_USAGE_TIMEOUT (seconds, default 20), CODEX_USAGE_CLI_TTL (seconds the
# codex lookup is kept, default 300), CODEX_USAGE_HOME_LOOKUP=0 (skip the nvm,
# ~/.local/bin and login-shell lookup).

MODE=${1:-poll}
TTL=${CODEX_USAGE_TTL:-60}
TIMEOUT=${CODEX_USAGE_TIMEOUT:-20}
CLI_TTL=${CODEX_USAGE_CLI_TTL:-300}
umask 077

case "$TTL" in '' | *[!0-9]*) TTL=60 ;; esac
case "$TIMEOUT" in '' | *[!0-9]*) TIMEOUT=20 ;; esac
case "$CLI_TTL" in '' | *[!0-9]*) CLI_TTL=300 ;; esac
[ "$MODE" = "force" ] && TTL=0

# --- Runtime folder -----------------------------------------------------------
# Every codex process runs from here (no project config applies) and the
# shared report lives here. Without it there is no safe place: give up.
if [ -z "$XDG_RUNTIME_DIR" ] || [ ! -d "$XDG_RUNTIME_DIR" ]; then
    echo "ERROR noruntime"
    exit 0
fi
RUNTIME=$XDG_RUNTIME_DIR
STATE="$RUNTIME/codex-usage-widget"

# --- Codex home ---------------------------------------------------------------
# Codex reads CODEX_HOME (CODEX_CONFIG_DIR is not a Codex variable; earlier
# versions of the widget used it, so it still counts as a fallback). Only an
# explicitly chosen home is handed on: the default stays Codex's own.
HOME_DIR=${CODEX_HOME:-${CODEX_CONFIG_DIR:-$HOME/.codex}}
if [ ! -d "$HOME_DIR" ]; then
    # Never create it: the widget does not write into Codex's folder
    echo "ERROR nohome"
    exit 0
fi
HOME_DIR=$(cd "$HOME_DIR" 2>/dev/null && pwd -P) || { echo "ERROR nohome"; exit 0; }
if [ -n "$CODEX_HOME" ] || [ -n "$CODEX_CONFIG_DIR" ]; then
    export CODEX_HOME="$HOME_DIR"
fi

# --- Shared state -------------------------------------------------------------
# Only a folder of our own, not a link, mode 700.
mkdir -m 700 "$STATE" 2>/dev/null
if [ -L "$STATE" ] || [ ! -d "$STATE" ] || [ ! -O "$STATE" ]; then
    echo "ERROR state $STATE is not a private folder of this user"
    exit 0
fi
chmod 700 "$STATE" 2>/dev/null
if [ "$(stat -c %a "$STATE" 2>/dev/null)" != "700" ]; then
    echo "ERROR state $STATE is not mode 700"
    exit 0
fi

hash_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | cut -c 1-16
    else
        cksum | cut -d ' ' -f 1
    fi
}
KEY=$(printf '%s\n' "$HOME_DIR" | hash_of)
CACHE="$STATE/$KEY.report"

# One run at a time per Codex home; the others wait for its report (a run
# takes at most the lookup's 10 s plus TIMEOUT and the kill grace).
exec 9>"$STATE/$KEY.lock"
if command -v flock >/dev/null 2>&1; then
    if ! flock -w $((TIMEOUT + 20)) 9; then
        echo "BUSY"
        exit 0
    fi
fi

age_of() {
    m=$(stat -c %Y "$1" 2>/dev/null) || return 1
    echo $(( $(date +%s) - m ))
}

# Temp files of a run that was killed (SIGKILL skips the EXIT trap). A live
# run is never older than a minute, so five minutes is safe for every key.
find "$STATE" -maxdepth 1 -type f \( -name '.raw.*' -o -name '.err.*' -o -name '.report.*' \
    -o -name '.done.*' -o -name '.cli.*' \) -mmin +5 -exec rm -f {} + 2>/dev/null

CACHED=0
AGE=0
if [ "$TTL" -gt 0 ] && [ -s "$CACHE" ]; then
    AGE=$(age_of "$CACHE") || AGE=""
    if [ -n "$AGE" ] && [ "$AGE" -ge 0 ] && [ "$AGE" -lt "$TTL" ]; then
        CACHED=1
    fi
fi

if [ "$CACHED" -eq 1 ]; then
    cat "$CACHE"
    echo "STATUS 0 1 $AGE"
    exit 0
fi

# --- Codex CLI ----------------------------------------------------------------
# plasmashell's PATH often lacks npm's global bin (nvm, ~/.local/bin), so look
# in the usual install places and finally ask a login shell.
newest() { # newest of the given glob matches, by version-sorted path
    for p in "$@"; do [ -x "$p" ] && printf '%s\n' "$p"; done | sort -V | tail -n 1
}
# Several installs can coexist (an old nvm Node version next to a newer
# ~/.local/bin one), so every candidate is collected and the one with the
# highest `codex --version` wins; without a version the first one found does.
codex_version() { # prints the version number of the given codex, or nothing
    ( cd "$RUNTIME" 2>/dev/null || cd /
      PATH="$(dirname "$1"):$PATH" timeout -k 1 5 "$1" --version ) 2>/dev/null </dev/null \
        | grep -o '[0-9][0-9]*\.[0-9][0-9.]*' | head -n 1
}
find_codex() {
    if [ -n "$CODEX_USAGE_CLI" ]; then
        [ -x "$CODEX_USAGE_CLI" ] && printf '%s\n' "$CODEX_USAGE_CLI"
        return
    fi
    {
        c=$(command -v codex 2>/dev/null)
        case "$c" in /*) [ -x "$c" ] && printf '%s\n' "$c" ;; esac
        if [ "$CODEX_USAGE_HOME_LOOKUP" != "0" ]; then
            for root in "${NVM_DIR:-$HOME/.nvm}" "$HOME/.nvm" "${XDG_CONFIG_HOME:-$HOME/.config}/nvm"; do
                newest "$root"/versions/node/*/bin/codex
            done
            for c in "$HOME/.local/bin/codex" "$HOME/.npm-global/bin/codex" "$HOME/.volta/bin/codex" \
                     "$HOME/.bun/bin/codex" /usr/local/bin/codex /usr/bin/codex \
                     /usr/lib/chatgpt/resources/codex; do  # the last: ChatGPT desktop app
                [ -x "$c" ] && printf '%s\n' "$c"
            done
            # A login profile may print other things too: keep the first executable
            ( cd "$RUNTIME" && exec timeout -k 2 10 bash -lc 'command -v codex' ) 2>/dev/null </dev/null \
                | while IFS= read -r c; do
                    case "$c" in /*) if [ -x "$c" ]; then printf '%s\n' "$c"; break; fi ;; esac
                done
        fi
    } | awk '!seen[$0]++' | {
        first="" best="" bestv=""
        while IFS= read -r c; do
            [ -n "$first" ] || first=$c
            v=$(codex_version "$c")
            [ -n "$v" ] || continue
            if [ -z "$bestv" ] || [ "$(printf '%s\n%s\n' "$bestv" "$v" | sort -V | tail -n 1)" != "$bestv" ]; then
                best=$c; bestv=$v
            fi
        done
        [ -n "$best" ] && printf '%s\n' "$best" || { [ -n "$first" ] && printf '%s\n' "$first"; }
    }
}

# The lookup result is kept for CODEX_USAGE_CLI_TTL seconds (default 300) in
# the state folder, so a missing or hard-to-find codex does not start a login
# shell on every poll. Refresh (force) looks again if none was found.
CLI_FILE="$STATE/cli"
CODEX=""
LOOK=1
if [ -n "$CODEX_USAGE_CLI" ]; then
    CODEX=$(find_codex)
    LOOK=0
else
    CLI_AGE=$(age_of "$CLI_FILE") || CLI_AGE=""
    if [ -n "$CLI_AGE" ] && [ "$CLI_AGE" -ge 0 ] && [ "$CLI_AGE" -lt "$CLI_TTL" ]; then
        KNOWN=$(head -n 1 "$CLI_FILE" 2>/dev/null)
        case "$KNOWN" in
            /*) if [ -x "$KNOWN" ]; then CODEX=$KNOWN; LOOK=0; fi ;;  # gone: look again
            none) [ "$MODE" = "force" ] || LOOK=0 ;;
        esac
    fi
    if [ "$LOOK" -eq 1 ]; then
        CODEX=$(find_codex)
        if CLI_TMP=$(mktemp "$STATE/.cli.XXXXXX"); then
            printf '%s\n' "${CODEX:-none}" >"$CLI_TMP" && mv -f "$CLI_TMP" "$CLI_FILE"
            rm -f "$CLI_TMP"
        fi
    fi
fi
if [ -z "$CODEX" ]; then
    echo "NOCLI"
    exit 0
fi

# --- One app-server conversation ----------------------------------------------
RAW=$(mktemp "$STATE/.raw.XXXXXX") || exit 1
ERR=$(mktemp "$STATE/.err.XXXXXX") || { rm -f "$RAW"; exit 1; }
TMP=$(mktemp "$STATE/.report.XXXXXX") || { rm -f "$RAW" "$ERR"; exit 1; }
DONE=$(mktemp "$STATE/.done.XXXXXX") || { rm -f "$RAW" "$ERR" "$TMP"; exit 1; }
trap 'rm -f "$RAW" "$ERR" "$TMP" "$DONE"' EXIT
# Stopped from outside: leave, never write a half report into the cache
trap 'exit 143' HUP INT TERM

WIDGET_VERSION=$(sed -n 's/.*"Version"[[:space:]]*:[[:space:]]*"\([0-9.]*\)".*/\1/p' \
    "$(dirname "$0")/../../metadata.json" 2>/dev/null | head -n 1)
[ -n "$WIDGET_VERSION" ] || WIDGET_VERSION=0

# The only messages this script can send. send() refuses anything else, so a
# careless edit cannot slip a mutating method in.
MSG_INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"codex-usage-widget","title":"Codex Usage widget","version":"'"$WIDGET_VERSION"'"}}}'
MSG_INITIALIZED='{"jsonrpc":"2.0","method":"initialized"}'
MSG_ACCOUNT='{"jsonrpc":"2.0","id":2,"method":"account/read","params":{"refreshToken":false}}'
# params null: older Codex versions (e.g. 0.136) reject any params object here
# ("invalid type: map, expected unit").
MSG_LIMITS='{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":null}'

send() {
    case "$1" in
        "$MSG_INIT" | "$MSG_INITIALIZED" | "$MSG_ACCOUNT" | "$MSG_LIMITS")
            printf '%s\n' "$1" ;;
        *)
            echo "usage_report.sh: refusing a message that is not one of the four read-only ones" >&2
            return 1 ;;
    esac
}

# The response with this id: a line with "id": <id> (any key order or
# spacing) and a "result" or "error" key, but no "method" key, which only
# notifications and server requests have. None of the three answers this
# script reads contains a "method" key.
responses() {
    grep -E "\"id\"[[:space:]]*:[[:space:]]*$1[[:space:]]*[,}]" "$RAW" 2>/dev/null \
        | grep -E '"(result|error)"[[:space:]]*:' | grep -Ev '"method"[[:space:]]*:'
}
answered() { [ -n "$(responses "$1" | head -n 1)" ]; }
response() { responses "$1" | head -n 1; }

# Ticks of 0.1 s, shared by both waits: the whole talk fits into TIMEOUT.
# A server that has already ended (DONE holds its exit status) answers no
# more; RAW gone means this script was stopped and has cleaned up.
TICKS=$((TIMEOUT * 10))
wait_for() { # ids...
    while [ "$TICKS" -gt 0 ]; do
        [ -s "$DONE" ] && return 1
        [ -e "$RAW" ] || return 1
        all=1
        for id in "$@"; do answered "$id" || { all=0; break; }; done
        [ "$all" -eq 1 ] && return 0
        sleep 0.1
        TICKS=$((TICKS - 1))
    done
    return 1
}

# The writer keeps the server's stdin open only until the answers are in:
# closing it makes the server exit, so a normal run takes about 0.5 s and a
# slow first start still gets the whole TIMEOUT; a server that ends early
# ends the writer too. The lock's descriptor is not passed on, so a stray
# server can never hold the lock.
(
    send "$MSG_INIT" || exit 0
    wait_for 1 || exit 0
    send "$MSG_INITIALIZED" || exit 0
    send "$MSG_ACCOUNT" || exit 0
    send "$MSG_LIMITS" || exit 0
    wait_for 2 3
) 9>&- | (
    cd "$RUNTIME" || exit 1
    # npm's codex is a node script: its own folder has node for nvm installs
    PATH="$(dirname "$CODEX"):$PATH" nice -n 10 timeout -k 2 "$TIMEOUT" "$CODEX" app-server --listen stdio://
    RC=$?
    [ -e "$DONE" ] && echo "$RC" >"$DONE"
) 9>&- >"$RAW" 2>"$ERR"
RC=$(cat "$DONE" 2>/dev/null)
RC=${RC:-1}

INIT_LINE=$(response 1)
ACCOUNT_LINE=$(response 2)
LIMITS_LINE=$(response 3)

if [ -z "$LIMITS_LINE" ]; then
    # No answer is no report: print why, keep the cache as it was
    case "$RC" in
        124 | 137 | 143) echo "ERROR timeout" ;;
        *) echo "ERROR noresponse $RC" ;;
    esac
    if [ -s "$ERR" ]; then
        # One printable line, nothing that looks like a token
        printf 'STDERR %s\n' "$(grep -v '^[[:space:]]*$' "$ERR" | head -c 300 | tr '\r\n\t' '   ' \
            | tr -cd '[:print:]' | sed -e 's/eyJ[A-Za-z0-9._-]*/***/g' -e 's/sk-[A-Za-z0-9_-]*/sk-***/g')"
    fi
    echo "STATUS $RC 0 0"
    exit 0
fi

{
    VERSION=$(printf '%s' "$INIT_LINE" | sed -n 's/.*"userAgent"[[:space:]]*:[[:space:]]*"[^"\/]*\/\([0-9][0-9.]*\).*/\1/p' | head -n 1)
    [ -n "$VERSION" ] && echo "VERSION $VERSION"
    [ -n "$ACCOUNT_LINE" ] && printf 'ACCOUNT %s\n' "$ACCOUNT_LINE"
    printf 'RESULT %s\n' "$LIMITS_LINE"
    # Signed out: the -32600 "authentication required" answer, or account/read
    # with no account that requires a sign-in. Any other error is temporary.
    if printf '%s' "$LIMITS_LINE" | grep -Eq '"error"[[:space:]]*:'; then
        CODE=$(printf '%s' "$LIMITS_LINE" | sed -n 's/.*"code"[[:space:]]*:[[:space:]]*\(-\{0,1\}[0-9]*\).*/\1/p' | head -n 1)
        if { [ "$CODE" = "-32600" ] && printf '%s' "$LIMITS_LINE" | grep -qi 'authentication required'; } \
            || { printf '%s' "$ACCOUNT_LINE" | grep -Eq '"account"[[:space:]]*:[[:space:]]*null' \
                 && printf '%s' "$ACCOUNT_LINE" | grep -Eq '"requiresOpenaiAuth"[[:space:]]*:[[:space:]]*true'; }; then
            echo "ERROR signedout"
        else
            echo "ERROR rpc ${CODE:-0}"
        fi
    fi
} >"$TMP"
mv -f "$TMP" "$CACHE"

cat "$CACHE"
echo "STATUS 0 0 0"
