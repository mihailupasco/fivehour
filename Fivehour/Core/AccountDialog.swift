import Foundation

/// Claude Code's "This session belongs to another account" prompt (docs/adr/0003). It is skipped
/// when `CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG=1` is in the `env` block of `~/.claude/settings.json`,
/// for sessions started after it is set.
enum AccountDialog {
    static let variable = "CLAUDE_CODE_DISABLE_ACCOUNT_DIALOG"

    enum Failure: Error, Equatable {
        /// The file isn't plain JSON (comments, a typo): it is left alone.
        case unreadable(String)
    }

    static func settingsURL(_ paths: ClaudePaths) -> URL { paths.configDir.appendingPathComponent("settings.json") }

    static func isOff(_ paths: ClaudePaths) -> Bool {
        guard let json = read(settingsURL(paths)) else { return false }
        return ((json["env"] as? [String: Any])?[variable] as? String) == "1"
    }

    /// Turns the prompt off (`off == true`) or back on. Every other setting stays as it is.
    static func set(off: Bool, _ paths: ClaudePaths) throws {
        let url = settingsURL(paths)
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let parsed = read(url) else { throw Failure.unreadable(url.path) }
            json = parsed
        }
        var env = json["env"] as? [String: Any] ?? [:]
        if off { env[variable] = "1" } else { env[variable] = nil }
        json["env"] = env.isEmpty ? nil : env
        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys])
        try LiveStore.atomicWrite(out, to: url)
    }

    private static func read(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
