# Codex Usage Widget

A KDE Plasma 6 widget that displays your OpenAI Codex CLI usage statistics in the taskbar.

> Unofficial project — not affiliated with or endorsed by OpenAI.

![Popup](screenshots/popup.png)

## Features

- **100% Local**: Reads rate-limit snapshots from Codex CLI session logs (`~/.codex/sessions/`) — no network calls, no API keys
  ![Panel](screenshots/panel.png)
- **Usage Windows**: Account limits, such as five-hour and weekly, shown in the panel and popup with reset countdowns in the popup
- **Show Remaining**: Optionally show how much of each limit is left instead of how much is used
- **Time-Proportional Coloring**: Colors based on elapsed time vs usage ratio (configurable, can switch to fixed thresholds)
- **Card Popup**: Modern card-based popup with configurable card order and visibility
  - Account info (email + plan from `auth.json`), usage ring, token stats (input/output/cached/reasoning), 7-day trend chart, quick links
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
- **Stale Detection**: The popup shows the age of the Codex snapshot, and panel metrics dim when that snapshot is outdated
- **Configurable Background Opacity**: Adjustable transparency for desktop placement
- **15 Languages**: EN, HU, DE, FR, ES, IT, PT, RU, PL, NL, TR, JA, KO, ZH-CN, ZH-TW
- **No Dependencies**: Pure QML + POSIX shell, no Python or external tools required

## Requirements

- KDE Plasma 6.0 or later
- [OpenAI Codex CLI](https://github.com/openai/codex) installed and logged in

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
3. The widget reads the latest rate-limit snapshot from your local session logs and refreshes periodically. Run a Codex request to record a new snapshot when the displayed data is stale.

## How It Works

The Codex CLI writes `rate_limits` snapshots to local session logs. The widget reads recent logs and displays the latest account snapshot it finds with zero extra API traffic. It reads the account email and plan from the local `auth.json`. These files are under `$CODEX_HOME` when set and `~/.codex` by default. The widget also accepts `CODEX_CONFIG_DIR` as an explicit override.

## Credits

Based on [Claude Usage Widget](https://github.com/izll/plasma-claude-usage) and the work of its contributors.

## Related

- [Claude Usage Widget](https://github.com/izll/plasma-claude-usage) — the same concept for Claude Code

## License

GPL-3.0-or-later
