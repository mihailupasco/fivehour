import Foundation

/// Where Claude Code keeps things, for the default config (no `CLAUDE_CONFIG_DIR`).
struct ClaudePaths {
    let home: URL

    var configDir: URL { home.appendingPathComponent(".claude") }
    /// `~/.claude.json`, unless Claude Code uses `~/.claude/.config.json` (a non-empty file there wins).
    var configJSON: URL {
        let alt = configDir.appendingPathComponent(".config.json")
        if let size = (try? FileManager.default.attributesOfItem(atPath: alt.path))?[.size] as? Int, size > 0 { return alt }
        return home.appendingPathComponent(".claude.json")
    }
    /// Used by Claude Code only when the Keychain fails; rewritten after a switch only if it exists.
    var credentialsFile: URL { configDir.appendingPathComponent(".credentials.json") }

    static let liveService = "Claude Code-credentials"
}

enum LiveError: Error, Equatable {
    case unreadableConfig(String)
    case writeFailed(String)
}

/// The live login: Claude Code's Keychain item plus `oauthAccount` in its config.
struct LiveStore {
    let paths: ClaudePaths
    let keychain: Keychain

    /// Keys of the credential item that belong to this Mac, not to an account (MCP and plugin
    /// sign-ins). A switch keeps them from the live item, including their absence.
    static let machineKeys = ["mcpOAuth", "mcpOAuthClientConfig", "mcpXaaIdp", "mcpXaaIdpConfig", "pluginSecrets", "keychainOverflow"]

    func readLoginData() throws -> Data? {
        if let data = try keychain.read(service: ClaudePaths.liveService, account: keychainUser) { return data }
        return try? Data(contentsOf: paths.credentialsFile)
    }

    func readLogin() throws -> Login? {
        try readLoginData().flatMap(Login.init(data:))
    }

    /// Writes `login` as the live login, keeping this Mac's own keys from `current`.
    func writeLogin(_ login: Login, keepingMachineKeysOf current: Data?) throws {
        let data = Self.compose(account: login, live: current)
        try keychain.write(service: ClaudePaths.liveService, account: keychainUser, data: data)
        // Claude Code notices a changed file at once; the Keychain only after its ~30 s cache.
        if FileManager.default.fileExists(atPath: paths.credentialsFile.path) {
            try? Self.atomicWrite(data, to: paths.credentialsFile)
        }
    }

    /// Restores exactly these bytes (undo of a switch step).
    func restoreLoginData(_ data: Data) throws {
        try keychain.write(service: ClaudePaths.liveService, account: keychainUser, data: data)
    }

    static func compose(account login: Login, live: Data?) -> Data {
        var json = login.json
        let liveJSON = live.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        for key in machineKeys { json[key] = liveJSON[key] }
        return Login(json: json).data
    }

    /// The login without this Mac's own keys: what is saved per account.
    static func accountPart(of login: Login) -> Login {
        var json = login.json
        for key in machineKeys { json[key] = nil }
        return Login(json: json)
    }

    func readAccount() -> OAuthAccount? {
        guard let data = try? Data(contentsOf: paths.configJSON),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return OAuthAccount(json: json["oauthAccount"])
    }

    /// Replaces only `oauthAccount`; every other key of the config stays as it is.
    func writeAccount(_ account: OAuthAccount?) throws {
        let url = paths.configJSON
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            // Claude Code rewrites this file often; a torn read is retried once.
            var parsed: [String: Any]?
            for attempt in 0..<2 {
                if let data = try? Data(contentsOf: url) { parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
                if parsed != nil { break }
                if attempt == 0 { usleep(200_000) }
            }
            guard let parsed else { throw LiveError.unreadableConfig(url.path) }
            json = parsed
        }
        json["oauthAccount"] = account?.json
        guard let out = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes]) else {
            throw LiveError.writeFailed(url.path)
        }
        try Self.atomicWrite(out, to: url)
    }

    /// Temp file in the same folder, 0600, synced, renamed over the target (through a symlink, so the link stays).
    static func atomicWrite(_ data: Data, to url: URL) throws {
        let target = url.resolvingSymlinksInPath()
        let temp = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).fivehour.\(getpid())")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw LiveError.writeFailed(temp.path) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        close(fd)
        guard written == data.count, synced, rename(temp.path, target.path) == 0 else {
            unlink(temp.path)
            throw LiveError.writeFailed(target.path)
        }
    }
}
