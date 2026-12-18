import Foundation
import Testing
@testable import Core

@Suite struct SignInTests {
    @Test func tellsWhenTheTerminalIsGone() throws {
        let f = try Fixture()
        let signIn = try SignIn.make(root: f.home, keychain: f.keychain)
        #expect(!signIn.terminalGone)                                   // script not started yet
        try "\(getpid())".write(to: signIn.pidFile, atomically: true, encoding: .utf8)
        #expect(!signIn.terminalGone)                                   // running
        try "99999999".write(to: signIn.pidFile, atomically: true, encoding: .utf8)
        #expect(signIn.terminalGone)                                    // no such process
        signIn.cleanUp()
        #expect(!FileManager.default.fileExists(atPath: signIn.folder.path))
    }

    @Test func keychainServiceMatchesClaudeCode() {
        // Claude Code's rule for CLAUDE_CONFIG_DIR: SHA-256 of the exact path, first 8 hex digits.
        #expect(keychainService(forConfigDir: "/Users/x/.claude-signin").hasPrefix("Claude Code-credentials-"))
        #expect(keychainService(forConfigDir: "/Users/x/.claude-signin").count == "Claude Code-credentials-".count + 8)
    }
}
