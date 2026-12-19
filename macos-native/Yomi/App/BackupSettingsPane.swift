import SwiftUI
import YomiCore

/// Backups: the Google Drive account that backups go to. Connect opens Google's sign-in
/// sheet; once connected, a Drive check shows the token works.
struct BackupSettingsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let drive = model.drive
        SettingsPane {
            LabeledContent("Google Drive:") {
                VStack(alignment: .leading, spacing: 6) {
                    if drive.isSignedIn {
                        Text("Signed in as \(drive.email ?? "your Google account")")
                            .textSelection(.enabled)
                        DriveCheckLine(check: drive.check)
                        HStack(spacing: 12) {
                            Button("Check Again") { Task { await drive.checkDrive() } }
                                .disabled(isChecking(drive.check))
                            Button("Disconnect", role: .destructive, action: drive.disconnect)
                        }
                    } else {
                        Button(drive.isConnecting ? "Connecting…" : "Connect Google Drive…", action: drive.connect)
                            .disabled(!drive.canConnect)
                        SettingsCaption("Backups go to a “Yomi Backups” folder. Yomi can only see the files it makes in your Drive.")
                    }
                }
            }
        }
        .task(id: drive.isSignedIn) {
            if drive.isSignedIn, drive.check == nil { await drive.checkDrive() }
        }
        .alert("Couldn’t connect Google Drive", isPresented: Binding(get: { drive.error != nil }, set: { if !$0 { drive.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(drive.error ?? "")
        }
    }

    private func isChecking(_ check: DriveConnection.Check?) -> Bool {
        if case .checking = check { true } else { false }
    }
}

/// The Drive check's result under the account line.
private struct DriveCheckLine: View {
    let check: DriveConnection.Check?

    var body: some View {
        switch check {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                SettingsCaption("Checking Google Drive…")
            }
        case .reachable(let user):
            Label {
                SettingsCaption("Google Drive answered for \(user.displayName ?? user.emailAddress ?? "this account").")
            } icon: {
                Image(YomiIcon.check).foregroundStyle(YomiTheme.Palette.signal.color)
            }
        case .failed(let message):
            Text(message)
                .yomiText(YomiTheme.labelSm)
                .foregroundStyle(YomiTheme.Palette.warning.color)
                .fixedSize(horizontal: false, vertical: true)
        case nil:
            SettingsCaption("Not checked yet.")
        }
    }
}
