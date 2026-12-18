import AppKit
import Foundation

// MARK: - Sign-in in Terminal

/// Opens Terminal running `claude auth login` with `CLAUDE_CONFIG_DIR` set to the sign-in's own
/// temporary folder, so the browser sign-in that follows never touches the live login.
enum SignInTerminal {
    static func open(_ signIn: SignIn) throws {
        let claude = ["/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home.path)/.local/bin/claude",
                      "\(home.path)/.claude/local/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
        // Fall back to an interactive shell, so ~/.zshrc puts claude on the PATH.
        let run = { (args: String) in
            claude.map { "'\($0)' \(args)" } ?? "/bin/zsh -ic 'command claude \(args)'"
        }
        let script = """
            #!/bin/zsh
            # Fivehour: sign in to an account. Deletes itself.
            rm -f "$0"
            export CLAUDE_CONFIG_DIR='\(signIn.folder.path)'
            echo $$ > '\(signIn.pidFile.path)'
            echo "Sign in to the Claude account you want to add."
            echo "Your browser opens next. Claude Code's current login is not touched."
            echo
            if \(run("auth login")); then
                echo
                echo "Done. Fivehour saves this login within a few seconds. You can close this window."
            fi
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fivehour-signin.command")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        guard NSWorkspace.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
    }
}

// MARK: - Switch log

/// When each account became active, so tokens in the shared session logs can be counted for
/// the account that was active when they were written.
struct SwitchLog {
    private(set) var entries: [(date: Date, id: String)]
    private static let key = "switchLog.v2"
    private static let keep: TimeInterval = 31 * 3600

    init(entries: [(date: Date, id: String)]) { self.entries = entries }

    init() {
        let raw = UserDefaults.standard.array(forKey: Self.key) as? [[Any]] ?? []
        entries = raw.compactMap { pair in
            guard pair.count == 2, let time = pair[0] as? Double, let id = pair[1] as? String else { return nil }
            return (Date(timeIntervalSince1970: time), id)
        }
    }

    func id(at date: Date) -> String? {
        entries.last { $0.date <= date }?.id
    }

    var current: String? { entries.last?.id }

    mutating func record(_ id: String, at date: Date = Date()) {
        guard current != id else { return }
        entries.append((date, id))
        // Keep the last 31 h, plus the entry that was in effect at the start of that range.
        let cutoff = date.addingTimeInterval(-Self.keep)
        if let firstRecent = entries.firstIndex(where: { $0.date >= cutoff }), firstRecent > 1 {
            entries.removeFirst(firstRecent - 1)
        }
        UserDefaults.standard.set(entries.map { [$0.date.timeIntervalSince1970, $0.id] as [Any] }, forKey: Self.key)
    }
}
