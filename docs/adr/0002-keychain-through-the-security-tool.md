# Read and write the Keychain through /usr/bin/security

All Keychain access, to Claude Code's item and to the app's own saved logins, goes through the `security` command rather than the Security framework. The app is ad-hoc signed and rebuilt often; items the framework creates or reads are tied to the app's code signature, so macOS would ask for permission after every rebuild, while `security` is already on Claude Code's item's access list and stays the same binary. The cost is a process per call, so calls run off the main thread and token reads are cached.
