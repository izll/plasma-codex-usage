# Codex Usage Widget

A KDE Plasma 6 widget that displays your OpenAI Codex CLI usage statistics in the taskbar.

> Unofficial project — not affiliated with or endorsed by OpenAI.

![Popup](screenshots/popup.png)

## Features

- **Live Usage from Codex Itself**: Asks your local Codex CLI for the current limits (`codex app-server`, the protocol the IDE extensions use) — no API keys, no model calls, no tokens used. Falls back to the Codex session logs (`~/.codex/sessions/`) when the live answer is not available
  ![Panel](screenshots/panel.png)
- **Weekly & 5-Hour Limits**: Usage percentages with reset countdowns. Windows are recognised by their length, so the weekly limit is always shown as weekly; a window that has already reset shows 0% until fresh data arrives
- **Show Remaining**: Optionally show how much of each limit is left instead of how much is used
- **Time-Proportional Coloring**: Colors based on elapsed time vs usage ratio (configurable, can switch to fixed thresholds)
- **Card Popup**: Modern card-based popup with configurable card order and visibility
  - Account info (email, plan, credits and free limit resets, from Codex itself), usage rings, token stats (input/output/cached/reasoning), 7-day trend chart, quick links
- **Classic Popup**: Traditional layout with progress bars (switchable in settings)
- **Panel Styles**: Icon with usage badge, rings, or text — with a choice of ChatGPT or OpenAI icon
- **Panel Customization**: Metrics size (100–300%), ring center (percent, OpenAI logo, or logo + percent) with adjustable logo size, window label, panel margin and icon size
- **Tabbed Settings**: General, Panel and Popup tabs
- **Desktop Notifications**: Alerts when usage crosses thresholds
- **Update Checker**: Dot on the panel icon when a new Codex CLI version is available
- **Widget Update Notice**: Green badge in the popup when a newer version of the widget is on the KDE Store, opening "Get New Widgets"
- **Process Visibility**: Hide widget or usage when Codex is not running
- **Configurable Refresh**: Adjustable polling interval
- **Local Cache**: Remembers last data on restart
- **Stale Detection**: Widget dims when data is outdated
- **Configurable Background Opacity**: Adjustable transparency for desktop placement
- **15 Languages**: EN, HU, DE, FR, ES, IT, PT, RU, PL, NL, TR, JA, KO, ZH-CN, ZH-TW
- **No Dependencies**: Pure QML + POSIX shell, no Python or external tools required

## Requirements

- KDE Plasma 6.0 or later
- [OpenAI Codex CLI](https://github.com/openai/codex) installed and logged in (a version with `codex app-server`; tested with 0.177.4). Older versions still work through the session logs

## Installation

### Manual Installation

```bash
kpackagetool6 -t Plasma/Applet -i codex-usage-widget.plasmoid
```

### From Source

```bash
git clone https://github.com/izll/plasma-codex-usage.git
cd plasma-codex-usage
./install.sh
```

## Usage

1. Make sure you're logged in to Codex CLI (run `codex` in a terminal at least once)
2. Add the widget to your panel: right-click panel → "Add Widgets..." → search for "Codex Usage"
3. The widget asks Codex for the current limits and refreshes periodically (default every 5 minutes)

## How It Works

**Live usage.** Every refresh the widget runs `contents/scripts/usage_report.sh`, which starts `codex app-server` for about half a second and talks to it over stdin/stdout with Codex's own local JSON-RPC protocol — the same one the VS Code and other IDE extensions use. It sends only four read-only messages: `initialize`, `initialized`, `account/read` (e-mail and plan) and `account/rateLimits/read` (the limits). No model is called and no tokens are used; Codex itself fetches the numbers from OpenAI with its own sign-in, so the widget never reads `auth.json` or any token. The script refuses to send any other method — in particular it never redeems a free limit reset.

Several widgets share one answer per minute: the report is kept in `$XDG_RUNTIME_DIR/codex-usage-widget/` (a private folder, mode 700) under a lock. The Refresh button always asks again.

**Fallback.** When Codex is not installed or not signed in, the widget shows the newest `rate_limits` snapshot from the Codex session logs (`~/.codex/sessions/*.jsonl`) instead, with a note in the popup. If a single live request fails (a timeout, a backend error), the last live values stay on screen, marked as possibly stale, unless the session logs hold a newer snapshot. Codex writes those only while it is being used, so they can be old: a window whose reset time has passed is shown as 0%. The session logs are also where the token statistics come from.

**Codex home.** Like Codex, the widget uses `CODEX_HOME` when it is set in plasmashell's environment, else `~/.codex`. (`CODEX_CONFIG_DIR`, which earlier versions read, still works when `CODEX_HOME` is unset.)

## Troubleshooting

- **"Codex is not signed in - showing session logs"**: run `codex` in a terminal and sign in with your ChatGPT account. API-key sign-ins have no usage limits to show.
- **"Live usage unavailable - showing session logs"**: check what the widget sees with
  `sh ~/.local/share/plasma/plasmoids/com.github.izll.codexusage/contents/scripts/usage_report.sh force`.
  `NOCLI` means `codex` was not found (the widget looks on `PATH`, in nvm's folders, `~/.local/bin`, `~/.npm-global/bin`, the ChatGPT desktop app, and finally asks a login shell); `ERROR timeout` means the app-server did not answer within 20 seconds; `ERROR noresponse` usually means a Codex version without `app-server` — update Codex.
- **Logs**: `journalctl --user -f | grep -i codex` shows each refresh ("live usage" or why it fell back).
- **"Hide when Codex is not running"**: only the Codex CLI and `codex exec` count as running. No `codex app-server` counts — not Codex's own background daemon, not an IDE or remote server, and not the one the widget starts for a moment.

## File Structure

```
contents/
├── config/            settings schema (main.xml) and tabs (config.qml)
├── icons/             widget and panel icons
├── scripts/
│   ├── usage_report.sh   live usage: talks to `codex app-server` (read-only)
│   └── fetch_usage.sh    fallback and token stats: newest session-log snapshot
└── ui/
    ├── main.qml          logic: sources, cache, timers, notifications, classic popup
    ├── usageparse.js     turns both sources into one shape (windows by length)
    ├── CompactView.qml   panel (ring / text / bar)
    ├── FullView.qml      card popup
    ├── CacheStore.qml    usage cache in LocalStorage
    ├── Translations.qml  UI strings, 15 languages
    └── config*.qml       settings tabs
tests/
├── parse_test.qml     usageparse.js (QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qml tests/parse_test.qml)
├── runner_test.sh     usage_report.sh against fake-codex.sh (sh tests/runner_test.sh)
└── fake-codex.sh      a stand-in `codex app-server` for the runner test
```

## Credits

Based on [Claude Usage Widget](https://github.com/izll/plasma-claude-usage) and the work of its contributors.

## Related

- [Claude Usage Widget](https://github.com/izll/plasma-claude-usage) — the same concept for Claude Code

## License

GPL-3.0-or-later
