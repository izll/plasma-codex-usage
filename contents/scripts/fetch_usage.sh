#!/bin/sh
# Read the latest Codex CLI rate-limit snapshot from local session logs.
# No network calls — everything comes from the Codex sessions directory.
#
# Output: JSON with usage data, or "NODATA" if no logs found.

CODEX_DIR="${CODEX_CONFIG_DIR:-${CODEX_HOME:-$HOME/.codex}}"
SESSIONS="$CODEX_DIR/sessions"

if [ ! -d "$SESSIONS" ]; then
    echo "NODATA"
    exit 0
fi

# Try the five most recently modified files first.
FILES=$(find "$SESSIONS" -name '*.jsonl' -type f -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)

if [ -z "$FILES" ]; then
    echo "NODATA"
    exit 0
fi

# Newer Codex CLIs log several limit types (limit_id "codex" is the account
# limit; others, e.g. "codex_bengalfox", are separate model quotas like
# GPT-Codex-Spark). Emit the newest line PER limit_id, account limit first.
# Legacy lines without limit_id count as the account limit.
select_snapshots() {
    awk '
{
    if (!match($0, /"rate_limits"[[:space:]]*:[[:space:]]*\{/)) next
    limits = substr($0, RSTART + RLENGTH)
    if (limits !~ /"used_percent"[[:space:]]*:[[:space:]]*[0-9]/) next

    id = "codex"
    if (match(limits, /"limit_id"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
        id = substr(limits, RSTART, RLENGTH)
        sub(/^"limit_id"[[:space:]]*:[[:space:]]*"/, "", id)
        sub(/"$/, "", id)
    }
    # Pick the newest snapshot per limit by its own timestamp, not by file
    # order: resuming an old session touches its file before it logs a new
    # snapshot, so a recently modified file can still hold a weeks-old value.
    ts = ""
    if (match($0, /"timestamp"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
        ts = substr($0, RSTART, RLENGTH)
        sub(/^"timestamp"[[:space:]]*:[[:space:]]*"/, "", ts)
        sub(/"$/, "", ts)
    }
    if (!(id in seen)) {
        order[n++] = id
        seen[id] = $0
        best[id] = ts
    } else if (ts > best[id]) {
        seen[id] = $0
        best[id] = ts
    }
}
END {
    # The first line must be the account quota, even when only model logs are recent.
    if (!("codex" in seen)) exit
    print seen["codex"]
    for (i = 0; i < n; i++) if (order[i] != "codex") print seen[order[i]]
}'
}

OUT=$(printf '%s\n' "$FILES" | head -5 | while IFS= read -r f; do
    tail -c 262144 "$f" 2>/dev/null | grep '"rate_limits"' | tac
done | select_snapshots)

# A model-only tail can hide the account record in an older file or earlier
# in the same file. Stream the full search only when the fast path misses.
if [ -z "$OUT" ]; then
    OUT=$(printf '%s\n' "$FILES" | while IFS= read -r f; do
        grep -F '"rate_limits"' "$f" 2>/dev/null
    done | select_snapshots)
fi

if [ -n "$OUT" ]; then
    printf '%s\n' "$OUT"
    exit 0
fi

echo "NODATA"
