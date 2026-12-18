# Design

What the app is meant to be, agreed on 2026-12-16. Terms are defined in [GLOSSARY.md](../GLOSSARY.md); the decisions that are hard to undo are in [docs/adr](adr/). When the code and this page disagree, one of them is wrong: fix it or update this page.

## What "seamless" means

In order of importance:

1. **Switch and forget.** Click an account and everything follows within seconds: open terminals and VS Code too. No restart, no Reload Window.
2. **Instant.** The dropdown and the right-click menu open with no delay and show real numbers, never a blank.
3. **Current without asking.** Every account's numbers are current. Refresh is never needed; Hard Refresh is a repair tool.
4. **No setup on a new Mac.** Install, sign in to each account from the app, done.

## Switching

A switch swaps the live login ([ADR 0001](adr/0001-switch-by-swapping-the-live-login.md)). There is one config folder, `~/.claude`. Only one account is active at a time in the terminal and VS Code; the Claude desktop app keeps its own sign-in and is the way to use a second account at the same time. A switch never touches the desktop app.

Every switch, manual or automatic, does this:

1. Before the locks: renew the target's saved login if it is expired or about to be.
2. Take Claude Code's credential locks (`~/.claude/.oauth_refresh.lock`, then `~/.claude.lock`), then its config lock (`~/.claude.json.lock`).
3. Save the live login back to the outgoing account, only if it belongs to that account: its account ID must match the one in `~/.claude.json`; if they disagree, the profile API decides before the locks are taken. Writing another account's login over a saved login destroys that account's only refresh token.
4. Write the target's saved login into Claude Code's Keychain item.
5. Replace only `oauthAccount` in `~/.claude.json`; the rest of the file stays as it is.
6. Release the locks.

A step that fails undoes the steps before it and says why. No network call happens under the locks.

## Accounts

- Any number of accounts. Each has a name the user chooses; the default is the part of the email before the `@`. The email shows in smaller text under it.
- **A sign-in ends cleanly**: it stops when its Terminal window is closed, on *Cancel* (which also ends `claude auth login`), or after 5 minutes; one left unfinished by a restart is picked up again. A closed browser tab can't be seen, so Cancel or the timeout covers it.
- **Adding** an account: *Save current login* stores what Claude Code is signed in to now; *Sign in to another account…* opens Terminal running `claude auth login` with `CLAUDE_CONFIG_DIR` pointing at a temporary folder, saves what it stored, and deletes the folder. The active account is not touched. Nothing ever logs out: a logout can revoke the token just saved.
- **Saved logins** are Keychain items of the app's own, read and written through `/usr/bin/security` ([ADR 0002](adr/0002-keychain-through-the-security-tool.md)).
- **Renewal**: the app renews an unused account's token itself, only when it has expired or the usage API rejected it. All renewals go through one function, one at a time per account; it re-reads the saved login before posting and saves the new login before anything else. The active account's login belongs to Claude Code; the app renews it only under Claude Code's credential locks, or leaves it to Claude Code.
- **Keeping saved logins current**: Claude Code renews the active account's login on its own, and `/login` inside Claude Code replaces it. So every 2 minutes, and before a switch, the app saves the live login back to the account it belongs to if it changed (same refresh token as a saved login → that account; else the account ID in the login; else the profile API; else `oauthAccount`). A login of an account the app doesn't know yet adds that account: that is *Save current login*, done automatically.
- **Dead login**: the account's row says *Sign in again*, with a button that runs *Sign in to another account…* for it. Auto-switch skips it. One notification.
- **Removing** an account deletes only its saved login. The active account cannot be removed; switch away first.

## Usage checks

One scheduler decides every request to the usage API, for every account.

| Account | How often |
|---|---|
| Active, dropdown open | every 30 s |
| Active, auto-switch armed or usage ≥ 80% | every 60 s |
| Active, otherwise | every 2 min |
| Others | every 10 min, and when the dropdown opens if their numbers are older than 5 min |

An account whose reading is out of date is checked again within 30 s: one of its windows reset since, or the active account's 5-hour window started since the server said none was running.

A 429 makes only that account wait: 1, 2, 4, 8, then 15 minutes, or longer if the server says so. The last good numbers always show, with their age; an error shows only once they are 10 minutes old.

Between checks the active account's 5-hour usage moves forward by the tokens Claude Code logged *after* the last reading; the reading itself always wins. The local logs can't tell where the server's windows begin (a window starts at the first message after the previous one ended, not on the hour), miss use outside Claude Code on this Mac, and can't tell which account a request went to around a switch. So when the server says no window is running, the app shows 0% and "not started", whatever the logs say about earlier tokens. Only an account that has never been read is estimated from the logs alone.

Nothing waits on the network or the disk on the main thread: views read what the scheduler last stored.

## Auto-switch

- **Modes** (Settings): *On request* (default) arms for one switch, then disarms. *Always on* stays armed after each switch; disarming it in the dropdown turns it off until it is armed again, without changing the mode.
- **When**: the active account's 5-hour or weekly usage reaches the threshold (95%, adjustable), or the early trigger fires: the local-log estimate says usage passes 100% within two minutes.
- **Where to**: the account with the most room, among those that are not dead and are under the threshold on both windows. If none has room, no switch: a notification says when the first one frees up, auto-switch stays armed, and it switches once one does.
- **Cooldown**: 5 minutes after an automatic switch before the next one.
- **Account prompt**: arming auto-switch turns off Claude Code's "This session belongs to another account" prompt if it is on ([ADR 0003](adr/0003-account-prompt-off-for-auto-switch.md)); Settings → General can turn it off or back on at any time.
- **Notifications** for every automatic switch, for "no account has room", and for a dead login. None for manual switches.

## Screens

- **Menu bar title**: `47% · 57m` (5-hour usage · time to reset), the same for every account. While auto-switch is armed the dot becomes `⇄`: `47% ⇄ 57m`.
- **Dropdown** (left click): the active account in full (5-hour and weekly bars, as now); the other accounts as compact rows with both bars, click one to switch; then the auto-switch tick, *Add account…* and *Settings…*.
- **Right click**: Refresh, Hard Refresh, Settings…, Quit.
- **Settings** window:
  - *Accounts*: rename, reorder, sign in again, remove.
  - *General*: auto-switch mode (On request / Always on), threshold, switch early when usage climbs fast (on), open sessions continue after a switch (Claude Code's account prompt off), notifications (on), open at login (through the system's login items).

## Tests

The parts that can lose a login have tests, against a fake Keychain, fake locks and a fake clock, never the real ones: renewal, saving the live login to the right account, switch and undo, the 5-hour estimate, and auto-switch's choice of when and where. The UI has none.

## Build order

Each step leaves a working app.

1. **Accounts and switching**: saved logins, renewal, the safe switch. After it, running sessions follow a switch.
2. **The scheduler**: every account's numbers current.
3. **The dropdown and Settings**.
4. **Auto-switch**.
