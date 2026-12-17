import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import YomiCore

enum Fixture {
    static func data(_ path: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: "Fixtures/\(path)", withExtension: nil) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
        }
        return try Data(contentsOf: url)
    }
}

/// Answers requests from recorded fixtures and records what was asked.
final class FixtureTransport: @unchecked Sendable {
    typealias Route = @Sendable (URLRequest) throws -> (status: Int, headers: [String: String], body: Data)?
    private let routes: [Route]
    private let lock = NSLock()
    private var log: [URLRequest] = []

    init(_ routes: [Route]) { self.routes = routes }

    var requests: [URLRequest] { lock.withLock { log } }

    func callAsFunction(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request) }
        for route in routes {
            if let (status, headers, body) = try route(request), let url = request.url,
               let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) {
                return (body, response)
            }
        }
        throw URLError(.fileDoesNotExist, userInfo: [NSURLErrorFailingURLStringErrorKey: request.url?.absoluteString ?? ""])
    }

    var client: HTTPClient { HTTPClient { try await self($0) } }
}

/// Serves `fixture` for requests whose path ends with `suffix` (and whose query has `contains`).
func route(_ suffix: String, query contains: String? = nil, _ fixture: String, status: Int = 200) -> FixtureTransport.Route {
    { request in
        guard let url = request.url, url.path.hasSuffix(suffix) else { return nil }
        if let contains, !(url.query?.removingPercentEncoding ?? "").contains(contains) { return nil }
        return (status, [:], try Fixture.data(fixture))
    }
}

extension URLRequest {
    /// Decoded query items, in order.
    var queryItems: [(String, String)] {
        guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [] }
        return items.map { ($0.name, $0.value ?? "") }
    }
    func query(_ name: String) -> [String] { queryItems.filter { $0.0 == name }.map(\.1) }
}
