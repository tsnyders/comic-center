import Foundation
import os
import Security
import YomiCore

private let keychainLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "keychain")

/// The Google Drive credential (refresh token and email) in the login Keychain. This is the
/// legacy file-based keychain (no kSecUseDataProtectionKeychain), so it needs no entitlement
/// or team ID; macOS asks before a differently signed build reads it.
enum DriveKeychain {
    struct AccessDenied: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Yomi couldn’t read its Google Drive sign-in from the Keychain (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))."
        }
    }

    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.comiccenter.yomi.mac.google-drive",
            kSecAttrAccount as String: "google",
        ]
    }

    /// The saved credential, nil when there is none. Throws when the Keychain refuses (the user
    /// clicked Deny) so the app does not mistake that for signed out.
    static func load() throws -> GoogleCredential? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AccessDenied(status: status) }
        return try? JSONDecoder().decode(GoogleCredential.self, from: data)
    }

    /// Writes `credential`, or deletes the item for nil (signed out).
    static func save(_ credential: GoogleCredential?) {
        guard let credential else {
            let status = SecItemDelete(item as CFDictionary)
            if status != errSecSuccess, status != errSecItemNotFound { keychainLog.error("Keychain delete failed: \(status)") }
            return
        }
        guard let data = try? JSONEncoder().encode(credential) else { return }
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = item
            new[kSecValueData as String] = data
            new[kSecAttrLabel as String] = "Yomi Google Drive"
            status = SecItemAdd(new as CFDictionary, nil)
        }
        if status != errSecSuccess { keychainLog.error("Keychain save failed: \(status)") }
    }
}
