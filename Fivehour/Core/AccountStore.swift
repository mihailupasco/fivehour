import Foundation

/// An account the app knows. Its saved login is a Keychain item of the app's own; this is the rest.
struct SavedAccount: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var email: String?
    /// `oauthAccount` as Claude Code wrote it, put back into `~/.claude.json` on a switch.
    var oauthAccount: Data
    /// The refresh token stopped working: sign in again.
    var dead: Bool = false

    init(account: OAuthAccount, name: String? = nil) {
        id = account.id
        email = account.email
        self.name = name ?? Self.defaultName(email: account.email, id: account.id)
        oauthAccount = (try? JSONSerialization.data(withJSONObject: account.json)) ?? Data()
    }

    var oauth: OAuthAccount? {
        OAuthAccount(json: try? JSONSerialization.jsonObject(with: oauthAccount))
    }

    static func defaultName(email: String?, id: String) -> String {
        if let email, let at = email.firstIndex(of: "@"), at > email.startIndex { return String(email[..<at]) }
        return "Account \(id.prefix(4))"
    }
}

/// The account list (a JSON file) and the saved logins (Keychain). Not thread-safe on its own:
/// `AccountService` serializes every use.
final class AccountStore {
    static let loginService = "Fivehour saved login"

    let fileURL: URL
    let keychain: Keychain
    private(set) var accounts: [SavedAccount] = []

    private struct File: Codable {
        var version = 1
        var accounts: [SavedAccount]
    }

    init(fileURL: URL, keychain: Keychain) {
        self.fileURL = fileURL
        self.keychain = keychain
        if let data = try? Data(contentsOf: fileURL), let file = try? JSONDecoder().decode(File.self, from: data) {
            accounts = file.accounts
        }
    }

    var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fivehour/accounts.json")
    }

    func account(_ id: String) -> SavedAccount? { accounts.first { $0.id == id } }

    func savedLogin(_ id: String) throws -> Login? {
        try keychain.read(service: Self.loginService, account: id).flatMap(Login.init(data:))
    }

    /// Saves the account part of `login` (not this Mac's MCP sign-ins) for `id`.
    func saveLogin(_ login: Login, for id: String) throws {
        try keychain.write(service: Self.loginService, account: id, data: LiveStore.accountPart(of: login).data)
        if let index = accounts.firstIndex(where: { $0.id == id }), accounts[index].dead {
            accounts[index].dead = false
            try persist()
        }
    }

    /// Adds the account, or refreshes its `oauthAccount` and email if it is known. Keeps name and order.
    @discardableResult
    func upsert(_ account: OAuthAccount) throws -> SavedAccount {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            let name = accounts[index].name
            let dead = accounts[index].dead
            accounts[index] = SavedAccount(account: account, name: name)
            accounts[index].dead = dead
        } else {
            accounts.append(SavedAccount(account: account))
        }
        try persist()
        return self.account(account.id)!
    }

    func setDead(_ id: String, _ dead: Bool) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }), accounts[index].dead != dead else { return }
        accounts[index].dead = dead
        try persist()
    }

    func rename(_ id: String, to name: String) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[index].name = trimmed.isEmpty ? SavedAccount.defaultName(email: accounts[index].email, id: id) : trimmed
        try persist()
    }

    func move(_ id: String, to position: Int) throws {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let account = accounts.remove(at: index)
        accounts.insert(account, at: max(0, min(position, accounts.count)))
        try persist()
    }

    func remove(_ id: String) throws {
        try keychain.delete(service: Self.loginService, account: id)
        accounts.removeAll { $0.id == id }
        try persist()
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LiveStore.atomicWrite(try encoder.encode(File(accounts: accounts)), to: fileURL)
    }
}
