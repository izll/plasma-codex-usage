/*
    SPDX-FileCopyrightText: 2026 izll
    SPDX-License-Identifier: GPL-3.0-or-later

    Reads what the two usage sources print and turns both into one shape:
    - contents/scripts/usage_report.sh: the live limits from `codex app-server`
      (account/rateLimits/read, camelCase), see parseRunnerOutput()
    - contents/scripts/fetch_usage.sh: the newest rate_limits snapshot of the
      session logs (snake_case), see parseSessionLogs()

    Windows are told apart by their length, never by their position: on a
    Plus plan `primary` is the 5-hour window and `secondary` the weekly one
    (the reverse of what the widget assumed up to 1.4.0, issue #2).
*/
.pragma library

var WEEKLY_MINUTES = 10080
var SESSION_MINUTES = 300

// ── Small helpers ──────────────────────────────────────────────

function num(v) {
    if (v === null || v === undefined || v === "") return NaN
    var n = Number(v)
    return isFinite(n) ? n : NaN
}

function windowKind(minutes) {
    if (minutes === WEEKLY_MINUTES) return "weekly"
    if (minutes === SESSION_MINUTES) return "session"
    return "other"
}

// "7d" / "5h" / "90m" style short label for a window length
function windowLabel(minutes) {
    if (!minutes || minutes <= 0) return ""
    if (minutes % 1440 === 0) return (minutes / 1440) + "d"
    if (minutes % 60 === 0) return (minutes / 60) + "h"
    return minutes + "m"
}

var PLAN_NAMES = {
    "free": "Free", "go": "Go", "plus": "Plus", "pro": "Pro",
    "prolite": "Pro Lite", "promax": "Pro Max", "team": "Team",
    "business": "Business", "enterprise": "Enterprise", "edu": "Edu",
    "edu_plus": "Edu Plus", "edu_pro": "Edu Pro"
}

function planName(planType) {
    if (!planType || typeof planType !== "string" || planType === "unknown") return ""
    if (PLAN_NAMES[planType]) return PLAN_NAMES[planType]
    return planType.split("_").map(function(w) {
        return w ? w.charAt(0).toUpperCase() + w.slice(1) : w
    }).join(" ")
}

// One window in the common shape. A window whose reset time has passed shows
// 0% until fresh data arrives: the old value belongs to a window that is over.
function makeWindow(percent, minutes, resetMs, nowMs) {
    var p = num(percent)
    var m = num(minutes)
    var r = num(resetMs)
    var w = {
        kind: windowKind(m),
        minutes: isNaN(m) ? 0 : m,
        rawPercent: isNaN(p) ? 0 : p,
        percent: isNaN(p) ? 0 : p,
        resetMs: isNaN(r) || r <= 0 ? 0 : r,
        expired: false
    }
    if (w.resetMs > 0 && w.resetMs <= nowMs) {
        w.percent = 0
        w.resetMs = 0
        w.expired = true
    }
    return w
}

// Picks the panel's main window and the popup's second one from a list:
// the weekly window is the main one when there is one, else the longest;
// the second is the 5-hour window when there is one, else the next longest.
function assignSlots(windows) {
    var list = (windows || []).filter(function(w) { return w !== null && w !== undefined })
    var byLength = list.slice().sort(function(a, b) { return b.minutes - a.minutes })
    var main = null
    for (var i = 0; i < list.length; i++) if (list[i].kind === "weekly") { main = list[i]; break }
    if (!main && byLength.length > 0) main = byLength[0]
    var rest = byLength.filter(function(w) { return w !== main })
    var second = null
    for (var j = 0; j < rest.length; j++) if (rest[j].kind === "session") { second = rest[j]; break }
    if (!second && rest.length > 0) second = rest[0]
    return { main: main, second: second }
}

function emptyUsage(source) {
    return {
        source: source,
        weekly: null,
        secondary: null,
        extras: [],
        planType: "",
        plan: "",
        credits: null,
        spendControlReached: null,
        rateLimitReachedType: null,
        limitReached: false,
        ordinaryUsageAllowed: null,
        resetCreditsAvailable: 0,
        tokens: null,
        snapshotMs: 0
    }
}

// "Usage limit reached": Codex names the reached limit, spend control is on,
// or a current window is full. ordinaryUsageAllowed false alone is not
// enough: it can be normal on credit-based plans.
function finishLimitFlags(u) {
    var full = function(w) { return w !== null && w !== undefined && w.percent >= 100 }
    u.limitReached = (u.rateLimitReachedType !== null && u.rateLimitReachedType !== undefined && u.rateLimitReachedType !== "")
        || u.spendControlReached === true
        || full(u.weekly) || full(u.secondary)
    return u
}

// An extra quota (e.g. GPT-Codex-Spark) for the "By model" rows
function extraOf(name, windows) {
    var slots = assignSlots(windows)
    if (!slots.main) return null
    return { name: name || "?", percent: slots.main.percent, windowMin: slots.main.minutes }
}

// ── Live source: codex app-server ──────────────────────────────

function liveWindows(snapshot, nowMs) {
    var out = []
    if (!snapshot) return out
    var keys = ["primary", "secondary"]
    for (var i = 0; i < keys.length; i++) {
        var w = snapshot[keys[i]]
        if (w && typeof w === "object") {
            out.push(makeWindow(w.usedPercent, w.windowDurationMins,
                w.resetsAt ? num(w.resetsAt) * 1000 : 0, nowMs))
        }
    }
    return out
}

function parseLiveResult(result, nowMs) {
    var u = emptyUsage("live")
    var rl = (result && result.rateLimits) || {}
    var slots = assignSlots(liveWindows(rl, nowMs))
    u.weekly = slots.main
    u.secondary = slots.second
    u.planType = rl.planType || ""
    u.plan = planName(u.planType)
    if (rl.credits && typeof rl.credits === "object") {
        u.credits = {
            hasCredits: rl.credits.hasCredits === true,
            unlimited: rl.credits.unlimited === true,
            balance: rl.credits.balance === null || rl.credits.balance === undefined ? "" : String(rl.credits.balance)
        }
    }
    u.spendControlReached = rl.spendControlReached === undefined ? null : rl.spendControlReached
    u.rateLimitReachedType = rl.rateLimitReachedType || null
    u.ordinaryUsageAllowed = result && typeof result.ordinaryUsageAllowed === "boolean" ? result.ordinaryUsageAllowed : null
    var rc = result && result.rateLimitResetCredits
    if (rc && typeof rc === "object") {
        var n = num(rc.availableCount)
        u.resetCreditsAvailable = isNaN(n) || n < 0 ? 0 : Math.floor(n)
    }
    var byId = (result && result.rateLimitsByLimitId) || {}
    var mainId = rl.limitId || "codex"
    for (var id in byId) {
        if (id === mainId || !byId.hasOwnProperty(id)) continue
        var snap = byId[id] || {}
        var ex = extraOf(snap.limitName || snap.limitId || id, liveWindows(snap, nowMs))
        if (ex) u.extras.push(ex)
    }
    return finishLimitFlags(u)
}

// usage_report.sh output -> { nocli, busy, version, errors, account, result, stderr, status }
function parseRunnerOutput(stdout) {
    var run = {
        nocli: false, busy: false, version: "", errors: [],
        account: null, result: null, stderr: "", status: null
    }
    var lines = String(stdout || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
        var line = lines[i].replace(/\r$/, "")
        var sp = line.indexOf(" ")
        var tag = sp < 0 ? line : line.substring(0, sp)
        var rest = sp < 0 ? "" : line.substring(sp + 1)
        switch (tag) {
        case "NOCLI": run.nocli = true; break
        case "BUSY": run.busy = true; break
        case "VERSION": run.version = rest.trim(); break
        case "ERROR": run.errors.push(rest.trim()); break
        case "STDERR": run.stderr = rest; break
        case "ACCOUNT":
            try { run.account = JSON.parse(rest) } catch (e) { run.errors.push("parse account") }
            break
        case "RESULT":
            try { run.result = JSON.parse(rest) } catch (e2) { run.errors.push("parse result") }
            break
        case "STATUS":
            var f = rest.trim().split(/\s+/)
            run.status = { rc: num(f[0]), cached: f[1] === "1", age: isNaN(num(f[2])) ? 0 : num(f[2]) }
            break
        }
    }
    return run
}

// The account from account/read: { type, email, plan } or null when signed out
function accountOf(run) {
    var res = run && run.account && run.account.result
    if (!res || !res.account) return null
    var a = res.account
    return {
        type: a.type || "",
        email: a.type === "chatgpt" && a.email ? String(a.email) : "",
        plan: a.type === "chatgpt" ? planName(a.planType) : ""
    }
}

// What one runner run means for the widget:
//   { state: ok|nocli|signedout|error|busy, reason, usage, account, version }
function interpretRun(run, nowMs) {
    var r = { state: "error", reason: "", usage: null, account: accountOf(run), version: run.version || "" }
    if (run.nocli) { r.state = "nocli"; return r }
    var res = run.result
    if (res && res.result && typeof res.result === "object") {
        var u = parseLiveResult(res.result, nowMs)
        if (!u.weekly) {
            // An answer without any window is no data this time
            r.state = "error"
            r.reason = "nowindows"
            return r
        }
        r.state = "ok"
        r.usage = u
        if (r.account && r.account.plan && !r.usage.plan) r.usage.plan = r.account.plan
        return r
    }
    // Signed out: the -32600 "authentication required" answer, or account/read
    // without an account that requires a sign-in. Other errors are temporary.
    var acc = run.account && run.account.result
    var accountMissing = !!(acc && acc.account === null && acc.requiresOpenaiAuth === true)
    if (res && res.error) {
        var msg = String(res.error.message || "")
        var authRequired = Number(res.error.code) === -32600 && /authentication required/i.test(msg)
        if (authRequired || accountMissing) {
            r.state = "signedout"
            r.reason = r.account && r.account.type === "apiKey" ? "apikey" : "signedout"
        } else {
            r.state = "error"
            r.reason = "rpc " + (res.error.code !== undefined ? res.error.code : "?")
        }
        return r
    }
    if (run.busy) { r.state = "busy"; r.reason = "busy"; return r }
    var first = run.errors.length > 0 ? run.errors[0] : "noresult"
    if (first === "nohome" || first === "signedout") {
        r.state = "signedout"
        r.reason = first
        return r
    }
    r.state = "error"
    r.reason = first
    return r
}

// ── Fallback source: session logs ──────────────────────────────

function logWindows(rl, entryMs, nowMs) {
    var out = []
    if (!rl) return out
    var keys = ["primary", "secondary"]
    for (var i = 0; i < keys.length; i++) {
        var w = rl[keys[i]]
        if (!w || typeof w !== "object") continue
        var resetMs = 0
        if (w.resets_at) resetMs = num(w.resets_at) * 1000
        else if (w.resets_in_seconds !== undefined && entryMs > 0) resetMs = entryMs + num(w.resets_in_seconds) * 1000
        out.push(makeWindow(w.used_percent, w.window_minutes, resetMs, nowMs))
    }
    return out
}

// fetch_usage.sh output (one JSON line per limit, the account limit first)
// -> usage in the common shape with tokens, or null for NODATA / junk
function parseSessionLogs(stdout, nowMs) {
    var text = String(stdout || "").trim()
    if (text === "" || text === "NODATA") return null
    var lines = text.split("\n").filter(function(l) { return l.trim().length > 2 })
    var entry
    try { entry = JSON.parse(lines[0]) } catch (e) { return null }
    var payload = entry.payload || entry
    var rl = payload.rate_limits || {}
    var entryMs = entry.timestamp ? Date.parse(entry.timestamp) : NaN
    if (isNaN(entryMs)) entryMs = 0

    var u = emptyUsage("logs")
    var slots = assignSlots(logWindows(rl, entryMs, nowMs))
    u.weekly = slots.main
    u.secondary = slots.second
    u.planType = rl.plan_type || ""
    u.plan = planName(u.planType)
    if (rl.credits && typeof rl.credits === "object") {
        u.credits = {
            hasCredits: rl.credits.has_credits === true,
            unlimited: rl.credits.unlimited === true,
            balance: rl.credits.balance === null || rl.credits.balance === undefined ? "" : String(rl.credits.balance)
        }
    }
    u.spendControlReached = rl.spend_control_reached === undefined ? null : rl.spend_control_reached
    u.rateLimitReachedType = rl.rate_limit_reached_type || null
    u.snapshotMs = entryMs

    for (var i = 1; i < lines.length; i++) {
        try {
            var x = JSON.parse(lines[i])
            var xrl = (x.payload || x).rate_limits || {}
            var ex = extraOf(xrl.limit_name || xrl.limit_id, logWindows(xrl, entryMs, nowMs))
            if (ex) u.extras.push(ex)
        } catch (e2) { }
    }

    var info = payload.info || {}
    var total = info.total_token_usage || {}
    var last = info.last_token_usage || {}
    u.tokens = {
        totalInput: total.input_tokens || 0,
        totalOutput: total.output_tokens || 0,
        totalCached: total.cached_input_tokens || 0,
        totalReasoning: total.reasoning_output_tokens || 0,
        lastInput: last.input_tokens || 0,
        lastOutput: last.output_tokens || 0,
        lastReasoning: last.reasoning_output_tokens || 0
    }
    return finishLimitFlags(u)
}

// ── Cache of 1.4.0 and later ───────────────────────────────────

// The saved main/second windows, re-sorted by length: 1.4.0 saved a Plus
// plan's 5-hour window as "weekly".
function slotsFromCache(cache, nowMs) {
    var list = []
    if (cache.weeklyWindowMinutes || cache.weekly !== undefined)
        list.push(makeWindow(cache.weekly || 0, cache.weeklyWindowMinutes || WEEKLY_MINUTES, cache.weeklyResetTs || 0, nowMs))
    if (cache.hasSecondary)
        list.push(makeWindow(cache.secondary || 0, cache.secondaryWindowMinutes || 0, cache.secondaryResetTs || 0, nowMs))
    return assignSlots(list)
}

// ── Choosing what to show ──────────────────────────────────────

// The live source is gone for good (not a hiccup): no Codex, not signed in,
// or no safe place to run it.
function liveUnavailableForGood(r) {
    if (!r) return false
    if (r.state === "nocli" || r.state === "signedout") return true
    return r.state === "error" && (r.reason === "noruntime" || r.reason.indexOf("state") === 0)
}

// What to show after one refresh, from the live run r (interpretRun) and the
// session logs (parseSessionLogs or null):
//   { action: "apply", usage }  show this usage
//   { action: "keep" }          keep the shown values, mark them stale
//   { action: "error" }         nothing to show
// A temporary live failure keeps the last live values; the logs are used
// only when the live source is gone for good or their snapshot is newer
// than the last live answer (lastLiveMs, 0 when there was none).
function chooseUsage(r, logs, lastLiveMs, hasData) {
    if (r && r.state === "ok" && r.usage) return { action: "apply", usage: r.usage }
    var forGood = liveUnavailableForGood(r)
    var logsNewer = logs !== null && logs !== undefined && logs.snapshotMs > (lastLiveMs || 0)
    if (logs && (forGood || logsNewer || !(lastLiveMs > 0))) return { action: "apply", usage: logs }
    if (!forGood && hasData) return { action: "keep", usage: null }
    return { action: "error", usage: null }
}

// Trend samples from the cache. Before windows were placed by length (cache
// without layout 2), a cache whose main window was not the weekly one
// recorded the 5-hour values as "weekly": those samples are dropped once.
var CACHE_LAYOUT = 2
function cachedSamples(cache) {
    var s = (cache && cache.samples) || []
    if (cache && (cache.layout >= CACHE_LAYOUT || cache.weeklyWindowMinutes === WEEKLY_MINUTES)) return s
    return []
}

// ── Process check ──────────────────────────────────────────────

// Counts the Codex processes in `ps -eo pid=,ppid=,args= | grep -i codex`
// output that mean the user is using Codex: the interactive CLI or
// `codex exec`. A process counts when it is codex itself (its program is
// named codex..., or node/bun runs a codex script), not merely a command
// line that mentions "codex". Never counted:
// - any `codex app-server`: Codex's own background daemon (`app-server
//   daemon ...`, `--managed-daemon`), servers for IDEs and remote clients
//   (`--listen ...`), and the widget's own; they run whether or not the
//   user is working, and counting them made the hide modes flicker;
// - everything started by the widget's own scripts (usage_report.sh,
//   fetch_usage.sh), found through the parent chain;
// - `codex --version` (the widget's version check).
function countUserCodexProcesses(text) {
    var procs = {}
    var order = []
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
        var m = lines[i].match(/^\s*(\d+)\s+(\d+)\s+(.*)$/)
        if (!m) continue
        procs[m[1]] = { ppid: m[2], args: m[3] }
        order.push(m[1])
    }
    function base(path) { return String(path || "").replace(/^.*\//, "") }
    function isCodex(args) {
        var argv = args.split(/\s+/)
        if (/^codex/i.test(base(argv[0]))) return true
        return /^(node|nodejs|bun)$/.test(base(argv[0])) && /^codex(\.js)?$/i.test(base(argv[1]))
    }
    function appServer(args) { return /\sapp-server(\s|$)/.test(args) }
    function widgetScript(args) { return /(usage_report|fetch_usage)\.sh/.test(args) }
    function ownChain(pid) {
        for (var depth = 0; depth < 64 && procs[pid]; depth++) {
            if (widgetScript(procs[pid].args)) return true
            pid = procs[pid].ppid
        }
        return false
    }
    var count = 0
    for (var j = 0; j < order.length; j++) {
        var args = procs[order[j]].args
        if (!isCodex(args) || appServer(args) || ownChain(order[j])) continue
        if (/\s--version\b/.test(args)) continue
        count++
    }
    return count
}
