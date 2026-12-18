import Foundation

/// One account's login as Claude Code stores it: `{"claudeAiOauth": {accessToken, refreshToken,
/// expiresAt (ms), scopes, …}}`. Kept as the whole JSON object so keys this app doesn't know
/// survive a round trip into Claude Code's Keychain item.
struct Login: Equatable {
    private(set) var json: [String: Any]

    init?(data: Data) {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let access = oauth["accessToken"] as? String, !access.isEmpty
        else { return nil }
        self.json = json
    }

    init(json: [String: Any]) { self.json = json }

    private var oauth: [String: Any] { json["claudeAiOauth"] as? [String: Any] ?? [:] }

    var accessToken: String { oauth["accessToken"] as? String ?? "" }
    var refreshToken: String? { (oauth["refreshToken"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    /// Missing means it doesn't expire (a long-lived token).
    var expiresAt: Date? { (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }

    func isExpired(at now: Date, margin: TimeInterval = 0) -> Bool {
        expiresAt.map { $0 <= now.addingTimeInterval(margin) } ?? false
    }

    var data: Data {
        (try? JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes])) ?? Data()
    }

    /// This login after a renewal: new tokens and expiry, everything else kept.
    func renewed(accessToken: String, refreshToken: String?, expiresAt: Date, scopes: [String]?) -> Login {
        var oauth = self.oauth
        oauth["accessToken"] = accessToken
        if let refreshToken { oauth["refreshToken"] = refreshToken }
        oauth["expiresAt"] = NSNumber(value: Int64((expiresAt.timeIntervalSince1970 * 1000).rounded()))
        if let scopes { oauth["scopes"] = scopes }
        var json = self.json
        json["claudeAiOauth"] = oauth
        return Login(json: json)
    }

    static func == (a: Login, b: Login) -> Bool {
        NSDictionary(dictionary: a.json).isEqual(to: b.json)
    }
}

/// The `oauthAccount` section of `.claude.json`: who the login belongs to.
struct OAuthAccount: Equatable {
    private(set) var json: [String: Any]

    init?(json: Any?) {
        guard let json = json as? [String: Any], let id = json["accountUuid"] as? String, !id.isEmpty else { return nil }
        self.json = json
    }

    var id: String { json["accountUuid"] as? String ?? "" }
    var email: String? { json["emailAddress"] as? String }

    static func == (a: OAuthAccount, b: OAuthAccount) -> Bool {
        NSDictionary(dictionary: a.json).isEqual(to: b.json)
    }
}
