import Foundation

enum AccountError: Error, Equatable {
    case unknownAccount
    case noSavedLogin
    /// The saved login's refresh token no longer works: sign in again.
    case dead
    /// Renewal failed for now (network, server); nothing was changed.
    case renewalFailed
    /// The active account's login belongs to Claude Code; the app never renews it.
    case isActive
    /// Claude Code's live login can't be matched to an account, so it isn't overwritten.
    case unidentifiedLiveLogin
    case locked(String)
    case io(String)

    var message: String {
        switch self {
        case .unknownAccount: return "That account isn't known"
        case .noSavedLogin: return "No saved login for that account: sign in again"
        case .dead: return "Login expired for good: sign in again"
        case .renewalFailed: return "Couldn't renew the login (offline?): try again"
        case .isActive: return "That account is already active"
        case .unidentifiedLiveLogin: return "Can't tell whose login Claude Code has right now, so it was left alone"
        case .locked: return "Claude Code is busy with its login: try again in a moment"
        case .io(let what): return "Couldn't write \(what)"
        }
    }
}

/// Whose login Claude Code's live login is.
enum LiveOwner: Equatable {
    case account(String)
    /// Tokens emptied (Claude Code does this after a dead refresh token) or no login at all: nothing to save.
    case nothing
    case unknown
}

/// Every operation on accounts and logins: renewals, switches, adding. They run one at a
/// time on a queue of their own, so a renewal and a switch of the same account can never interleave.
/// Blocking work (the `security` tool, Claude Code's locks) happens there, never on the main thread.
final class AccountService: @unchecked Sendable {
    let store: AccountStore
    let live: LiveStore
    let oauth: OAuthClient
    let home: URL
    let now: () -> Date
    let lockTimeout: TimeInterval

    private let queue = DispatchQueue(label: "fivehour.accounts")

    /// A login this close to expiring is renewed before use.
    static let expiryMargin: TimeInterval = 300

    init(store: AccountStore, live: LiveStore, oauth: OAuthClient, home: URL,
         now: @escaping () -> Date = Date.init, lockTimeout: TimeInterval = 9) {
        self.store = store
        self.live = live
        self.oauth = oauth
        self.home = home
        self.now = now
        self.lockTimeout = lockTimeout
    }

    static func standard() -> AccountService {
        let keychain = SecurityToolKeychain()
        let home = FileManager.default.homeDirectoryForCurrentUser
        return AccountService(store: AccountStore(fileURL: AccountStore.defaultURL, keychain: keychain),
                              live: LiveStore(paths: ClaudePaths(home: home), keychain: keychain),
                              oauth: LiveOAuthClient(), home: home)
    }

    // MARK: Running one at a time

    func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try body() }) }
        }
    }

    /// Waits for an async call from the service's own queue (which is not a Swift concurrency thread).
    private func wait<T>(_ operation: @escaping @Sendable () async -> T) -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await operation()
            done.signal()
        }
        done.wait()
        return box.value!
    }

    // MARK: Reading

    struct Snapshot: Equatable {
        var accounts: [SavedAccount]
        var activeID: String?
    }

    func snapshot() async -> Snapshot {
        (try? await run { Snapshot(accounts: self.store.accounts, activeID: self.live.readAccount()?.id) })
            ?? Snapshot(accounts: [], activeID: nil)
    }

    // MARK: Renewal

    /// The saved login of an account that isn't active, renewed first if it is about to expire.
    func validLogin(_ id: String, forceRenewal: Bool = false) async throws -> Login {
        try await run { try self.validLoginLocked(id, forceRenewal: forceRenewal) }
    }

    /// Runs on the queue. The one place a saved login is renewed: the new login is saved before
    /// anything else happens, because the old refresh token stops working the moment it is used.
    private func validLoginLocked(_ id: String, forceRenewal: Bool = false) throws -> Login {
        guard store.account(id) != nil else { throw AccountError.unknownAccount }
        // The active account's refresh token is also in Claude Code's live login: spending it here
        // would leave Claude Code with a dead one.
        guard live.readAccount()?.id != id else { throw AccountError.isActive }
        guard let login = try store.savedLogin(id) else { throw AccountError.noSavedLogin }
        guard forceRenewal || login.isExpired(at: now(), margin: Self.expiryMargin) else { return login }
        guard let refreshToken = login.refreshToken else {
            try? store.setDead(id, true)
            throw AccountError.dead
        }
        switch wait({ [oauth] in await oauth.renew(refreshToken: refreshToken) }) {
        case let .renewed(access, refresh, expiresIn, scopes):
            let renewed = login.renewed(accessToken: access, refreshToken: refresh,
                                        expiresAt: now().addingTimeInterval(expiresIn), scopes: scopes)
            try store.saveLogin(renewed, for: id)
            return renewed
        case .dead:
            try? store.setDead(id, true)
            throw AccountError.dead
        case .transient:
            throw AccountError.renewalFailed
        }
    }

    // MARK: Whose login is live

    static func owner(of login: Login?, saved: [String: Login], profileID: String?, configID: String?) -> LiveOwner {
        guard let login, !login.accessToken.isEmpty || login.refreshToken != nil else { return .nothing }
        // Same refresh token: the same login, not renewed since it was saved.
        if let refresh = login.refreshToken, let match = saved.first(where: { $0.value.refreshToken == refresh }) {
            return .account(match.key)
        }
        if let profileID { return .account(profileID) }
        if let id = login.accountID { return .account(id) }
        if let configID { return .account(configID) }
        return .unknown
    }

    private func savedLogins() -> [String: Login] {
        var result: [String: Login] = [:]
        for account in store.accounts { result[account.id] = try? store.savedLogin(account.id) }
        return result
    }

    /// Asks the profile API only when the live login can't be told offline. Off the queue: network.
    private func prefetchProfile() async -> (data: Data?, profile: Profile?) {
        let data = try? await run { try self.live.readLoginData() }
        guard let data = data ?? nil, let login = Login(data: data) else { return (nil, nil) }
        let saved = (try? await run { self.savedLogins() }) ?? [:]
        let knownOffline = login.refreshToken.map { refresh in saved.values.contains { $0.refreshToken == refresh } } ?? false
        if knownOffline || login.accountID != nil { return (data, nil) }
        return (data, await oauth.profile(accessToken: login.accessToken))
    }

    /// On the queue, under Claude Code's credential locks: saves the live login to the account it
    /// belongs to (adding that account if it is new). Returns the bytes it found, for undo, and whose they are.
    private func saveLiveLoginLocked(prefetched: (data: Data?, profile: Profile?)) throws -> (data: Data?, owner: String?) {
        let data = try live.readLoginData()
        let login = data.flatMap(Login.init(data:))
        let config = live.readAccount()
        // The profile answer is about the bytes it was asked with; not if Claude Code changed them since.
        let profile = data == prefetched.data ? prefetched.profile : nil
        switch Self.owner(of: login, saved: savedLogins(), profileID: profile?.accountID, configID: config?.id) {
        case .nothing:
            return (data, nil)
        case .unknown:
            throw AccountError.unidentifiedLiveLogin
        case .account(let id):
            if store.account(id) == nil {
                if let config, config.id == id {
                    try store.upsert(config)
                } else if let profile, profile.accountID == id,
                          let account = OAuthAccount(json: ["accountUuid": id, "emailAddress": profile.email as Any,
                                                            "organizationUuid": profile.organizationID as Any]) {
                    try store.upsert(account)
                } else {
                    throw AccountError.unidentifiedLiveLogin
                }
            }
            try store.saveLogin(login!, for: id)
            return (data, id)
        }
    }

    // MARK: Switching

    /// Makes `id` the active account (docs/design.md, "Switching").
    func switchTo(_ id: String) async throws {
        // Before the locks: renew the target if needed, and look up the live login's owner if needed.
        _ = try await validLogin(id)
        let prefetched = await prefetchProfile()
        try await run {
            guard let target = self.store.account(id), let targetAccount = target.oauth else { throw AccountError.unknownAccount }
            // Renewed again only if another operation slipped in and it expired meanwhile.
            var login = try self.validLoginLocked(id)
            try self.withLocks(ClaudeLocks.switchLocks(home: self.home)) {
                let previous = try self.saveLiveLoginLocked(prefetched: prefetched)
                // The live login already was the target's (only `oauthAccount` said otherwise): it is
                // newer than the saved one, which it just replaced.
                if previous.owner == id, let current = previous.data.flatMap(Login.init(data:)) { login = current }
                try self.writeLive(login: login, account: targetAccount, undo: previous.data)
            }
        }
    }

    /// Writes the live login, then `oauthAccount`; if the second fails, the first is undone.
    func writeLive(login: Login, account: OAuthAccount, undo previous: Data?) throws {
        do {
            try live.writeLogin(login, keepingMachineKeysOf: previous)
        } catch {
            throw AccountError.io("Claude Code's Keychain item")
        }
        do {
            try live.writeAccount(account)
        } catch {
            if let previous { try? live.restoreLoginData(previous) }
            else { try? live.keychain.delete(service: ClaudePaths.liveService, account: keychainUser) }
            throw AccountError.io("~/.claude.json")
        }
    }

    func withLocks<T>(_ specs: [LockSpec], _ body: () throws -> T) throws -> T {
        let held: HeldLocks
        do { held = try ClaudeLocks.acquire(specs, timeout: lockTimeout) }   // real time: lock dates are real
        catch { throw AccountError.locked("\(error)") }
        defer { held.release() }
        return try body()
    }

    // MARK: Adding

    private var lastBackedUp: Data?

    /// Saves the login Claude Code has now to the account it belongs to, adding the account if it is
    /// new, but only when it changed since the last time. Claude Code renews its login on its own, and
    /// `/login` inside Claude Code replaces it: without this, the saved copy could hold a refresh
    /// token that no longer works. Reading needs no lock: the Keychain write is atomic.
    /// Returns the account it was saved for, or nil if nothing changed or it can't be told whose it is.
    @discardableResult
    func backUpLiveLogin() async -> String? {
        let unchanged = (try? await run { () -> Bool in
            let data = try self.live.readLoginData()
            return data != nil && data == self.lastBackedUp
        }) ?? true
        if unchanged { return nil }
        let prefetched = await prefetchProfile()
        return try? await run {
            let result = try self.saveLiveLoginLocked(prefetched: prefetched)
            self.lastBackedUp = result.data
            return result.owner
        }
    }

    /// Adds what `claude auth login` stored in a temporary config folder (see `SignIn`).
    /// Signing in again to the active account also replaces the live login, so the two never differ.
    func adoptSignIn(login: Login, account: OAuthAccount) async throws {
        try await run {
            try self.store.upsert(account)
            try self.store.saveLogin(login, for: account.id)
            try self.store.setDead(account.id, false)
            if self.live.readAccount()?.id == account.id {
                try self.withLocks(ClaudeLocks.switchLocks(home: self.home)) {
                    let previous = try self.live.readLoginData()
                    try self.writeLive(login: login, account: account, undo: previous)
                }
            }
        }
    }

    func rename(_ id: String, to name: String) async throws { try await run { try self.store.rename(id, to: name) } }
    func move(_ id: String, to position: Int) async throws { try await run { try self.store.move(id, to: position) } }

    func remove(_ id: String) async throws {
        try await run {
            guard self.live.readAccount()?.id != id else { throw AccountError.isActive }
            try self.store.remove(id)
        }
    }
}

private final class ResultBox<T>: @unchecked Sendable { var value: T? }

extension Login {
    /// The account the login belongs to, when Claude Code recorded it in the login itself.
    var accountID: String? {
        ((json["claudeAiOauth"] as? [String: Any])?["accountUuid"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
