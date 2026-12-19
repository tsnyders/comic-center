import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

/// Answers each request with the next scripted (status, JSON) and records requests and saves.
private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Int, String)]
    private var log: [URLRequest] = []
    private var saved: [GoogleCredential?] = []
    private var clock: Date

    init(_ answers: [(Int, String)], now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.answers = answers
        clock = now
    }

    var requests: [URLRequest] { lock.withLock { log } }
    var saves: [GoogleCredential?] { lock.withLock { saved } }
    var now: Date { lock.withLock { clock } }
    func advance(_ seconds: TimeInterval) { lock.withLock { clock += seconds } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = try lock.withLock { () throws -> (Int, String) in
            log.append(request)
            guard !answers.isEmpty else { throw URLError(.notConnectedToInternet) }
            return answers.removeFirst()
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func account(_ credential: GoogleCredential? = nil) -> GoogleAccount {
        GoogleAccount(
            credential: credential,
            save: { (credential: GoogleCredential?) in self.lock.withLock { self.saved.append(credential) } },
            transport: { (request: URLRequest) in try await self.send(request) },
            now: { self.now })
    }
}

/// Decoded fields of a form-encoded body.
private func form(_ request: URLRequest) -> [String: String] {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var components = URLComponents()
    components.percentEncodedQuery = body
    var fields: [String: String] = [:]
    for item in components.queryItems ?? [] { fields[item.name] = item.value ?? "" }
    return fields
}

/// An unsigned JWT with `claims` as its payload.
private func idToken(_ claims: String) -> String {
    "eyJhbGciOiJSUzI1NiJ9." + PKCE.base64URL(Data(claims.utf8)) + ".sig"
}

private let drive = GoogleOAuth.driveFileScope

private func tokenJSON(access: String, refresh: String? = "1//refresh", expires: Int = 3599, scope: String? = nil, email: String? = nil) -> String {
    var fields = ["\"access_token\":\"\(access)\"", "\"expires_in\":\(expires)", "\"token_type\":\"Bearer\""]
    if let refresh { fields.append("\"refresh_token\":\"\(refresh)\"") }
    if let scope { fields.append("\"scope\":\"\(scope)\"") }
    if let email { fields.append("\"id_token\":\"\(idToken("{\"email\":\"\(email)\",\"sub\":\"1\"}"))\"") }
    return "{" + fields.joined(separator: ",") + "}"
}

/// Signs `script`'s account in with a token that expires in an hour.
private func signedIn(_ script: Script) async throws -> GoogleAccount {
    let account = script.account()
    let request = GoogleOAuth.yomi.signInRequest()
    let callback = URL(string: "\(GoogleOAuth.yomi.redirectURI)?state=\(request.state)&code=4/abc")!
    try await account.finishSignIn(callback: callback, request: request)
    return account
}

@Suite struct GoogleAuthTests {
    @Test func pkceMatchesRFC7636Vector() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func randomPKCEUsesTheUnreservedSet() {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let first = PKCE.random()
        #expect((43...128).contains(first.verifier.count))
        #expect(first.verifier.allSatisfy { (character: Character) in unreserved.contains(character) })
        #expect(first.challenge.count == 43)
        #expect(first.challenge == PKCE(verifier: first.verifier).challenge)
        #expect(PKCE.random().verifier != first.verifier)
    }

    @Test func redirectIsTheReversedClientID() {
        #expect(GoogleOAuth.yomi.redirectScheme == "com.googleusercontent.apps.860766325005-d1v9k28impm60afo365nvpeolsfi5n6r")
        #expect(GoogleOAuth.yomi.redirectURI == "com.googleusercontent.apps.860766325005-d1v9k28impm60afo365nvpeolsfi5n6r:/oauth2redirect")
    }

    @Test func authorizationURLCarriesEveryParameter() {
        let request = GoogleOAuth.yomi.signInRequest()
        let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!
        #expect(components.scheme == "https")
        #expect(components.host == "accounts.google.com")
        #expect(components.path == "/o/oauth2/v2/auth")
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value }
        #expect(query == [
            "client_id": GoogleOAuth.yomi.clientID,
            "redirect_uri": GoogleOAuth.yomi.redirectURI,
            "response_type": "code",
            "scope": "openid email \(drive)",
            "code_challenge": request.pkce.challenge,
            "code_challenge_method": "S256",
            "state": request.state,
        ])
        #expect(request.state.count >= 16)
    }

    @Test func callbackNeedsTheMatchingState() throws {
        let oauth = GoogleOAuth.yomi
        let base = oauth.redirectURI
        #expect(try oauth.code(fromCallback: URL(string: "\(base)?state=s1&code=4/xyz")!, state: "s1") == "4/xyz")
        #expect(throws: GoogleError.callbackInvalid) {
            try oauth.code(fromCallback: URL(string: "\(base)?state=other&code=4/xyz")!, state: "s1")
        }
        #expect(throws: GoogleError.callbackInvalid) {
            try oauth.code(fromCallback: URL(string: "evil:/oauth2redirect?state=s1&code=4/xyz")!, state: "s1")
        }
        #expect(throws: GoogleError.denied("access_denied")) {
            try oauth.code(fromCallback: URL(string: "\(base)?state=s1&error=access_denied")!, state: "s1")
        }
    }

    @Test func tokenResponseParses() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let json = tokenJSON(access: "ya29.a", scope: "openid \(drive) https://www.googleapis.com/auth/userinfo.email", email: "reader@example.com")
        let tokens = try GoogleOAuth.parseTokens(Data(json.utf8), status: 200, now: now)
        #expect(tokens.accessToken == "ya29.a")
        #expect(tokens.refreshToken == "1//refresh")
        #expect(tokens.expiresAt == now.addingTimeInterval(3599))
        #expect(tokens.email == "reader@example.com")
        #expect(tokens.scopes?.contains(drive) == true)
        #expect(throws: GoogleError.incompleteResponse) {
            try GoogleOAuth.parseTokens(Data("{\"token_type\":\"Bearer\"}".utf8), status: 200, now: now)
        }
        #expect(throws: GoogleError.server(status: 400, code: "invalid_request", message: "Missing code verifier.")) {
            try GoogleOAuth.parseTokens(
                Data("{\"error\":\"invalid_request\",\"error_description\":\"Missing code verifier.\"}".utf8), status: 400, now: now)
        }
    }

    @Test func signInExchangesTheCodeWithoutASecret() async throws {
        let script = Script([(200, tokenJSON(access: "ya29.a", scope: "openid email \(drive)", email: "reader@example.com"))])
        let account = try await signedIn(script)

        let exchange = try #require(script.requests.first)
        #expect(exchange.url == GoogleOAuth.tokenURL)
        #expect(exchange.httpMethod == "POST")
        #expect(exchange.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let fields = form(exchange)
        #expect(fields["grant_type"] == "authorization_code")
        #expect(fields["code"] == "4/abc")
        #expect(fields["client_id"] == GoogleOAuth.yomi.clientID)
        #expect(fields["redirect_uri"] == GoogleOAuth.yomi.redirectURI)
        #expect(fields["code_verifier"]?.count == 43)
        #expect(fields["client_secret"] == nil)

        let saved = GoogleCredential(refreshToken: "1//refresh", email: "reader@example.com")
        #expect(script.saves == [saved])
        #expect(await account.credential == saved)
        // The fresh access token is used without another request.
        #expect(try await account.accessToken() == "ya29.a")
        #expect(script.requests.count == 1)
    }

    @Test func signInWithoutDriveScopeFails() async throws {
        let script = Script([(200, tokenJSON(access: "ya29.a", scope: "openid email")), (200, "")])
        await #expect(throws: GoogleError.driveNotGranted) { _ = try await signedIn(script) }
        #expect(script.requests.last?.url == GoogleOAuth.revokeURL)
        #expect(script.saves.isEmpty)
    }

    @Test func accessTokenRefreshesBeforeExpiry() async throws {
        let script = Script([
            (200, tokenJSON(access: "ya29.a", scope: drive)),
            (200, tokenJSON(access: "ya29.b", refresh: nil)),
        ])
        let account = try await signedIn(script)
        script.advance(3599 - 61)
        #expect(try await account.accessToken() == "ya29.a")
        #expect(script.requests.count == 1)

        script.advance(2)  // now within a minute of expiry
        #expect(try await account.accessToken() == "ya29.b")
        let refresh = try #require(script.requests.last)
        #expect(form(refresh) == ["grant_type": "refresh_token", "refresh_token": "1//refresh", "client_id": GoogleOAuth.yomi.clientID])
        #expect(try await account.accessToken() == "ya29.b")
        #expect(script.requests.count == 2)
        #expect(script.saves.count == 1)  // no rotation, nothing new to save
    }

    @Test func restoredCredentialRefreshesFirstAndSavesRotation() async throws {
        let script = Script([(200, tokenJSON(access: "ya29.c", refresh: "1//rotated"))])
        let account = script.account(GoogleCredential(refreshToken: "1//old", email: "reader@example.com"))
        #expect(try await account.accessToken() == "ya29.c")
        #expect(form(script.requests[0])["refresh_token"] == "1//old")
        #expect(script.saves == [GoogleCredential(refreshToken: "1//rotated", email: "reader@example.com")])
    }

    @Test func invalidGrantSignsOut() async throws {
        let script = Script([(400, "{\"error\":\"invalid_grant\",\"error_description\":\"Token has been expired or revoked.\"}")])
        let account = script.account(GoogleCredential(refreshToken: "1//revoked", email: nil))
        await #expect(throws: GoogleError.signedOut) { _ = try await account.accessToken() }
        #expect(await account.credential == nil)
        #expect(script.saves == [nil])
        // Signed out now: no further requests.
        await #expect(throws: GoogleError.signedOut) { _ = try await account.accessToken() }
        #expect(script.requests.count == 1)
    }

    @Test func signOutRevokesAndClears() async throws {
        let script = Script([(200, tokenJSON(access: "ya29.a", scope: drive)), (200, "{}")])
        let account = try await signedIn(script)
        await account.signOut()
        let revoke = try #require(script.requests.last)
        #expect(revoke.url == GoogleOAuth.revokeURL)
        #expect(form(revoke) == ["token": "1//refresh"])
        #expect(await account.credential == nil)
        #expect(script.saves.last == .some(nil))
        await #expect(throws: GoogleError.signedOut) { _ = try await account.accessToken() }
    }

    @Test func driveAboutSendsTheBearerAndRetriesA401() async throws {
        let script = Script([
            (200, tokenJSON(access: "ya29.a", scope: drive)),
            (401, "{\"error\":{\"code\":401,\"message\":\"Invalid Credentials\"}}"),
            (200, tokenJSON(access: "ya29.b", refresh: nil)),
            (200, "{\"user\":{\"kind\":\"drive#user\",\"displayName\":\"Reader\",\"emailAddress\":\"reader@example.com\",\"me\":true}}"),
        ])
        let account = try await signedIn(script)
        let user = try await GoogleDrive.user(account)
        #expect(user == DriveUser(displayName: "Reader", emailAddress: "reader@example.com"))
        let requests = script.requests
        #expect(requests[1].url?.absoluteString == "https://www.googleapis.com/drive/v3/about?fields=user")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer ya29.a")
        #expect(requests[3].value(forHTTPHeaderField: "Authorization") == "Bearer ya29.b")
    }

    @Test func driveErrorsCarryTheirReason() async throws {
        let script = Script([
            (200, tokenJSON(access: "ya29.a", scope: drive)),
            (403, "{\"error\":{\"code\":403,\"message\":\"Drive API has not been used\",\"errors\":[{\"reason\":\"accessNotConfigured\"}]}}"),
        ])
        let account = try await signedIn(script)
        await #expect(throws: GoogleError.server(status: 403, code: "accessNotConfigured", message: "Drive API has not been used")) {
            _ = try await GoogleDrive.user(account)
        }
    }
}
