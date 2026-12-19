import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Google sign-in for Drive backups: OAuth 2 for installed apps with PKCE, no client secret.
/// The app opens `SignInRequest.url` in the system web sheet, then hands the callback to
/// `GoogleAccount.finishSignIn`. Everything here runs on Linux; the web sheet and the
/// Keychain stay in the app.

/// Errors from Google's sign-in and Drive endpoints.
public enum GoogleError: Error, Equatable, LocalizedError {
    /// No refresh token, or Google no longer accepts it (`invalid_grant`): sign in again.
    case signedOut
    /// The callback's state did not match or it had no code.
    case callbackInvalid
    /// Google sent the user back with an error, e.g. `access_denied`.
    case denied(String)
    /// The user unticked Drive access on the consent screen.
    case driveNotGranted
    /// A 2xx answer without the fields we need.
    case incompleteResponse
    case server(status: Int, code: String?, message: String?)

    public var errorDescription: String? {
        switch self {
        case .signedOut: "You’re signed out of Google Drive. Connect it again."
        case .callbackInvalid: "Google’s sign-in answer didn’t match this request. Try again."
        case .denied(let code): code == "access_denied" ? "Google Drive access wasn’t allowed." : "Google sign-in failed (\(code))."
        case .driveNotGranted: "Yomi needs the Google Drive permission. Connect again and leave it ticked."
        case .incompleteResponse: "Google’s answer was incomplete. Try again."
        case .server(let status, let code, let message):
            "Google answered \(status)\(code.map { " (\($0))" } ?? "")\(message.map { ": \($0)" } ?? "")"
        }
    }
}

/// RFC 7636 proof key: the verifier stays here, the S256 challenge goes in the sign-in URL.
public struct PKCE: Sendable, Equatable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// 32 random bytes as base64url: a 43-character verifier from the unreserved set.
    public static func random() -> PKCE { PKCE(verifier: base64URL(randomBytes(32))) }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// One sign-in attempt: open `url`, keep `pkce` and `state` for the callback.
public struct SignInRequest: Sendable {
    public let url: URL
    public let pkce: PKCE
    public let state: String
}

/// Access and refresh tokens from Google's token endpoint.
public struct GoogleTokens: Sendable, Equatable {
    public var accessToken: String
    public var expiresAt: Date
    public var refreshToken: String?
    /// From the id_token, when `openid email` was granted.
    public var email: String?
    /// The granted scopes; nil when Google left the field out (refreshes).
    public var scopes: [String]?
}

/// What survives a restart (the app keeps it in the Keychain).
public struct GoogleCredential: Codable, Sendable, Equatable {
    public var refreshToken: String
    public var email: String?

    public init(refreshToken: String, email: String?) {
        self.refreshToken = refreshToken
        self.email = email
    }
}

/// The OAuth client: an iOS-type client, so no secret, and its reversed ID is the redirect scheme.
public struct GoogleOAuth: Sendable {
    public static let driveFileScope = "https://www.googleapis.com/auth/drive.file"
    /// Yomi's client (GCP project gen-lang-client-0680630094). The only place the ID lives.
    public static let yomi = GoogleOAuth(
        clientID: "860766325005-d1v9k28impm60afo365nvpeolsfi5n6r.apps.googleusercontent.com")

    static let authorizeURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeURL = URL(string: "https://oauth2.googleapis.com/revoke")!

    public let clientID: String
    public let scopes: [String]

    public init(clientID: String, scopes: [String] = ["openid", "email", GoogleOAuth.driveFileScope]) {
        self.clientID = clientID
        self.scopes = scopes
    }

    /// `com.googleusercontent.apps.<id>`: the client ID's parts reversed.
    public var redirectScheme: String { clientID.split(separator: ".").reversed().joined(separator: ".") }
    public var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    /// A fresh PKCE pair and state, and the URL for the web sheet.
    public func signInRequest() -> SignInRequest {
        let pkce = PKCE.random()
        let state = PKCE.base64URL(PKCE.randomBytes(16))
        return SignInRequest(url: authorizationURL(pkce: pkce, state: state), pkce: pkce, state: state)
    }

    func authorizationURL(pkce: PKCE, state: String) -> URL {
        var components = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    /// The authorization code from the web sheet's callback URL.
    func code(fromCallback url: URL, state: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard url.scheme == redirectScheme, value("state") == state else { throw GoogleError.callbackInvalid }
        if let error = value("error") { throw GoogleError.denied(error) }
        guard let code = value("code"), !code.isEmpty else { throw GoogleError.callbackInvalid }
        return code
    }

    func tokenRequest(code: String, verifier: String) -> URLRequest {
        Self.form(Self.tokenURL, [
            ("grant_type", "authorization_code"), ("code", code), ("code_verifier", verifier),
            ("client_id", clientID), ("redirect_uri", redirectURI),
        ])
    }

    func refreshRequest(refreshToken: String) -> URLRequest {
        Self.form(Self.tokenURL, [
            ("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", clientID),
        ])
    }

    func revokeRequest(token: String) -> URLRequest { Self.form(Self.revokeURL, [("token", token)]) }

    /// Parses a token endpoint answer. `invalid_grant` (revoked, expired or reused) means signed out.
    static func parseTokens(_ data: Data, status: Int, now: Date) throws -> GoogleTokens {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard (200..<300).contains(status) else {
            let error = try? decoder.decode(OAuthErrorBody.self, from: data)
            if error?.error == "invalid_grant" { throw GoogleError.signedOut }
            throw GoogleError.server(status: status, code: error?.error, message: error?.errorDescription)
        }
        guard let body = try? decoder.decode(TokenBody.self, from: data) else { throw GoogleError.incompleteResponse }
        return GoogleTokens(
            accessToken: body.accessToken,
            expiresAt: now.addingTimeInterval(TimeInterval(body.expiresIn)),
            refreshToken: body.refreshToken,
            email: body.idToken.flatMap(email(fromIDToken:)),
            scopes: body.scope.map { $0.split(separator: " ").map(String.init) })
    }

    /// The `email` claim of a JWT. Not verified: it came straight from Google's token endpoint over TLS.
    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    /// A form-encoded POST (RFC 6749 §4.1.3); only unreserved characters stay unescaped.
    static func form(_ url: URL, _ fields: [(String, String)]) -> URLRequest {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
        return request
    }

    private struct TokenBody: Decodable {
        let accessToken: String
        let expiresIn: Int
        let refreshToken: String?
        let idToken: String?
        let scope: String?
    }

    private struct OAuthErrorBody: Decodable {
        let error: String
        let errorDescription: String?
    }
}

/// The signed-in Google account: hands out access tokens, refreshing them a minute before
/// they expire, and signs requests. `save` gets the credential whenever it changes (nil when
/// signed out); the app writes it to the Keychain.
public actor GoogleAccount {
    /// How long before expiry an access token is refreshed.
    static let refreshMargin: TimeInterval = 60

    public nonisolated let oauth: GoogleOAuth
    public private(set) var credential: GoogleCredential?
    private var access: (token: String, expiresAt: Date)?
    private var refreshing: Task<String, any Error>?
    private let save: @Sendable (GoogleCredential?) -> Void
    private let transport: HTTPClient.Transport
    private let now: @Sendable () -> Date

    public init(
        oauth: GoogleOAuth = .yomi, credential: GoogleCredential?,
        save: @escaping @Sendable (GoogleCredential?) -> Void,
        transport: @escaping HTTPClient.Transport = HTTPClient.transport(.shared),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.oauth = oauth
        self.credential = credential
        self.save = save
        self.transport = transport
        self.now = now
    }

    /// Trades the web sheet's callback for tokens and saves the credential.
    @discardableResult
    public func finishSignIn(callback: URL, request: SignInRequest) async throws -> GoogleCredential {
        let code = try oauth.code(fromCallback: callback, state: request.state)
        let (data, response) = try await transport(oauth.tokenRequest(code: code, verifier: request.pkce.verifier))
        let tokens = try GoogleOAuth.parseTokens(data, status: response.statusCode, now: now())
        guard let refreshToken = tokens.refreshToken else { throw GoogleError.incompleteResponse }
        if let scopes = tokens.scopes, !scopes.contains(GoogleOAuth.driveFileScope) {
            _ = try? await transport(oauth.revokeRequest(token: refreshToken))
            throw GoogleError.driveNotGranted
        }
        let credential = GoogleCredential(refreshToken: refreshToken, email: tokens.email)
        self.credential = credential
        access = (tokens.accessToken, tokens.expiresAt)
        save(credential)
        return credential
    }

    /// A valid access token, refreshed when it is within `refreshMargin` of expiry.
    /// Throws `GoogleError.signedOut` when there is no account or Google revoked it.
    public func accessToken() async throws -> String {
        if let access, access.expiresAt.timeIntervalSince(now()) > Self.refreshMargin { return access.token }
        if let refreshing { return try await refreshing.value }
        guard let refreshToken = credential?.refreshToken else { throw GoogleError.signedOut }
        let task = Task { try await refresh(refreshToken) }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh(_ refreshToken: String) async throws -> String {
        let (data, response) = try await transport(oauth.refreshRequest(refreshToken: refreshToken))
        let tokens: GoogleTokens
        do {
            tokens = try GoogleOAuth.parseTokens(data, status: response.statusCode, now: now())
        } catch GoogleError.signedOut {
            if credential?.refreshToken == refreshToken { clear() }
            throw GoogleError.signedOut
        }
        // Signed out (or in again) while this refresh was running: drop its answer.
        guard var credential, credential.refreshToken == refreshToken else { throw GoogleError.signedOut }
        access = (tokens.accessToken, tokens.expiresAt)
        if let rotated = tokens.refreshToken, rotated != refreshToken {
            credential.refreshToken = rotated
            self.credential = credential
            save(credential)
        }
        return tokens.accessToken
    }

    /// Sends `request` with the bearer token. A 401 refreshes once and retries.
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard response.statusCode == 401 else { return (data, response) }
        access = nil
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        return try await transport(request)
    }

    /// Forgets the account here, then revokes the grant at Google (best effort: offline still signs out).
    public func signOut() async {
        let token = credential?.refreshToken
        clear()
        if let token { _ = try? await transport(oauth.revokeRequest(token: token)) }
    }

    private func clear() {
        credential = nil
        access = nil
        refreshing?.cancel()
        refreshing = nil
        save(nil)
    }
}

/// The Drive account behind the token (Drive v3 `about.get?fields=user`).
public struct DriveUser: Sendable, Equatable, Decodable {
    public let displayName: String?
    public let emailAddress: String?
}

public enum GoogleDrive {
    static let baseURL = URL(string: "https://www.googleapis.com/drive/v3/")!

    public static func user(_ account: GoogleAccount) async throws -> DriveUser {
        var components = URLComponents(url: baseURL.appending(path: "about"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "fields", value: "user")]
        let (data, response) = try await account.send(URLRequest(url: components.url!))
        try check(data, response)
        guard let about = try? JSONDecoder().decode(About.self, from: data) else { throw GoogleError.incompleteResponse }
        return about.user
    }

    /// Throws `GoogleError.server` with Drive's error message for a non-2xx answer.
    static func check(_ data: Data, _ response: HTTPURLResponse) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        if response.statusCode == 401 { throw GoogleError.signedOut }
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        throw GoogleError.server(
            status: response.statusCode, code: body?.error.errors?.first?.reason, message: body?.error.message)
    }

    private struct About: Decodable { let user: DriveUser }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable {
            struct Reason: Decodable { let reason: String? }
            let message: String?
            let errors: [Reason]?
        }
        let error: Detail
    }
}
