import Foundation
import Testing
@testable import Core

@Suite struct LoginTests {
    @Test func renewalKeepsEveryOtherKey() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let login = Fixture.login("r1", from: now, accountID: "A", extra: ["trustedDeviceToken": "t"])
        let renewed = login.renewed(accessToken: "a2", refreshToken: "r2", expiresAt: now.addingTimeInterval(60), scopes: ["x"])
        #expect(renewed.accessToken == "a2")
        #expect(renewed.refreshToken == "r2")
        #expect(renewed.accountID == "A")
        #expect(renewed.json["trustedDeviceToken"] as? String == "t")
        #expect((renewed.json["claudeAiOauth"] as? [String: Any])?["subscriptionType"] as? String == "max")
    }

    @Test func liveComposeKeepsThisMacsKeysIncludingTheirAbsence() {
        let now = Date()
        let target = Fixture.login("b", from: now, extra: ["mcpOAuth": ["old": 1], "trustedDeviceToken": "tb"])
        let live = Fixture.login("a", from: now, extra: ["pluginSecrets": ["p": 1]]).data
        let composed = Login(data: LiveStore.compose(account: target, live: live))!
        #expect(composed.refreshToken == "b")
        #expect(composed.json["mcpOAuth"] == nil)                       // live had none
        #expect(composed.json["pluginSecrets"] as? [String: Int] == ["p": 1])
        #expect(composed.json["trustedDeviceToken"] as? String == "tb")  // goes with the account
    }
}

@Suite struct OwnerTests {
    let now = Date()

    @Test func sameRefreshTokenWins() {
        let live = Fixture.login("r", from: now, accountID: "X")
        #expect(AccountService.owner(of: live, saved: ["A": live], profileID: "B", configID: "C") == .account("A"))
    }

    @Test func thenProfileThenLoginThenConfig() {
        let live = Fixture.login("r", from: now, accountID: "X")
        #expect(AccountService.owner(of: live, saved: [:], profileID: "B", configID: "C") == .account("B"))
        #expect(AccountService.owner(of: live, saved: [:], profileID: nil, configID: "C") == .account("X"))
        let bare = Fixture.login("r", from: now)
        #expect(AccountService.owner(of: bare, saved: [:], profileID: nil, configID: "C") == .account("C"))
        #expect(AccountService.owner(of: bare, saved: [:], profileID: nil, configID: nil) == .unknown)
        #expect(AccountService.owner(of: nil, saved: [:], profileID: nil, configID: "C") == .nothing)
    }
}

@Suite struct RenewalTests {
    @Test func expiredLoginIsRenewedAndSavedFirst() async throws {
        let f = try Fixture()
        try f.setLive(Fixture.login("a1", from: f.clock), account: Fixture.account("A"))
        try f.save("B", Fixture.login("b1", expiresIn: 60, from: f.clock))
        let login = try await f.service.validLogin("B")
        #expect(f.oauth.renewals == ["b1"])
        #expect(login.refreshToken == "new-b1")
        #expect(try f.store.savedLogin("B")?.refreshToken == "new-b1")
    }

    @Test func freshLoginIsNotRenewed() async throws {
        let f = try Fixture()
        try f.save("B", Fixture.login("b1", from: f.clock))
        _ = try await f.service.validLogin("B")
        #expect(f.oauth.renewals.isEmpty)
    }

    @Test func deadRefreshTokenMarksTheAccount() async throws {
        let f = try Fixture()
        f.oauth.renewal = { _ in .dead }
        try f.save("B", Fixture.login("b1", expiresIn: -10, from: f.clock))
        await #expect(throws: AccountError.dead) { try await f.service.validLogin("B") }
        #expect(f.store.account("B")?.dead == true)
        #expect(try f.store.savedLogin("B")?.refreshToken == "b1")
    }

    @Test func transientFailureChangesNothing() async throws {
        let f = try Fixture()
        f.oauth.renewal = { _ in .transient }
        try f.save("B", Fixture.login("b1", expiresIn: -10, from: f.clock))
        await #expect(throws: AccountError.renewalFailed) { try await f.service.validLogin("B") }
        #expect(f.store.account("B")?.dead == false)
        #expect(try f.store.savedLogin("B")?.refreshToken == "b1")
    }

    @Test func theActiveAccountIsNeverRenewed() async throws {
        let f = try Fixture()
        try f.setLive(Fixture.login("a1", from: f.clock), account: Fixture.account("A"))
        try f.save("A", Fixture.login("a1", expiresIn: -10, from: f.clock))
        await #expect(throws: AccountError.isActive) { try await f.service.validLogin("A") }
        #expect(f.oauth.renewals.isEmpty)
    }

    @Test func concurrentCallsRenewOnce() async throws {
        let f = try Fixture()
        try f.save("B", Fixture.login("b1", expiresIn: 60, from: f.clock))
        let service = f.service   // one instance: `lazy` isn't safe to create from two tasks at once
        async let one = service.validLogin("B")
        async let two = service.validLogin("B")
        let (a, b) = try await (one, two)
        #expect(a.refreshToken == "new-b1" && b.refreshToken == "new-b1")
        #expect(f.oauth.renewals == ["b1"])
    }
}

@Suite struct SwitchTests {
    /// A is active and Claude Code has renewed its login since it was saved; B is saved.
    func twoAccounts() throws -> Fixture {
        let f = try Fixture()
        try f.save("A", Fixture.login("a1", from: f.clock, accountID: "A"))
        try f.save("B", Fixture.login("b1", from: f.clock, accountID: "B"))
        try f.setLive(Fixture.login("a2", from: f.clock, accountID: "A", extra: ["mcpOAuth": ["server": "token"]]),
                      account: Fixture.account("A"))
        return f
    }

    @Test func switchSwapsTheLiveLoginAndSavesTheOutgoingOne() async throws {
        let f = try twoAccounts()
        try await f.service.switchTo("B")

        let live = try #require(try f.liveLogin())
        #expect(live.refreshToken == "b1")
        #expect(live.json["mcpOAuth"] as? [String: String] == ["server": "token"])   // this Mac's MCP sign-in stays
        let config = try f.liveConfig()
        #expect((config["oauthAccount"] as? [String: Any])?["accountUuid"] as? String == "B")
        #expect(config["userID"] as? String == "u1")                                 // the rest of the file is kept
        #expect(config["projects"] != nil)
        #expect(try f.store.savedLogin("A")?.refreshToken == "a2")                    // Claude Code's renewal is kept
        #expect(try f.store.savedLogin("A")?.json["mcpOAuth"] == nil)                 // saved logins hold no MCP sign-ins
        #expect(f.oauth.profileCalls == 0)
        #expect(await f.service.snapshot().activeID == "B")
    }

    @Test func switchingBackRestoresTheFirstLogin() async throws {
        let f = try twoAccounts()
        try await f.service.switchTo("B")
        try await f.service.switchTo("A")
        #expect(try f.liveLogin()?.refreshToken == "a2")
        #expect(try f.store.savedLogin("B")?.refreshToken == "b1")
    }

    @Test func anExpiredTargetIsRenewedBeforeTheSwitch() async throws {
        let f = try twoAccounts()
        try f.store.saveLogin(Fixture.login("b1", expiresIn: 30, from: f.clock, accountID: "B"), for: "B")
        try await f.service.switchTo("B")
        #expect(f.oauth.renewals == ["b1"])
        #expect(try f.liveLogin()?.refreshToken == "new-b1")
    }

    @Test func aDeadTargetChangesNothing() async throws {
        let f = try twoAccounts()
        f.oauth.renewal = { _ in .dead }
        try f.store.saveLogin(Fixture.login("b1", expiresIn: -1, from: f.clock, accountID: "B"), for: "B")
        await #expect(throws: AccountError.dead) { try await f.service.switchTo("B") }
        #expect(try f.liveLogin()?.refreshToken == "a2")
        #expect(try f.store.savedLogin("A")?.refreshToken == "a1")
    }

    @Test func aFailedConfigWriteUndoesTheKeychainWrite() async throws {
        let f = try twoAccounts()
        // A folder where the config's temp file would go makes the write fail.
        let config = f.paths.configJSON
        let text = try Data(contentsOf: config)
        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: config.appendingPathComponent("x"), withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await f.service.switchTo("B") }
        #expect(try f.liveLogin()?.refreshToken == "a2")
        _ = text
    }

    @Test func anUnidentifiableLiveLoginIsNotOverwritten() async throws {
        let f = try Fixture()
        try f.save("B", Fixture.login("b1", from: f.clock, accountID: "B"))
        try f.setLive(Fixture.login("zz", from: f.clock), account: nil)
        await #expect(throws: AccountError.unidentifiedLiveLogin) { try await f.service.switchTo("B") }
        #expect(f.oauth.profileCalls == 1)
        #expect(try f.liveLogin()?.refreshToken == "zz")
    }

    @Test func aLiveLoginOfANewAccountIsAddedBeforeItIsReplaced() async throws {
        let f = try Fixture()
        try f.save("B", Fixture.login("b1", from: f.clock, accountID: "B"))
        try f.setLive(Fixture.login("c1", from: f.clock, accountID: "C"), account: Fixture.account("C"))
        try await f.service.switchTo("B")
        #expect(f.store.account("C") != nil)
        #expect(try f.store.savedLogin("C")?.refreshToken == "c1")
    }

    @Test func aHeldLockStopsTheSwitch() async throws {
        let f = try twoAccounts()
        let lock = f.home.appendingPathComponent(".claude/.oauth_refresh.lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        await #expect(throws: AccountError.self) { try await f.service.switchTo("B") }
        #expect(try f.liveLogin()?.refreshToken == "a2")
    }

    @Test func aStaleLockIsTakenOver() async throws {
        let f = try twoAccounts()
        let lock = f.home.appendingPathComponent(".claude/.oauth_refresh.lock")
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: lock.path)
        f.clock = Date()
        try f.store.saveLogin(Fixture.login("b1", from: f.clock, accountID: "B"), for: "B")
        try await f.service.switchTo("B")
        #expect(try f.liveLogin()?.refreshToken == "b1")
        #expect(!FileManager.default.fileExists(atPath: lock.path))   // released after use
    }

    @Test func signingInAgainToTheActiveAccountReplacesTheLiveLogin() async throws {
        let f = try twoAccounts()
        try await f.service.adoptSignIn(login: Fixture.login("a9", from: f.clock, accountID: "A"), account: Fixture.account("A"))
        #expect(try f.liveLogin()?.refreshToken == "a9")
        #expect(try f.liveLogin()?.json["mcpOAuth"] as? [String: String] == ["server": "token"])
        #expect(try f.store.savedLogin("A")?.refreshToken == "a9")
    }

    @Test func theActiveAccountCannotBeRemoved() async throws {
        let f = try twoAccounts()
        await #expect(throws: AccountError.isActive) { try await f.service.remove("A") }
        try await f.service.remove("B")
        #expect(f.store.account("B") == nil)
        #expect(try f.store.savedLogin("B") == nil)
    }
}

@Suite struct BackUpTests {
    @Test func claudeCodesRenewalIsSavedForTheActiveAccount() async throws {
        let f = try Fixture()
        try f.save("A", Fixture.login("a1", from: f.clock, accountID: "A"))
        try f.setLive(Fixture.login("a2", from: f.clock, accountID: "A"), account: Fixture.account("A"))
        #expect(await f.service.backUpLiveLogin() == "A")
        #expect(try f.store.savedLogin("A")?.refreshToken == "a2")
        #expect(await f.service.backUpLiveLogin() == nil)   // unchanged since
    }

    @Test func aLoginMadeInsideClaudeCodeAddsItsAccount() async throws {
        let f = try Fixture()
        try f.save("A", Fixture.login("a1", from: f.clock, accountID: "A"))
        try f.setLive(Fixture.login("c1", from: f.clock, accountID: "C"), account: Fixture.account("C"))
        #expect(await f.service.backUpLiveLogin() == "C")
        #expect(f.store.accounts.map(\.id) == ["A", "C"])
        #expect(try f.store.savedLogin("A")?.refreshToken == "a1")
    }
}
