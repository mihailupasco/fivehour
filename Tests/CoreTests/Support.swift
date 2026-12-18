import Foundation
@testable import Core

/// A throwaway home folder with Claude Code's files, an in-memory Keychain and a fake OAuth server.
final class Fixture {
    let home: URL
    let keychain = MemoryKeychain()
    let oauth = FakeOAuth()
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    lazy var paths = ClaudePaths(home: home)
    lazy var live = LiveStore(paths: paths, keychain: keychain)
    lazy var store = AccountStore(fileURL: home.appendingPathComponent("app/accounts.json"), keychain: keychain)
    lazy var service = AccountService(store: store, live: live, oauth: oauth, home: home, now: { [unowned self] in self.clock }, lockTimeout: 0.5)

    init() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("fivehour-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    static func login(_ refresh: String, access: String? = nil, expiresIn: TimeInterval = 3600, from now: Date,
                      accountID: String? = nil, extra: [String: Any] = [:]) -> Login {
        var oauth: [String: Any] = ["accessToken": access ?? "access-\(refresh)", "refreshToken": refresh,
                                    "expiresAt": NSNumber(value: Int64((now.timeIntervalSince1970 + expiresIn) * 1000)),
                                    "scopes": ["user:inference"], "subscriptionType": "max"]
        if let accountID { oauth["accountUuid"] = accountID }
        var json: [String: Any] = ["claudeAiOauth": oauth]
        for (key, value) in extra { json[key] = value }
        return Login(json: json)
    }

    static func account(_ id: String) -> OAuthAccount {
        OAuthAccount(json: ["accountUuid": id, "emailAddress": "\(id)@example.com", "organizationUuid": "org-\(id)"])!
    }

    func setLive(_ login: Login?, account: OAuthAccount?, otherConfig: [String: Any] = ["projects": ["/x": ["trusted": true]], "userID": "u1"]) throws {
        if let login { try keychain.write(service: ClaudePaths.liveService, account: keychainUser, data: login.data) }
        var config = otherConfig
        config["oauthAccount"] = account?.json
        try JSONSerialization.data(withJSONObject: config).write(to: paths.configJSON)
    }

    func liveLogin() throws -> Login? { try live.readLogin() }

    func liveConfig() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: paths.configJSON)) as! [String: Any]
    }

    /// Account `id` saved with `login`.
    func save(_ id: String, _ login: Login) throws {
        try store.upsert(Self.account(id))
        try store.saveLogin(login, for: id)
    }
}

final class FakeOAuth: OAuthClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _renewals: [String] = []
    private var _profileCalls = 0
    var renewal: (String) -> RenewalResult = { .renewed(accessToken: "access-new-\($0)", refreshToken: "new-\($0)", expiresIn: 3600, scopes: nil) }
    var profileID: String?

    var renewals: [String] { lock.lock(); defer { lock.unlock() }; return _renewals }
    var profileCalls: Int { lock.lock(); defer { lock.unlock() }; return _profileCalls }

    func renew(refreshToken: String) async -> RenewalResult {
        lock.withLock { _renewals.append(refreshToken) }
        return renewal(refreshToken)
    }

    func profile(accessToken: String) async -> Profile? {
        lock.withLock { _profileCalls += 1 }
        return profileID.map { Profile(accountID: $0, email: nil, organizationID: nil) }
    }
}
