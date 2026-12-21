import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

/// Serves `fixture` (or `Fixtures/drive/<fixture>`) for `method` on exactly `path`, when the query has `contains`.
private func answer(
    _ method: String, _ path: String, query contains: String? = nil, _ fixture: String, status: Int = 200
) -> FixtureTransport.Route {
    { (request: URLRequest) in
        guard (request.httpMethod ?? "GET") == method, let url = request.url, url.path == path else { return nil }
        if let contains, !(url.query?.removingPercentEncoding ?? "").contains(contains) { return nil }
        let file = fixture.contains("/") ? fixture : "drive/\(fixture)"
        return (status, [:], try Fixture.data(file))
    }
}

private let token = answer("POST", "/token", "token.json")
private let folderQuery = "name='Yomi Backups'"
private let folderFound = answer("GET", "/drive/v3/files", query: folderQuery, "folder_found.json")

/// A signed-in account (refresh token only) whose requests go to `routes`.
private func client(_ routes: [FixtureTransport.Route]) -> (DriveClient, FixtureTransport) {
    let transport = FixtureTransport([token] + routes)
    let account = GoogleAccount(
        credential: GoogleCredential(refreshToken: "1//saved", email: nil),
        save: { (_: GoogleCredential?) in },
        transport: { (request: URLRequest) in try await transport(request) })
    return (DriveClient(account: account), transport)
}

private func driveRequests(_ transport: FixtureTransport) -> [URLRequest] {
    transport.requests.filter { (request: URLRequest) in request.url?.host == "www.googleapis.com" }
}

@Suite struct DriveClientTests {
    @Test func existingFolderIsTheFirstMatch() async throws {
        let (drive, transport) = client([folderFound])
        #expect(try await drive.findOrCreateFolder() == "1FolderFromAndroid")

        let requests = driveRequests(transport)
        #expect(requests.count == 1)
        let search = requests[0]
        #expect(search.value(forHTTPHeaderField: "Authorization") == "Bearer ya29.drive-test")
        #expect(search.query("q") == ["name='Yomi Backups' and mimeType='application/vnd.google-apps.folder' and trashed=false"])
        #expect(search.query("spaces") == ["drive"])
        #expect(search.query("fields") == ["files(id)"])
        #expect(search.query("orderBy").isEmpty)
    }

    @Test func missingFolderIsCreatedInMyDrive() async throws {
        let (drive, transport) = client([
            answer("GET", "/drive/v3/files", query: folderQuery, "folder_none.json"),
            answer("POST", "/drive/v3/files", "folder_created.json"),
        ])
        #expect(try await drive.findOrCreateFolder() == "1NewFolder")

        let create = try #require(driveRequests(transport).last)
        #expect(create.httpMethod == "POST")
        #expect(create.query("fields") == ["id"])
        #expect(create.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=UTF-8")
        let body = try #require(create.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"mimeType":"application/vnd.google-apps.folder","name":"Yomi Backups"}"#)
    }

    @Test func uploadIsOneMultipartRequest() async throws {
        let (drive, transport) = client([folderFound, answer("POST", "/upload/drive/v3/files", "upload_created.json")])
        let backup = Data("{\"v\":2,\"enc\":\"none\"}\n{\"version\":1}".utf8)
        #expect(try await drive.upload(backup, name: "yomi_backup_20261220_0930.json") == "1UploadedBackup")

        let uploads = driveRequests(transport).filter { (request: URLRequest) in request.url?.path == "/upload/drive/v3/files" }
        #expect(uploads.count == 1)
        let upload = try #require(uploads.first)
        #expect(upload.httpMethod == "POST")
        #expect(upload.query("uploadType") == ["multipart"])
        #expect(upload.query("fields") == ["id"])
        let contentType = try #require(upload.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/related; boundary=yomi-"))
        let boundary = String(contentType.dropFirst("multipart/related; boundary=".count))
        let expected = "--\(boundary)\r\n"
            + "Content-Type: application/json; charset=UTF-8\r\n\r\n"
            + #"{"name":"yomi_backup_20261220_0930.json","parents":["1FolderFromAndroid"]}"# + "\r\n"
            + "--\(boundary)\r\n"
            + "Content-Type: application/json\r\n\r\n"
            + "{\"v\":2,\"enc\":\"none\"}\n{\"version\":1}\r\n"
            + "--\(boundary)--\r\n"
        #expect(String(decoding: try #require(upload.httpBody), as: UTF8.self) == expected)
    }

    @Test func boundaryNeverOccursInTheBackup() {
        let data = Data((0..<64).map { (_: Int) in "yomi-" + UUID().uuidString }.joined().utf8)
        let boundary = DriveClient.boundary(avoiding: data)
        #expect(data.range(of: Data(boundary.utf8)) == nil)
    }

    @Test func listParsesNewestFirst() async throws {
        let (drive, transport) = client([
            answer("GET", "/drive/v3/files", query: "'1FolderFromAndroid' in parents", "list.json"),
            folderFound,
        ])
        let files = try await drive.list()
        #expect(files.map(\DriveFile.id) == ["1Newest", "1Older", "1NoMeta"])
        #expect(files[0].name == "yomi_backup_20261220_0930.json")
        #expect(files[0].size == 48213)
        #expect(files[0].createdTime == Date(timeIntervalSince1970: 1_797_751_812.481))
        #expect(files[1].createdTime == Date(timeIntervalSince1970: 1_797_706_803))
        #expect(files[2] == DriveFile(id: "1NoMeta", name: "backup.json", size: 0, createdTime: nil))

        let listing = try #require(driveRequests(transport).last)
        #expect(listing.query("q") == ["'1FolderFromAndroid' in parents and trashed=false"])
        #expect(listing.query("orderBy") == ["createdTime desc"])
        #expect(listing.query("fields") == ["files(id,name,size,createdTime)"])
    }

    @Test func downloadFeedsTheImportFlow() async throws {
        let (drive, transport) = client([
            answer("GET", "/drive/v3/files/1Newest", query: "alt=media", "backup/backup_plain.json"),
        ])
        let data = try await drive.download("1Newest")
        #expect(data == (try Fixture.data("backup/backup_plain.json")))
        #expect(driveRequests(transport).first?.query("alt") == ["media"])

        var flow = BackupImportFlow()
        let loaded = flow.fileLoaded(data)
        let job = try #require(loaded)
        #expect(job.passphrase == nil)
        #expect(flow.phase == .importing)
    }

    @Test func a401AfterRefreshMeansSignInAgain() async throws {
        let (drive, transport) = client([answer("GET", "/drive/v3/about", "error_401.json", status: 401)])
        await #expect(throws: GoogleError.signedOut) { _ = try await drive.user() }
        // Refresh, 401, refresh again, 401: then it gives up.
        #expect(transport.requests.map { (request: URLRequest) in request.url?.path ?? "" }
            == ["/token", "/drive/v3/about", "/token", "/drive/v3/about"])
    }

    @Test func quotaOnUpload() async throws {
        let (drive, _) = client([
            folderFound, answer("POST", "/upload/drive/v3/files", "error_403_quota.json", status: 403),
        ])
        await #expect(throws: DriveError.quotaExceeded) { try await drive.upload(Data("{}".utf8), name: "b.json") }
    }

    @Test func otherForbiddenAndMissingFiles() async throws {
        let (drive, _) = client([
            answer("GET", "/drive/v3/files/1NotOurs", "error_403_forbidden.json", status: 403),
            answer("GET", "/drive/v3/files/1Gone", "error_404.json", status: 404),
        ])
        await #expect(throws: DriveError.forbidden("The user does not have sufficient permissions for file 1NotOurs.")) {
            _ = try await drive.download("1NotOurs")
        }
        await #expect(throws: DriveError.notFound) { _ = try await drive.download("1Gone") }
    }
}
