# Fivehour

A macOS menu bar app that shows how much of each Claude plan limit is used, and switches Claude Code between several claude.ai accounts so that running sessions follow the switch.

## Accounts and logins

**Account**:
A claude.ai account the app knows about, identified by its account ID, with a name the user chose.
_Avoid_: Slot, profile, user

**Active account**:
The account Claude Code is signed in to right now. Exactly one at a time.
_Avoid_: Current slot, default account

**Live login**:
The login Claude Code itself reads and uses: its Keychain item plus the `oauthAccount` entry of `~/.claude.json`.
_Avoid_: Live credential, current token

**Saved login**:
The app's own copy of an account's login, kept so the account can be switched to later.
_Avoid_: Backup, slot credential

**Switch**:
Making another account the active account by writing its saved login into the live login.
_Avoid_: Swap, activate, rotate

**Renewal**:
Exchanging a login's refresh token for a new access token and a new refresh token; the old refresh token stops working.
_Avoid_: Token refresh (in prose), re-login

**Dead login**:
A saved login whose refresh token no longer works, so the account needs signing in again.
_Avoid_: Expired account, quarantined account

## Limits

**Window**:
One plan limit with its own reset time: the 5-hour window or the weekly window.
_Avoid_: Bucket, quota period

**Usage**:
How much of a window is used, as a percentage.
_Avoid_: Utilization (in prose), quota

**Room**:
How far an account is from its limit: 100 minus the higher of its windows' usage.
_Avoid_: Headroom, quota left

## Auto-switch

**Auto-switch**:
Switching without a click when the active account nears its limit.
_Avoid_: Auto mode, failover

**Armed**:
Auto-switch is on and will switch when the threshold or the early trigger is reached; shown as `⇄` in the menu bar.
_Avoid_: Enabled, ticked

**On request**:
The auto-switch mode in which arming lasts for one switch, then disarms.
_Avoid_: One-shot, single

**Always on**:
The auto-switch mode in which auto-switch stays armed after each switch.
_Avoid_: Permanent, continuous

**Threshold**:
The usage of either window at which auto-switch switches (95% by default).
_Avoid_: Limit, trigger point

**Early trigger**:
Switching before the threshold because the active account's usage is on course to pass 100% within two minutes.
_Avoid_: Prediction, burn-rate switch
