# Fivehour

**Claude Code usage in your menu bar, and a hand-off to your next account before you hit the limit.**

Fivehour is a small macOS menu bar app that shows how much of your Claude plan you've used, and switches
[Claude Code](https://docs.claude.com/en/docs/claude-code) between several claude.ai accounts,
with running sessions following the switch.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/dropdown-dark.png">
    <img src="docs/images/dropdown-light.png" width="620" alt="The menu bar shows 42% · 2h 18m; the dropdown under it shows the active account's 5-hour window and weekly limit, then two other accounts with their own bars.">
  </picture>
</p>

> [!NOTE]
> Unofficial and not affiliated with Anthropic. It reads the same usage endpoint Claude Code's
> `/usage` command uses. That endpoint is undocumented, so a change on Anthropic's side can
> break the app until it is updated.

## Features

- **Always visible:** `42% · 2h 18m` in the menu bar shows 5-hour usage and the time until it resets.
- **Both limits:** the dropdown shows the 5-hour window and the weekly limit, with reset times.
- **Several accounts:** every account you add appears with its own numbers. Click one to make
  Claude Code use it. Open terminal and VS Code sessions follow within about 30 seconds, with
  no restart and no Reload Window.
- **Auto-switch:** moves to the account with the most room when the active one reaches a
  threshold (95% by default) or is about to pass 100%. It can switch once or stay on.
- **Native and light:** SwiftUI and AppKit, no dependencies, no Dock icon, nothing running but
  the app. Notifications for automatic switches and for logins that need signing in again.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menubar-dark.png">
    <img src="docs/images/menubar-light.png" width="460" alt="The menu bar title in three states: normal, auto-switch armed, and estimated.">
  </picture>
</p>

## Install

You need macOS 13 or later, and Claude Code installed and signed in (run `claude` once).

### Download

Download `Fivehour-<version>.dmg` from the [latest release](https://github.com/mihailupasco/fivehour/releases/latest),
open it and drag Fivehour to Applications. If you open it straight from the disk image instead,
Fivehour offers to copy itself to Applications.

Fivehour isn't notarized by Apple (that needs a paid developer account), so the first time you
open it macOS says it "could not verify" it. Click **Done**, open **System Settings → Privacy &
Security**, scroll down and click **Open Anyway** next to "Fivehour" was blocked. macOS asks
once; after that it opens normally. If you'd rather skip that step, use Homebrew.

### Homebrew

```sh
brew install mihailupasco/tap/fivehour
open "$(brew --prefix fivehour)/Fivehour.app"
```

Homebrew builds Fivehour on your Mac from source (it needs only the Command Line Tools), so
macOS opens it without any warning. On first launch Fivehour offers to copy itself to
Applications. To update, run `brew upgrade fivehour` and the same `open` command again: the new
version replaces the old one.

Turn on **Open at login** in Settings to start it with your Mac.

### From source

```sh
git clone https://github.com/mihailupasco/fivehour.git
cd fivehour
scripts/install.sh --login
```

`install.sh` builds a release copy (with Xcode if you have it, otherwise with the Command Line
Tools), installs it to `/Applications` (or `~/Applications`) and opens it. `--login` adds it to
Login Items. To update: `git pull && scripts/install.sh`.

## Using it

- **Click** the menu bar item to open the dropdown. Click an account row to switch to it.
- **Right-click** for Refresh (⌘R), Hard Refresh (⇧⌘R: forgets cached numbers and re-reads
  the login), Settings and Quit.
- **Add account** opens Terminal running `claude auth login` in a temporary folder. Sign in
  in the browser and the account appears. The login Claude Code uses right now is not touched.
  Don't use `/logout` to add an account: it can revoke the login you're leaving.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png">
    <img src="docs/images/settings-light.png" width="480" alt="Settings, General tab: auto-switch mode, threshold, switch early, open sessions continue after a switch, notifications, open at login.">
  </picture>
</p>

## How it works

### The numbers

Every 2 minutes (every 30 seconds while the dropdown is open) the app asks
`api.anthropic.com/api/oauth/usage` for the active account's `five_hour` and `seven_day`
usage, the way Claude Code does. Other accounts are checked every 10 minutes. When a window
resets or a new one starts, that account is checked again within 30 seconds. On a `429` an
account backs off for 1, 2, 4, 8, then 15 minutes.

Between checks, the 5-hour percentage moves forward with the tokens Claude Code logs in
`~/.claude/projects`. The server's number always wins over that estimate. The logs can't know
where the server's windows begin, and they don't see what you do on claude.ai or in the desktop
app. A `~` before a number means it is an estimate: the last good check is over 10 minutes old,
or a window started or reset since.

### Switching accounts

Each account's login is saved in a Keychain item of the app's own. A switch writes the chosen
account's login into Claude Code's Keychain item (`Claude Code-credentials`) and its
`oauthAccount` into `~/.claude.json`. Everything else stays shared: one `~/.claude` folder,
the same settings, MCP servers and history for every account.

- The app takes Claude Code's own lock files during a switch, so it never collides with Claude
  Code renewing a token. If the second write fails, the first is undone.
- Refresh tokens work only once. So the app saves the live login back to its account whenever
  Claude Code renews it, and renews unused accounts itself, saving each new token before
  anything else. The active account's token is left to Claude Code.
- A login you make inside Claude Code (`/login`) is added as an account automatically.
- To use two accounts *at the same time*, use the Claude desktop app for the second one: it
  keeps its own sign-in, and a switch here doesn't touch it.

The design and its reasoning are in [docs/design.md](docs/design.md), the terms in
[GLOSSARY.md](GLOSSARY.md), and the decisions that are hard to undo in [docs/adr](docs/adr).

### Privacy

The app only talks to Anthropic, with your own logins:

| Request | Why |
|---|---|
| `GET api.anthropic.com/api/oauth/usage` | your usage numbers |
| `GET api.anthropic.com/api/oauth/profile` | which account a login belongs to |
| `POST platform.claude.com/v1/oauth/token` | renewing an unused account's login |

There is no analytics, telemetry or other server. Saved logins stay in your login Keychain, read
and written with `/usr/bin/security`. The account list (names and emails) is in
`~/Library/Application Support/Fivehour/accounts.json`.

## Development

```sh
open Fivehour.xcodeproj   # or: xcodegen generate, from project.yml
swift test                      # the core: switching, renewal, scheduling, estimates
scripts/screenshots.sh          # re-renders docs/images from the real views and demo data
scripts/make-dmg.sh             # builds the disk image (needs Xcode)
```

| Path | What's there |
|---|---|
| `Fivehour/Core` | Logins, Keychain, locks, switching, renewal, polling policy, auto-switch. No UI; tested with `swift test` against a fake Keychain, clock and OAuth server. |
| `Fivehour/UsageModel.swift` | The scheduler, the usage API client and the local log scanner. |
| `Fivehour/DropdownView.swift`, `SettingsView.swift` | The SwiftUI views. |
| `Fivehour/Demo.swift` | Made-up accounts for previews and screenshots. |
| `scripts/` | Build, install, the disk image, screenshots and the icon generator. |

## License

[MIT](LICENSE)
