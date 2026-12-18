import Foundation

enum RenewalResult: Equatable {
    case renewed(accessToken: String, refreshToken: String?, expiresIn: TimeInterval, scopes: [String]?)
    /// The refresh token no longer works (`invalid_grant`): sign in again.
    case dead
    /// Network trouble or a server error: try again later. The token may or may not have been spent.
    case transient
}

struct Profile: Equatable {
    let accountID: String
    let email: String?
    let organizationID: String?
}

/// The two OAuth calls the app makes besides the usage API.
protocol OAuthClient: Sendable {
    func renew(refreshToken: String) async -> RenewalResult
    /// Whose login an access token is; nil when it can't be told.
    func profile(accessToken: String) async -> Profile?
}

struct LiveOAuthClient: OAuthClient {
    private static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    /// Claude Code's own OAuth client.
    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func renew(refreshToken: String) async -> RenewalResult {
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": Self.clientID,
        ])
        guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else {
            return .transient
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if http.statusCode == 200, let access = json?["access_token"] as? String, !access.isEmpty,
           let expiresIn = (json?["expires_in"] as? NSNumber)?.doubleValue {
            let scopes = (json?["scope"] as? String).map { $0.split(separator: " ").map(String.init) }
            return .renewed(accessToken: access, refreshToken: json?["refresh_token"] as? String,
                            expiresIn: expiresIn, scopes: scopes)
        }
        if [400, 401, 403].contains(http.statusCode), json?["error"] as? String == "invalid_grant" { return .dead }
        return .transient
    }

    func profile(accessToken: String) async -> Profile? {
        var request = URLRequest(url: Self.profileURL)
        request.timeoutInterval = 5
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = json["account"] as? [String: Any],
              let id = account["uuid"] as? String, !id.isEmpty
        else { return nil }
        let org = json["organization"] as? [String: Any]
        return Profile(accountID: id, email: account["email"] as? String, organizationID: org?["uuid"] as? String)
    }
}

/// A token is never sent to wherever a redirect points.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
