#!/bin/sh
# Stand-in for the codex CLI, for tests/runner_test.sh. Speaks just enough of
# the `codex app-server` JSON-RPC protocol over stdio.
#
#   FAKE_MODE   ok (default) | signedout | rpcerror | slow (never answers
#               initialize in time) | slowstart (answers after 2 s) | dies
#               (exits at once with an error) | apikey | authother (another
#               error that mentions auth) | reordered (keys in another order,
#               with spaces, after a decoy notification carrying "id":3)
#   FAKE_LOG    file that gets one line per app-server start ("run") and one
#               per received method ("method <name>")
#
# Exits 97 unless started as `codex app-server --listen stdio://` from
# $XDG_RUNTIME_DIR, so a test notices when the runner changes either.

MODE=${FAKE_MODE:-ok}
LOG=${FAKE_LOG:-/dev/null}

if [ "$1" = "--version" ]; then
    echo "codex-cli 9.9.9"
    exit 0
fi
if [ "$1 $2 $3" != "app-server --listen stdio://" ] || [ "$#" -ne 3 ]; then
    echo "fake-codex: unexpected arguments: $*" >&2
    exit 97
fi
if [ "$(pwd -P)" != "$(cd "$XDG_RUNTIME_DIR" && pwd -P)" ]; then
    echo "fake-codex: not started from the runtime folder" >&2
    exit 97
fi

echo "run home=${CODEX_HOME:-unset}" >>"$LOG"

if [ "$MODE" = "dies" ]; then
    echo "error: unrecognized subcommand 'app-server' eyJhbGciOiJIUzI1NiJ9.secret sk-proj-abcdef" >&2
    exit 2
fi

# Notifications the real server sends in between
note() { printf '%s\n' '{"method":"configWarning","params":{"summary":"bubblewrap","details":null},"emittedAtMs":1}'; }

LIVE='{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","limitName":null,"normalModelSlug":null,"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":4102444800},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":4102531200},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},"individualLimit":null,"spendControlReached":false,"planType":"plus","rateLimitReachedType":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":4102444800},"secondary":{"usedPercent":31,"windowDurationMins":10080,"resetsAt":4102531200},"planType":"plus"}},"rateLimitResetCredits":{"availableCount":1,"credits":null},"accountId":"acct-test","rateLimitUpsell":null}'

while IFS= read -r line; do
    m=$(printf '%s' "$line" | sed -n 's/.*"method":"\([^"]*\)".*/\1/p')
    id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
    echo "method $m" >>"$LOG"
    case "$m" in
        initialize)
            [ "$MODE" = "slow" ] && sleep 30
            [ "$MODE" = "slowstart" ] && sleep 2
            [ "$MODE" = "reordered" ] && { printf '{ "result": { "platformOs": "linux", "userAgent": "codex-usage-widget/9.9.9 (Linux) fake" }, "id": %s, "jsonrpc": "2.0" }\n' "$id"; note; continue; }
            printf '{"id":%s,"result":{"userAgent":"codex-usage-widget/9.9.9 (Linux; x86_64) fake","codexHome":"%s","platformFamily":"unix","platformOs":"linux"}}\n' "$id" "${CODEX_HOME:-$HOME/.codex}"
            note ;;
        initialized) ;;
        account/read)
            case "$MODE" in
                signedout) printf '{"id":%s,"result":{"account":null,"userId":null,"requiresOpenaiAuth":true}}\n' "$id" ;;
                apikey) printf '{"id":%s,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}\n' "$id" ;;
                reordered) printf '{"result": {"requiresOpenaiAuth": true, "account": {"planType": "plus", "email": "user@example.invalid", "type": "chatgpt"}}, "id": %s}\n' "$id" ;;
                *) printf '{"id":%s,"result":{"account":{"type":"chatgpt","email":"user@example.invalid","planType":"plus"},"userId":"u-1","requiresOpenaiAuth":true}}\n' "$id" ;;
            esac ;;
        account/rateLimits/read)
            note
            case "$MODE" in
                signedout | apikey) printf '{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":%s}\n' "$id" ;;
                rpcerror) printf '{"error":{"code":-32603,"message":"backend unavailable"},"id":%s}\n' "$id" ;;
                authother) printf '{"error":{"code":-32603,"message":"auth token refresh failed: network unreachable"},"id":%s}\n' "$id" ;;
                reordered)
                    printf '%s\n' '{"method":"thread/decoy","params":{"id":3,"result":{"decoy":true}}}'
                    printf '{ "result": %s, "jsonrpc": "2.0", "id": %s }\n' "$LIVE" "$id" ;;
                *) printf '{"id":%s,"result":%s}\n' "$id" "$LIVE" ;;
            esac ;;
        *)
            printf '{"error":{"code":-32601,"message":"method not found"},"id":%s}\n' "${id:-0}" ;;
    esac
done
exit 0
