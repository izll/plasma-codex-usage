// Tests contents/ui/usageparse.js.
// Run: QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qml tests/parse_test.qml
// Exit status 0 when every check passes.

import QtQuick
import "../contents/ui/usageparse.js" as P

Item {
    id: t
    property int passed: 0
    property int failed: 0

    // 2026-12-15T12:00:00Z
    readonly property double now: 1797336000000
    readonly property double future5h: 1797350000   // seconds, after now
    readonly property double futureWeek: 1797860072
    readonly property double past: 1797291478       // seconds, before now

    function eq(name, actual, expected) {
        var a = JSON.stringify(actual), e = JSON.stringify(expected)
        if (a === e) {
            passed++
        } else {
            failed++
            console.log("FAIL " + name + ": got " + a + ", expected " + e)
        }
    }

    function win(pct, mins, resetS) {
        return { usedPercent: pct, windowDurationMins: mins, resetsAt: resetS === undefined ? null : resetS }
    }
    function snapshot(primary, secondary, extra) {
        var s = { limitId: "codex", limitName: null, normalModelSlug: null, primary: primary, secondary: secondary,
                  credits: { hasCredits: false, unlimited: false, balance: "0" }, individualLimit: null,
                  spendControlReached: false, planType: "plus", rateLimitReachedType: null }
        for (var k in (extra || {})) s[k] = extra[k]
        return s
    }
    function liveResult(snap, more) {
        var r = { ordinaryUsageAllowed: true, rateLimits: snap, rateLimitsByLimitId: { codex: snap },
                  rateLimitResetCredits: { availableCount: 1, credits: null }, accountId: "acct", rateLimitUpsell: null }
        for (var k in (more || {})) r[k] = more[k]
        return r
    }
    function runnerOut(parts) { return parts.join("\n") + "\n" }
    function account(email, plan) {
        return 'ACCOUNT {"id":2,"result":{"account":{"type":"chatgpt","email":"' + email + '","planType":"' + plan + '"},"userId":"u","requiresOpenaiAuth":true}}'
    }
    function resultLine(result) { return "RESULT " + JSON.stringify({ id: 3, result: result }) }
    function run(parts) { return P.interpretRun(P.parseRunnerOutput(runnerOut(parts)), t.now) }
    function slot(w) { return w ? [w.kind, w.minutes, w.percent, w.resetMs, w.expired] : null }

    function testHelpers() {
        eq("kind weekly", P.windowKind(10080), "weekly")
        eq("kind session", P.windowKind(300), "session")
        eq("kind other", P.windowKind(1440), "other")
        eq("label 7d", P.windowLabel(10080), "7d")
        eq("label 5h", P.windowLabel(300), "5h")
        eq("label 90m", P.windowLabel(90), "90m")
        eq("label 30d", P.windowLabel(43200), "30d")
        eq("label none", P.windowLabel(0), "")
        eq("plan plus", P.planName("plus"), "Plus")
        eq("plan prolite", P.planName("prolite"), "Pro Lite")
        eq("plan unknown kind", P.planName("self_serve_business_prolite"), "Self Serve Business Prolite")
        eq("plan unknown", P.planName("unknown"), "")
        eq("plan null", P.planName(null), "")
    }

    function testLiveShape() {
        // The real answer of codex 0.177.4 on a Plus plan
        var r = run(["VERSION 0.177.4", account("user@example.invalid", "plus"),
                     resultLine(liveResult(snapshot(win(0, 300, future5h), win(31, 10080, futureWeek)))), "STATUS 0 0 0"])
        eq("live state", r.state, "ok")
        eq("live version", r.version, "0.177.4")
        eq("live reordered keys", P.parseRunnerOutput('RESULT { "result": {"rateLimits": null}, "jsonrpc": "2.0", "id": 3 }\n').result.result.rateLimits, null)
        eq("live main is weekly", slot(r.usage.weekly), ["weekly", 10080, 31, futureWeek * 1000, false])
        eq("live second is 5h", slot(r.usage.secondary), ["session", 300, 0, future5h * 1000, false])
        eq("live plan", r.usage.plan, "Plus")
        eq("live account", r.account, { type: "chatgpt", email: "user@example.invalid", plan: "Plus" })
        eq("live credits", r.usage.credits, { hasCredits: false, unlimited: false, balance: "0" })
        eq("live resets", r.usage.resetCreditsAvailable, 1)
        eq("live spend", r.usage.spendControlReached, false)
        eq("live reached", r.usage.rateLimitReachedType, null)
        eq("live not limited", r.usage.limitReached, false)
        eq("live no extras", r.usage.extras, [])
        eq("live source", r.usage.source, "live")
    }

    function testSwappedAndMissing() {
        var r = run([resultLine(liveResult(snapshot(win(40, 10080, futureWeek), win(7, 300, future5h))))])
        eq("swapped main", slot(r.usage.weekly), ["weekly", 10080, 40, futureWeek * 1000, false])
        eq("swapped second", slot(r.usage.secondary), ["session", 300, 7, future5h * 1000, false])

        r = run([resultLine(liveResult(snapshot(win(12, 300, future5h), null)))])
        eq("no secondary main", slot(r.usage.weekly), ["session", 300, 12, future5h * 1000, false])
        eq("no secondary second", r.usage.secondary, null)

        r = run([resultLine(liveResult(snapshot(null, win(55, 10080, futureWeek))))])
        eq("weekly only in secondary", slot(r.usage.weekly), ["weekly", 10080, 55, futureWeek * 1000, false])
        eq("weekly only no second", r.usage.secondary, null)

        r = run([resultLine(liveResult(snapshot(null, null)))])
        eq("no windows is no data", [r.state, r.reason, r.usage], ["error", "nowindows", null])
        r = run([resultLine({ ordinaryUsageAllowed: true, rateLimits: null })])
        eq("null rateLimits is no data", [r.state, r.reason], ["error", "nowindows"])
    }

    function testPastReset() {
        var r = run([resultLine(liveResult(snapshot(win(99, 300, past), win(31, 10080, futureWeek))))])
        eq("past reset second", slot(r.usage.secondary), ["session", 300, 0, 0, true])
        eq("past reset raw kept", r.usage.secondary.rawPercent, 99)
        eq("past reset main untouched", r.usage.weekly.percent, 31)
        r = run([resultLine(liveResult(snapshot(win(80, 300, future5h), win(97, 10080, past))))])
        eq("past weekly", slot(r.usage.weekly), ["weekly", 10080, 0, 0, true])
        r = run([resultLine(liveResult(snapshot(win(80, 300, null), null)))])
        eq("no reset time", slot(r.usage.weekly), ["session", 300, 80, 0, false])
    }

    function testUnknownDurations() {
        var r = run([resultLine(liveResult(snapshot(win(5, 1440, future5h), win(60, 43200, futureWeek))))])
        eq("unknown main longest", slot(r.usage.weekly), ["other", 43200, 60, futureWeek * 1000, false])
        eq("unknown second", slot(r.usage.secondary), ["other", 1440, 5, future5h * 1000, false])
        r = run([resultLine(liveResult(snapshot(win(5, 300, future5h), win(60, 43200, futureWeek))))])
        eq("monthly + 5h main", r.usage.weekly.minutes, 43200)
        eq("monthly + 5h second", r.usage.secondary.kind, "session")
        r = run([resultLine(liveResult(snapshot(win(5, null, null), win(9, 10080, futureWeek))))])
        eq("null length second", slot(r.usage.secondary), ["other", 0, 5, 0, false])
    }

    function testFlagsAndExtras() {
        var spark = snapshot(win(3, 300, future5h), win(20, 10080, futureWeek), { limitId: "codex_bengalfox", limitName: "GPT-5.3-Codex-Spark" })
        var main = snapshot(win(0, 300, future5h), win(31, 10080, futureWeek))
        var res = liveResult(main, { rateLimitsByLimitId: { codex: main, codex_bengalfox: spark, empty: snapshot(null, null) } })
        var r = run([resultLine(res)])
        eq("extras", r.usage.extras, [{ name: "GPT-5.3-Codex-Spark", percent: 20, windowMin: 10080 }])

        r = run([resultLine(liveResult(snapshot(win(100, 300, future5h), win(31, 10080, futureWeek), { rateLimitReachedType: "rate_limit_reached" })))])
        eq("reached type", r.usage.rateLimitReachedType, "rate_limit_reached")
        eq("reached flag", r.usage.limitReached, true)
        r = run([resultLine(liveResult(snapshot(win(1, 300), null, { spendControlReached: true })))])
        eq("spend flag", r.usage.limitReached, true)
        r = run([resultLine(liveResult(snapshot(win(1, 300), null), { ordinaryUsageAllowed: false }))])
        eq("not allowed alone is no banner", r.usage.limitReached, false)
        r = run([resultLine(liveResult(snapshot(win(100, 300, future5h), win(40, 10080, futureWeek))))])
        eq("full window flag", r.usage.limitReached, true)
        r = run([resultLine(liveResult(snapshot(win(100, 300, past), win(40, 10080, futureWeek))))])
        eq("full but reset window no flag", r.usage.limitReached, false)
        r = run([resultLine(liveResult(snapshot(win(1, 300), null, { credits: { hasCredits: true, unlimited: false, balance: "12.5" } }), { rateLimitResetCredits: null }))])
        eq("credits balance", r.usage.credits, { hasCredits: true, unlimited: false, balance: "12.5" })
        eq("no reset credits", r.usage.resetCreditsAvailable, 0)
        r = run([resultLine(liveResult(snapshot(win(1, 300), null, { planType: null })))])
        eq("plan from account", P.interpretRun(P.parseRunnerOutput(runnerOut([account("a@b.invalid", "pro"),
            resultLine(liveResult(snapshot(win(1, 300), null, { planType: null })))])), t.now).usage.plan, "Pro")
    }

    function testSignedOutAndErrors() {
        // What codex 0.177.4 answers with an empty CODEX_HOME
        var r = run(["VERSION 0.177.4",
                     'ACCOUNT {"id":2,"result":{"account":null,"userId":null,"requiresOpenaiAuth":true,"workspaceRouting":null}}',
                     'RESULT {"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":3}',
                     "ERROR signedout", "STATUS 0 0 0"])
        eq("signedout state", r.state, "signedout")
        eq("signedout reason", r.reason, "signedout")
        eq("signedout account", r.account, null)
        eq("signedout usage", r.usage, null)

        r = run(['ACCOUNT {"id":2,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}',
                 'RESULT {"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":3}'])
        eq("apikey state", r.state, "signedout")
        eq("apikey reason", r.reason, "apikey")

        r = run([account("a@b.invalid", "plus"), 'RESULT {"error":{"code":-32603,"message":"auth token refresh failed: network unreachable"},"id":3}', "ERROR rpc -32603"])
        eq("auth mention is temporary", [r.state, r.reason], ["error", "rpc -32603"])
        r = run(['ACCOUNT {"id":2,"result":{"account":null,"requiresOpenaiAuth":false}}', 'RESULT {"error":{"code":-32603,"message":"x"},"id":3}'])
        eq("account null without auth requirement", r.state, "error")
        r = run(['ACCOUNT {"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}', 'RESULT {"error":{"code":-32603,"message":"x"},"id":3}'])
        eq("account null requiring auth", r.state, "signedout")
        r = run([account("a@b.invalid", "plus"), 'RESULT {"error":{"code":-32603,"message":"backend unavailable"},"id":3}', "ERROR rpc -32603"])
        eq("rpc state", r.state, "error")
        eq("rpc reason", r.reason, "rpc -32603")
        eq("rpc keeps account", r.account.email, "a@b.invalid")

        r = run(["ERROR timeout", "STATUS 124 0 0"])
        eq("timeout", [r.state, r.reason], ["error", "timeout"])
        r = run(["ERROR noresponse 2", "STDERR error: unrecognized subcommand", "STATUS 2 0 0"])
        eq("noresponse", [r.state, r.reason], ["error", "noresponse 2"])
        eq("stderr kept", P.parseRunnerOutput(runnerOut(["STDERR x y"])).stderr, "x y")
        r = run(["NOCLI"])
        eq("nocli", r.state, "nocli")
        r = run(["BUSY"])
        eq("busy", r.state, "busy")
        r = run(["ERROR nohome"])
        eq("nohome", [r.state, r.reason], ["signedout", "nohome"])
        r = run(["ERROR noruntime"])
        eq("noruntime", [r.state, r.reason], ["error", "noruntime"])
        r = run(["RESULT {broken"])
        eq("broken json", [r.state, r.reason], ["error", "parse result"])
        r = run([""])
        eq("empty output", r.state, "error")
        var st = P.parseRunnerOutput("STATUS 0 1 42\n").status
        eq("status", [st.rc, st.cached, st.age], [0, true, 42])
    }

    function logLine(rl, info, ts) {
        return JSON.stringify({ timestamp: ts || "2026-12-14T20:06:07.440Z", type: "event_msg",
                                payload: { type: "token_count", info: info || null, rate_limits: rl } })
    }

    function testSessionLogs() {
        // The log line that made 1.4.0 show 99% "weekly" after the reset
        var rl = { limit_id: "codex", limit_name: null,
                   primary: { used_percent: 99.0, window_minutes: 300, resets_at: past },
                   secondary: { used_percent: 31.0, window_minutes: 10080, resets_at: futureWeek },
                   credits: { has_credits: false, unlimited: false, balance: "0" }, individual_limit: null,
                   spend_control_reached: null, plan_type: "plus", rate_limit_reached_type: null }
        var info = { total_token_usage: { input_tokens: 1000, output_tokens: 200, cached_input_tokens: 500, reasoning_output_tokens: 50 },
                     last_token_usage: { input_tokens: 10, output_tokens: 2, reasoning_output_tokens: 1 } }
        var premium = { limit_id: "premium", limit_name: null, primary: null, secondary: null, plan_type: "plus" }
        var spark = { limit_id: "codex_bengalfox", limit_name: "GPT-5.3-Codex-Spark",
                      primary: { used_percent: 4, window_minutes: 300, resets_at: future5h },
                      secondary: { used_percent: 22, window_minutes: 10080, resets_at: futureWeek } }
        var u = P.parseSessionLogs([logLine(rl, info), logLine(premium), logLine(spark)].join("\n"), t.now)
        eq("logs main weekly", slot(u.weekly), ["weekly", 10080, 31, futureWeek * 1000, false])
        eq("logs 5h expired", slot(u.secondary), ["session", 300, 0, 0, true])
        eq("logs plan", u.plan, "Plus")
        eq("logs source", u.source, "logs")
        eq("logs tokens", u.tokens, { totalInput: 1000, totalOutput: 200, totalCached: 500, totalReasoning: 50,
                                      lastInput: 10, lastOutput: 2, lastReasoning: 1 })
        eq("logs snapshot", u.snapshotMs, Date.parse("2026-12-14T20:06:07.440Z"))
        eq("logs extras skip empty", u.extras, [{ name: "GPT-5.3-Codex-Spark", percent: 22, windowMin: 10080 }])
        eq("logs credits", u.credits, { hasCredits: false, unlimited: false, balance: "0" })
        eq("logs spend null", u.spendControlReached, null)

        // Older logs: resets_in_seconds relative to the entry
        var old = { primary: { used_percent: 50, window_minutes: 10080, resets_in_seconds: 3600 } }
        u = P.parseSessionLogs(logLine(old, null, "2026-12-15T11:30:00Z"), t.now)
        eq("legacy reset", u.weekly.resetMs, Date.parse("2026-12-15T12:30:00Z"))
        eq("legacy pct", u.weekly.percent, 50)
        u = P.parseSessionLogs(logLine(old, null, "2026-12-15T09:00:00Z"), t.now)
        eq("legacy expired", [u.weekly.percent, u.weekly.expired], [0, true])

        eq("nodata", P.parseSessionLogs("NODATA\n", t.now), null)
        eq("empty", P.parseSessionLogs("", t.now), null)
        eq("junk", P.parseSessionLogs("{oops", t.now), null)
    }

    function testCache() {
        // 1.4.0 saved a Plus plan's 5-hour window as the weekly one
        var s = P.slotsFromCache({ weekly: 99, weeklyWindowMinutes: 300, weeklyResetTs: future5h * 1000,
                                   hasSecondary: true, secondary: 31, secondaryWindowMinutes: 10080,
                                   secondaryResetTs: futureWeek * 1000 }, t.now)
        eq("cache main", slot(s.main), ["weekly", 10080, 31, futureWeek * 1000, false])
        eq("cache second", slot(s.second), ["session", 300, 99, future5h * 1000, false])
        s = P.slotsFromCache({ weekly: 40, weeklyWindowMinutes: 10080, weeklyResetTs: past * 1000, hasSecondary: false }, t.now)
        eq("cache expired", slot(s.main), ["weekly", 10080, 0, 0, true])
        eq("cache no second", s.second, null)
    }

    function testProcessCheck() {
        var ps = [
            "  200   100 /bin/sh -c ps -eo pid=,ppid=,args= 2>/dev/null | grep -i codex",
            "  201   200 grep -i codex",
            "  300   100 sh '/home/u/.local/share/plasma/plasmoids/com.github.izll.codexusage/contents/scripts/usage_report.sh' poll",
            "  301   300 sh '/home/u/.local/share/plasma/plasmoids/com.github.izll.codexusage/contents/scripts/usage_report.sh' poll",
            "  302   301 timeout -k 2 20 /home/u/.nvm/versions/node/v22/bin/codex app-server --listen stdio://",
            "  303   302 node /home/u/.nvm/versions/node/v22/bin/codex app-server --listen stdio://",
            "  304   303 /home/u/.nvm/versions/node/v22/lib/node_modules/@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin/codex app-server --listen stdio://",
            "  305   300 grep -E ... /run/user/1000/codex-usage-widget/.raw.x",
            "  306   300 bash -lc command -v codex",
            "  400   100 codex --version"
        ]
        eq("own processes only", P.countUserCodexProcesses(ps.join("\n")), 0)
        var daemon = [
            " 1835097    2450 /home/u/.codex/packages/app-server-daemon/releases/0.177.4-x86_64-unknown-linux-musl/bin/codex app-server daemon pid-update-loop",
            " 1868924 1835097 /home/u/.codex/packages/app-server-daemon/releases/0.177.4-x86_64-unknown-linux-musl/bin/codex app-server --listen unix:// --managed-daemon"
        ]
        eq("daemon never counts", P.countUserCodexProcesses(daemon.join("\n")), 0)
        eq("daemon with own run", P.countUserCodexProcesses(daemon.concat(ps).join("\n")), 0)
        var user = ps.concat(daemon, ["  500   499 node /home/u/.nvm/versions/node/v22/bin/codex",
                                      "  501   500 /home/u/.nvm/.../codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin/codex"])
        eq("interactive codex counts", P.countUserCodexProcesses(user.join("\n")), 2)
        eq("codex exec counts", P.countUserCodexProcesses("  510 1 /usr/local/bin/codex exec fix the tests"), 1)
        var orphan = ["  600     1 /home/u/.nvm/.../bin/codex app-server --listen stdio://"]
        eq("orphan app-server", P.countUserCodexProcesses(orphan.join("\n")), 0)
        var ide = ["  700   650 /home/u/.vscode/extensions/openai.chatgpt/bin/linux-x86_64/codex app-server --analytics-default-enabled",
                   "  701   650 /home/u/bin/codex app-server --listen ws://127.0.0.1:4500"]
        eq("IDE and remote app-servers", P.countUserCodexProcesses(ide.join("\n")), 0)
        eq("empty", P.countUserCodexProcesses(""), 0)
        var mentions = ["  800   799 node -e const C=process.env.CODEX_HOME",
                        "  801   799 kate /home/u/notes/codex-ideas.txt",
                        "  802   799 /usr/bin/python3 /home/u/bin/codex-stats.py"]
        eq("mentions do not count", P.countUserCodexProcesses(mentions.join("\n")), 0)
        eq("codex.js via node", P.countUserCodexProcesses("  900 1 node /x/lib/node_modules/@openai/codex/bin/codex.js resume"), 1)
    }

    function testChooseUsage() {
        var live = run([resultLine(liveResult(snapshot(win(10, 300, future5h), win(40, 10080, futureWeek))))])
        var logs = P.parseSessionLogs(logLine({ primary: { used_percent: 96, window_minutes: 10080, resets_at: futureWeek } },
                                              null, "2026-12-15T10:00:00Z"), t.now)
        var logsMs = Date.parse("2026-12-15T10:00:00Z")
        var timeout = run(["ERROR timeout"])
        var busy = run(["BUSY"])
        var rpc = run(['RESULT {"error":{"code":-32603,"message":"backend unavailable"},"id":3}', "ERROR rpc -32603"])
        var empty = run([resultLine(liveResult(snapshot(null, null)))])
        var signedout = run(['ACCOUNT {"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}',
                             'RESULT {"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":3}'])

        var c = P.chooseUsage(live, logs, 0, false)
        eq("live wins", [c.action, c.usage.source], ["apply", "live"])
        // A hiccup after a newer live answer keeps the live values
        c = P.chooseUsage(timeout, logs, logsMs + 60000, true)
        eq("timeout keeps live", c.action, "keep")
        eq("busy keeps live", P.chooseUsage(busy, logs, logsMs + 60000, true).action, "keep")
        eq("rpc keeps live", P.chooseUsage(rpc, logs, logsMs + 60000, true).action, "keep")
        eq("no windows keeps live", P.chooseUsage(empty, logs, logsMs + 60000, true).action, "keep")
        eq("hiccup, no logs, keeps", P.chooseUsage(timeout, null, logsMs + 60000, true).action, "keep")
        // ...unless the logs are newer than the last live answer
        c = P.chooseUsage(timeout, logs, logsMs - 60000, true)
        eq("newer logs win", [c.action, c.usage.source], ["apply", "logs"])
        // Gone for good: the logs, however old
        c = P.chooseUsage(signedout, logs, logsMs + 60000, true)
        eq("signed out uses logs", [c.action, c.usage.source], ["apply", "logs"])
        eq("nocli uses logs", P.chooseUsage(run(["NOCLI"]), logs, logsMs + 60000, true).action, "apply")
        eq("noruntime uses logs", P.chooseUsage(run(["ERROR noruntime"]), logs, logsMs + 60000, true).action, "apply")
        eq("signed out, no logs", P.chooseUsage(signedout, null, logsMs, true).action, "error")
        // Never had a live answer (an old codex): the logs
        eq("never live uses logs", P.chooseUsage(run(["ERROR noresponse 2"]), logs, 0, false).action, "apply")
        eq("nothing at all", P.chooseUsage(timeout, null, 0, false).action, "error")
        eq("for good", [P.liveUnavailableForGood(signedout), P.liveUnavailableForGood(timeout),
                        P.liveUnavailableForGood(run(["ERROR state x is not mode 700"]))], [true, false, true])
    }

    function testCachedSamples() {
        var samples = [{ t: 1, weekly: 99 }]
        eq("old plus cache drops samples", P.cachedSamples({ weeklyWindowMinutes: 300, samples: samples }), [])
        eq("old cache without window drops", P.cachedSamples({ samples: samples }), [])
        eq("old weekly cache keeps", P.cachedSamples({ weeklyWindowMinutes: 10080, samples: samples }), samples)
        eq("new cache keeps", P.cachedSamples({ layout: 2, weeklyWindowMinutes: 300, samples: samples }), samples)
        eq("no cache", P.cachedSamples(null), [])
    }

    Component.onCompleted: {
        testHelpers()
        testLiveShape()
        testSwappedAndMissing()
        testPastReset()
        testUnknownDurations()
        testFlagsAndExtras()
        testSignedOutAndErrors()
        testSessionLogs()
        testCache()
        testProcessCheck()
        testChooseUsage()
        testCachedSamples()
        console.log("parse_test: " + passed + " passed, " + failed + " failed")
        Qt.exit(failed === 0 ? 0 : 1)
    }
}
