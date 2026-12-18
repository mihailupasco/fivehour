# Switch by swapping the live login, not the config folder

A switch writes the target account's saved login into Claude Code's own Keychain item (`Claude Code-credentials`) and its `oauthAccount` into `~/.claude.json`, so there is one config folder (`~/.claude`) and running sessions and VS Code follow within Claude Code's ~30 s Keychain cache. We chose this over the earlier design (a second config folder `~/.claude-second`, selected by `CLAUDE_CONFIG_DIR` through a wrapper, `.zshrc` and a VS Code setting), which never touched credentials but made every switch need restarted sessions and a VS Code reload, and needed setup on every Mac.

## Consequences

- The app now holds every account's login and must renew unused accounts' tokens itself. Refresh tokens work once, so every renewal saves its successor before anything else, and a live login is saved back only to the account it belongs to.
- A switch takes Claude Code's own lock folders (`~/.claude/.oauth_refresh.lock`, `~/.claude.lock`, then `~/.claude.json.lock`) so it never interleaves with Claude Code renewing the same login.
- Only one account can be active at a time in the terminal and VS Code. Using two at once is left to the Claude desktop app, which keeps its own sign-in.
