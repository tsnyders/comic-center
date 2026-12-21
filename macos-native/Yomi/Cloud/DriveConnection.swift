import AuthenticationServices
import Foundation
import Observation
import YomiCore

/// The Google Drive account for backups: connect through the web sheet, disconnect, and a
/// Drive `about.get` check that proves the token works. The credential lives in the Keychain;
/// `GoogleAccount` refreshes access tokens and reports sign-outs back here.
@MainActor @Observable
final class DriveConnection {
    enum Check {
        case checking
        case reachable(DriveUser)
        case failed(String)
    }

    /// Nil until the Keychain has been read.
    private(set) var account: GoogleAccount?
    private(set) var isSignedIn = false
    /// From the id_token at sign-in; the Drive check fills it in when Google left it out.
    private(set) var email: String?
    private(set) var isConnecting = false
    private(set) var check: Check?
    /// Why Connect or the Keychain failed; Settings shows it as an alert.
    var error: String?

    var canConnect: Bool { account != nil && !isConnecting }
    /// Drive for backups, nil when not connected.
    var client: DriveClient? { isSignedIn ? account.map(DriveClient.init(account:)) : nil }

    init() {
        Task { await restore() }
    }

    /// Reads the Keychain off the main thread (macOS may ask first) and builds the account.
    private func restore() async {
        let loaded = await Self.loadCredential()
        let credential: GoogleCredential?
        switch loaded {
        case .success(let saved): credential = saved
        case .failure(let failure):
            credential = nil
            error = failure.localizedDescription
        }
        account = GoogleAccount(credential: credential, save: { [weak self] (credential: GoogleCredential?) in
            DriveKeychain.save(credential)
            Task { @MainActor in self?.credentialChanged(credential) }
        })
        credentialChanged(credential)
    }

    @concurrent
    nonisolated private static func loadCredential() async -> Result<GoogleCredential?, any Error> {
        Result { try DriveKeychain.load() }
    }

    private func credentialChanged(_ credential: GoogleCredential?) {
        isSignedIn = credential != nil
        email = credential?.email ?? (isSignedIn ? email : nil)
        if !isSignedIn { check = nil }
    }

    /// Opens Google's sign-in sheet, trades the code for tokens, then checks Drive.
    func connect() {
        guard let account, !isConnecting else { return }
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                let oauth = account.oauth
                let request = oauth.signInRequest()
                let callback = try await WebSignIn.run(request.url, callbackScheme: oauth.redirectScheme)
                let credential = try await account.finishSignIn(callback: callback, request: request)
                credentialChanged(credential)
                await checkDrive()
            } catch let failure as ASWebAuthenticationSessionError where failure.code == .canceledLogin {
                // Closed the sheet: nothing to report.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Forgets the account at once; the revoke at Google runs behind it.
    func disconnect() {
        guard let account else { return }
        credentialChanged(nil)
        Task { await account.signOut() }
    }

    /// One Drive `about.get?fields=user`, shown in Settings.
    func checkDrive() async {
        guard let account, isSignedIn else { return }
        check = .checking
        do {
            let user = try await DriveClient(account: account).user()
            if email == nil { email = user.emailAddress }
            check = .reachable(user)
        } catch {
            check = isSignedIn ? .failed(error.localizedDescription) : nil
        }
    }
}
