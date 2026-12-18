import CryptoKit
import Darwin
import Foundation

/// Claude Code's Keychain service for a config folder given as `CLAUDE_CONFIG_DIR`: the first 8 hex
/// digits of SHA-256 of that exact string are appended.
func keychainService(forConfigDir dir: String) -> String {
    let hash = SHA256.hash(data: Data(dir.precomposedStringWithCanonicalMapping.utf8)).map { String(format: "%02x", $0) }.joined()
    return "\(ClaudePaths.liveService)-\(hash.prefix(8))"
}

/// "Sign in to another account…": `claude auth login` runs with `CLAUDE_CONFIG_DIR` pointing at a
/// temporary folder, so the live login is never touched. The app then reads what Claude Code
/// stored there and deletes it.
struct SignIn {
    let folder: URL
    let keychain: Keychain

    static func make(root: URL = AccountStore.defaultURL.deletingLastPathComponent(), keychain: Keychain) throws -> SignIn {
        let folder = root.appendingPathComponent("signin-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return SignIn(folder: folder, keychain: keychain)
    }

    var service: String { keychainService(forConfigDir: folder.path) }

    /// Sign-ins a previous run of the app started and didn't finish (it quit or was rebuilt meanwhile).
    static func leftovers(root: URL = AccountStore.defaultURL.deletingLastPathComponent(), keychain: Keychain) -> [SignIn] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix("signin-") }.sorted()
            .map { SignIn(folder: root.appendingPathComponent($0), keychain: keychain) }
    }

    /// When the sign-in started: after 5 minutes an unfinished one is given up.
    var startedAt: Date? {
        (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date
    }

    static let giveUpAfter: TimeInterval = 5 * 60

    /// The Terminal script writes its shell's process ID here, so the app can tell when the window closes.
    var pidFile: URL { folder.appendingPathComponent(".signin-pid") }

    var shellPID: pid_t? {
        (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The Terminal window was closed, or its sign-in ended, without a login being stored. Unknown
    /// (false) until the script has started.
    var terminalGone: Bool {
        guard let pid = shellPID else { return false }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    /// Ends the waiting `claude auth login` and its shell (Cancel, or the timeout).
    func stopTerminal() {
        guard let pid = shellPID, pid > 1, kill(pid, 0) == 0 else { return }
        // The script leads its own process group in Terminal: hang up the whole group, claude included.
        if getpgid(pid) == pid { kill(-pid, SIGHUP) } else { kill(pid, SIGHUP) }
    }

    /// The login and account once Claude Code has stored both; nil until then.
    func result() -> (login: Login, account: OAuthAccount)? {
        let data = (try? keychain.read(service: service, account: keychainUser)) ?? nil
            ?? (try? Data(contentsOf: folder.appendingPathComponent(".credentials.json")))
        guard let login = data.flatMap(Login.init(data:)),
              let config = try? Data(contentsOf: folder.appendingPathComponent(".claude.json")),
              let json = (try? JSONSerialization.jsonObject(with: config)) as? [String: Any],
              let account = OAuthAccount(json: json["oauthAccount"])
        else { return nil }
        return (login, account)
    }

    func cleanUp() {
        try? keychain.delete(service: service, account: keychainUser)
        try? FileManager.default.removeItem(at: folder)
    }
}
