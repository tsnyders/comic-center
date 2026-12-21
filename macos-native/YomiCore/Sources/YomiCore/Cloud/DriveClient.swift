import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Drive v3 errors beyond signing in (a 401 that survives a refresh is `GoogleError.signedOut`).
public enum DriveError: Error, Equatable, LocalizedError {
    case quotaExceeded
    case rateLimited
    case forbidden(String?)
    case notFound
    case server(status: Int, message: String?)

    public var errorDescription: String? {
        switch self {
        case .quotaExceeded: "Your Google Drive is full. Free up space, then back up again."
        case .rateLimited: "Google Drive is busy. Try again in a minute."
        case .forbidden(let message): "Google Drive refused the request\(message.map { ": \($0)" } ?? ".")"
        case .notFound: "That file is no longer in Google Drive."
        case .server(let status, let message): "Google Drive answered \(status)\(message.map { ": \($0)" } ?? ".")"
        }
    }
}

/// A file in the backups or sync folder.
public struct DriveFile: Sendable, Equatable {
    public let id: String
    public let name: String
    public let size: Int64
    public let createdTime: Date?
    /// Only the sync listing asks for it.
    public var modifiedTime: Date? = nil
}

/// The Drive account behind the token (`about.get?fields=user`).
public struct DriveUser: Sendable, Equatable, Decodable {
    public let displayName: String?
    public let emailAddress: String?
}

/// Backups in Drive, the way the Android app does them (lib/core/services/google_drive_service.dart):
/// scope drive.file, one "Yomi Backups" folder in My Drive (the first match when there are
/// several), files uploaded under the local name as application/json, never pruned.
/// Both apps' clients are in one Google project, so each sees the other's files.
public struct DriveClient: Sendable {
    public static let folderName = "Yomi Backups"
    static let folderType = "application/vnd.google-apps.folder"
    static let apiURL = URL(string: "https://www.googleapis.com/drive/v3/")!
    static let uploadURL = URL(string: "https://www.googleapis.com/upload/drive/v3/files")!

    let account: GoogleAccount

    public init(account: GoogleAccount) { self.account = account }

    public func user() async throws -> DriveUser {
        let data = try await send(get("about", ["fields": "user"]))
        return try decode(About.self, data).user
    }

    /// The ID of the folder `name` ("Yomi Backups" or "Yomi Sync"), created in My Drive when there is none.
    public func findOrCreateFolder(named name: String = DriveClient.folderName) async throws -> String {
        let query = "name='\(name)' and mimeType='\(Self.folderType)' and trashed=false"
        let found = try await send(get("files", ["q": query, "spaces": "drive", "fields": "files(id)"]))
        if let id = try decode(Listing.self, found).files.first?.id { return id }
        var request = URLRequest(url: Self.url(Self.apiURL.appending(path: "files"), ["fields": "id"]))
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Self.json(["name": name, "mimeType": Self.folderType])
        let created = try await send(request)
        return try decode(Created.self, created).id
    }

    /// Uploads `data` as `name` into the backups folder in one multipart request; returns its ID.
    @discardableResult
    public func upload(_ data: Data, name: String) async throws -> String {
        try await create(data, name: name, folder: findOrCreateFolder())
    }

    /// Uploads `data` as a new file `name` in `folder` in one multipart request; returns its ID.
    public func create(_ data: Data, name: String, folder: String) async throws -> String {
        let request = try Self.uploadRequest(data, name: name, folder: folder, boundary: Self.boundary(avoiding: data))
        let created = try await send(request)
        return try decode(Created.self, created).id
    }

    /// The backups folder's files, newest first.
    public func list() async throws -> [DriveFile] {
        let folder = try await findOrCreateFolder()
        let data = try await send(get("files", [
            "q": "'\(folder)' in parents and trashed=false",
            "orderBy": "createdTime desc",
            "fields": "files(id,name,size,createdTime)",
        ]))
        return try decode(Listing.self, data).files.map { (file: Listing.Item) in
            DriveFile(
                id: file.id, name: file.name ?? "backup.json", size: file.size.flatMap { Int64($0) } ?? 0,
                createdTime: file.createdTime.flatMap(Self.date))
        }
    }

    /// Every file in `folder` with its last change (the sync listing).
    public func files(in folder: String) async throws -> [DriveFile] {
        let data = try await send(get("files", [
            "q": "'\(folder)' in parents and trashed=false",
            "fields": "files(id,name,modifiedTime)",
        ]))
        return try decode(Listing.self, data).files.map { (file: Listing.Item) in
            DriveFile(
                id: file.id, name: file.name ?? "", size: 0, createdTime: nil,
                modifiedTime: file.modifiedTime.flatMap(Self.date))
        }
    }

    /// Replaces the contents of file `id` with `data` (JSON). A file deleted in Drive throws `DriveError.notFound`.
    public func update(_ id: String, data: Data) async throws {
        var request = URLRequest(url: Self.url(Self.uploadURL.appending(path: id), ["uploadType": "media"]))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        _ = try await send(request)
    }

    /// A backup's bytes, ready for `BackupImportFlow.fileLoaded`.
    public func download(_ id: String) async throws -> Data {
        try await send(get("files/\(id)", ["alt": "media"]))
    }

    // MARK: Requests

    static func uploadRequest(_ data: Data, name: String, folder: String, boundary: String) throws -> URLRequest {
        var body = Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        body += try json(["name": name, "parents": [folder]])
        body += Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        var request = URLRequest(url: url(uploadURL, ["uploadType": "multipart", "fields": "id"]))
        request.httpMethod = "POST"
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// A random boundary that does not occur in `data`.
    static func boundary(avoiding data: Data) -> String {
        while true {
            let boundary = "yomi-" + UUID().uuidString
            if data.range(of: Data(boundary.utf8)) == nil { return boundary }
        }
    }

    private func get(_ path: String, _ query: [String: String]) -> URLRequest {
        URLRequest(url: Self.url(Self.apiURL.appending(path: path), query))
    }

    static func url(_ base: URL, _ query: [String: String]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }

    static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// RFC 3339, with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    // MARK: Answers

    /// Sends with the account's token (it refreshes, and retries one 401) and checks the status.
    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await account.send(request)
        try Self.check(data, response)
        return data
    }

    static func check(_ data: Data, _ response: HTTPURLResponse) throws {
        let status = response.statusCode
        guard !(200..<300).contains(status) else { return }
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let reason = body?.error.errors?.first?.reason
        let message = body?.error.message
        switch status {
        case 401: throw GoogleError.signedOut
        case 404: throw DriveError.notFound
        case 429: throw DriveError.rateLimited
        case 403 where reason == "storageQuotaExceeded" || reason == "quotaExceeded": throw DriveError.quotaExceeded
        case 403 where reason == "userRateLimitExceeded" || reason == "rateLimitExceeded": throw DriveError.rateLimited
        case 403: throw DriveError.forbidden(message)
        default: throw DriveError.server(status: status, message: message)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw GoogleError.incompleteResponse }
        return value
    }

    private struct About: Decodable { let user: DriveUser }
    private struct Created: Decodable { let id: String }

    struct Listing: Decodable {
        struct Item: Decodable {
            let id: String
            let name: String?
            /// Drive sends int64 as a string.
            let size: String?
            let createdTime: String?
            let modifiedTime: String?
        }
        let files: [Item]
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable {
            struct Reason: Decodable { let reason: String? }
            let message: String?
            let errors: [Reason]?
        }
        let error: Detail
    }
}
