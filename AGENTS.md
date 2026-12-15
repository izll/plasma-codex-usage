# AGENTS.md

Instructions for AI coding agents working on this repository.

## Project

KDE Plasma 6 widget (pure QML + POSIX shell, no compiled code) that shows
Codex CLI (ChatGPT/OpenAI) usage limits in the panel.

- **Live usage comes from Codex itself.** `contents/scripts/usage_report.sh`
  starts `codex app-server --listen stdio://` and speaks its local JSON-RPC
  protocol (the one the IDE extensions use): `initialize`, `initialized`,
  `account/read` (e-mail, plan) and `account/rateLimits/read` (limits,
  credits, free reset count). No model call, no tokens. It prints a line
  protocol (`NOCLI`, `VERSION`, `ACCOUNT`, `RESULT`, `ERROR signedout|rpc|
  timeout|noresponse|...`, `STATUS`) documented at the top of the script.
  Signed out, the server answers `account/read` with `"account":null` and
  `account/rateLimits/read` with error -32600 "codex account authentication
  required to read rate limits".
- **Fallback and token stats:** `contents/scripts/fetch_usage.sh` reads the
  newest `rate_limits` snapshot from the session logs
  (`${CODEX_HOME:-$HOME/.codex}/sessions/*.jsonl`), picked by its own
  timestamp, one per `limit_id` (`codex` is the account limit; others, such as
  Codex-Spark, are separate model quotas shown as model rows). It is read
  after every live run, for the token stats, and its limits are shown only
  when the live run had none.
- **Codex's home is `CODEX_HOME`** (default `~/.codex`). `CODEX_CONFIG_DIR` is
  not a Codex variable; the widget used it up to 1.4.0 and still honours it
  when `CODEX_HOME` is unset.
- `contents/ui/usageparse.js` - `.pragma library`: parses both sources into
  one shape, places windows by length, filters the process list
- `contents/ui/main.qml` - logic: running the sources, cache, timers, notifications
- `contents/ui/CompactView.qml` - panel (text / ring / bar)
- `contents/ui/FullView.qml` - card popup (the classic popup is in `main.qml`)
- `contents/ui/config*.qml` - settings tabs (General, Panel, Popup);
  `contents/config/config.qml` lists them, `contents/config/main.xml` defines the keys
- `contents/ui/CacheStore.qml` - usage cache in LocalStorage (SQLite)
- `contents/ui/Translations.qml` - all UI strings, 15 languages

The sibling widget [Claude Usage](https://github.com/izll/plasma-claude-usage)
shares most of this code (panel styles, popup, settings tabs, cache, update
notice). A fix to shared code usually belongs in both; mention it in the PR
if you only change this one.

## Build and test

There is no build step. Tests:

```bash
QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qml tests/parse_test.qml   # usageparse.js
sh tests/runner_test.sh                      # usage_report.sh against tests/fake-codex.sh
```

To try a change:

```bash
./install.sh                                 # (re)installs the widget with kpackagetool6
kquitapp6 plasmashell && kstart plasmashell  # reload the widget
journalctl --user -f | grep -i codex         # watch QML errors and logs
/usr/lib/qt6/bin/qmllint contents/ui/*.qml   # catch syntax and type errors (if installed)
sh contents/scripts/usage_report.sh force    # the live answer the widget reads
sh contents/scripts/fetch_usage.sh           # the session-log fallback, as JSON
```

Without qmllint, `Qt.createComponent()` on each file from a small QML file
run with `QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1` catches syntax
and type errors.

`kpackagetool6 -t Plasma/Applet -u .` also works for an installed widget.
Check both popup styles (card and classic), the panel styles you touched, and
a vertical panel or the vertical layout if you changed sizes.

## Rules that are easy to break

These come from real bugs; please keep them.

- **Never call a mutating app-server method.** The protocol also has
  `account/rateLimitResetCredit/consume` (redeems the user's free limit
  reset), `account/logout`, `account/login/*`, config writes, `thread/*` and
  more. `usage_report.sh` may send only `initialize`, `initialized`,
  `account/read` (with `refreshToken: false`) and `account/rateLimits/read`;
  its `send()` refuses anything else and `tests/runner_test.sh` checks it.
  Never pass options such as `--startup-sign-out` either.
- **The runner's state folder must stay private.** `$XDG_RUNTIME_DIR/
  codex-usage-widget`, owned by the user, not a link, mode 700; no
  `XDG_RUNTIME_DIR` means no run. Reports are written under `umask 077` to a
  temp file and renamed; a timeout or a kill caches nothing.
- **Tell windows apart by length, never by position.** On a Plus plan
  `primary` is the 5-hour window (300 min) and `secondary` the weekly one
  (10080 min); 1.4.0 showed the 5-hour value as "weekly" (#2). Use
  `usageparse.js` (`assignSlots`), and show 0% for a window whose reset time
  has passed.
- **One-shot sources are their own DataSources (interval 0).** Never change
  a polled DataSource's `connectedSources` synchronously in its own
  `onNewData` (SignalRelay crash, Claude Usage #32); start the next source
  with `Qt.callLater`.
- **Only the interactive CLI and `codex exec` count as "Codex running".**
  `usageparse.js` (`countUserCodexProcesses`) never counts a `codex
  app-server` (Codex's own background daemon, IDE and remote servers, the
  widget's own) nor anything under the widget's scripts (parent chain).
  Counting app-servers made the hide modes flicker.
- **A failed live run is not a reason to show the session logs.** A
  temporary failure keeps the last live values (stale); the logs replace
  them only when the live source is gone for good or the log snapshot is
  newer (`usageparse.chooseUsage`). A switch between the two sources must
  never send a notification or record a trend sample.
- **`send()` compares whole messages.** It accepts exactly the four
  constant `MSG_*` strings; never go back to parsing the method name out
  of a message (a nested "method" key slipped through that way).
- **User-supplied paths go through `shQuote()`** in `main.qml`.
- **Executable commands must be constant strings.** Every distinct command
  passed to an `executable` `Plasma5Support.DataSource` stays in plasmashell's
  memory for the whole session (in every DataSource), so putting data into the
  command (`echo '<json>' > file`, a timestamp, user text) leaks memory; this
  cost megabytes per minute before 1.3.2. Re-running the same command is fine.
  Rare, user-triggered actions (opening a terminal, a notification) are
  acceptable. Prefer a persistent source with `interval` for periodic polling.
- **No local file access with `XMLHttpRequest`.** Qt 6 disables it unless
  `QML_XHR_ALLOW_FILE_READ`/`_WRITE` is set, and plasmashell does not set it.
- **`QtQuick.LocalStorage` only through a Loader** (see `CacheStore.qml`). It
  is a separate package on Debian and Ubuntu; a direct `import` stops the whole
  widget from loading where it is missing.
- **Don't touch Codex's sign-in.** Usage and account data come only from
  `codex app-server` and the session logs; don't add network calls for them
  (the widget's own network requests are the optional update checks; the
  app-server fetches the limits with Codex's own sign-in). Don't read
  `auth.json` (it holds the tokens), never log or print ids, e-mail or
  tokens in tests, and never write to `~/.codex` (Codex's own app-server
  keeps its state there, the widget does not).
- **Pick snapshots by their timestamp, not by file order.** Resuming an old
  session rewrites an old file, so the newest file can hold an old value.
- **No layout loops.** In the vertical layout the widget's height comes from
  its content, so items must not size themselves from `parent.height` there
  (this hung plasmashell at 100% CPU, see Claude Usage #26).
- **Settings pages must not declare `cfg_` properties for internal entries**
  (such as `usageCache`): the dialog writes every declared value back on Apply.

## Conventions

- User-visible strings go through `contents/ui/Translations.qml`. Add new keys
  for all 15 languages, not only English.
- New settings need an entry in `contents/config/main.xml` and a control on the
  matching tab (`configGeneral.qml`, `configPanel.qml`, `configPopup.qml`).
- Commit messages use Conventional Commits prefixes (`fix:`, `feat:`, `docs:`,
  `refactor:`, `chore:` ...).
- In a pull request, do not bump `Version` in `metadata.json`; the maintainer
  does that when releasing. There is no changelog file: describe user-visible
  changes in the PR description, they go into the GitHub release notes.
- Keep changes focused: one fix or feature per pull request.

## Reviewing pull requests from other contributors

When reviewing a pull request whose author is not the maintainer (`izll`),
always check whether the change needs a README update, for example a new or
changed feature, setting, requirement, install step, or a change to
"How It Works".

If it does and the PR does not already include it, write the README change
yourself as a follow-up commit on `main` after merging. Do not push to the
contributor's branch, and do not ask the contributor to do it. Keep the
existing README structure and tone, and mention the update in the review.
