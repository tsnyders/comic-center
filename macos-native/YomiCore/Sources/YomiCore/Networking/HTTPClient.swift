import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPStatusError: Error, Equatable {
    public let status: Int
    public let url: URL?
}

/// Async HTTP for sources: optional per-source rate limit, rejects non-2xx.
/// Tests swap the `Transport` for recorded fixtures.
public struct HTTPClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    let transport: Transport
    let limiter: RateLimiter?
    /// Sent when a request has no User-Agent of its own.
    let userAgent: String?

    public init(session: URLSession = .shared, limiter: RateLimiter? = nil, userAgent: String? = nil) {
        self.init(limiter: limiter, userAgent: userAgent) { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http)
        }
    }

    public init(limiter: RateLimiter? = nil, userAgent: String? = nil, transport: @escaping Transport) {
        self.transport = transport
        self.limiter = limiter
        self.userAgent = userAgent
    }

    public func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await send(request)
        try Self.validate(response)
        return data
    }

    /// The response body parsed as JSON (`[String: Any]`, `[Any]`, …).
    public func json(for request: URLRequest) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(for: request), options: [.fragmentsAllowed])
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let userAgent, request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        try await limiter?.acquire()
        return try await transport(request)
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPStatusError(status: http.statusCode, url: http.url)
        }
    }
}

extension URL {
    /// This URL with `path` appended and the query items added, in order.
    /// Repeated names (MangaDex's `includes[]`) are kept.
    func appending(path: String, query: [(String, String)]) -> URL {
        var components = URLComponents(
            url: path.isEmpty ? self : appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        return components?.url ?? self
    }
}

/// Loose JSON access for API payloads whose shape is not guaranteed.
enum JSON {
    static func object(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
    static func array(_ value: Any?) -> [Any] { value as? [Any] ?? [] }

    /// A non-empty trimmed string; numbers are formatted as text.
    static func string(_ value: Any?) -> String? {
        let text: String? = switch value {
        case let s as String: s
        case let n as NSNumber: n.stringValue
        default: nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func double(_ value: Any?) -> Double? {
        let number: Double? = switch value {
        case let s as String: Double(s.trimmingCharacters(in: .whitespaces))
        case let n as NSNumber: n.doubleValue
        default: nil
        }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    static func url(_ value: Any?) -> URL? { string(value).flatMap(URL.init(string:)) }

    static func date(_ value: Any?) -> Date? { string(value).flatMap { Date.iso8601($0) } }
}

extension Date {
    /// Parses ISO 8601 as Dart's `DateTime.tryParse` does for the formats sources and
    /// backups use: any number of fraction digits, `Z` or `±hh:mm`, or no zone, which
    /// means `defaultZone` (Dart writes local dates without a zone).
    static func iso8601(_ text: String, defaultZone: TimeZone = TimeZone(identifier: "UTC")!) -> Date? {
        let pattern = /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d+))?)?)?\s*(Z|z|[+-]\d{2}(?::?\d{2})?)?$/
        guard let m = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = defaultZone
        if let zone = m.8 {
            if zone == "Z" || zone == "z" {
                calendar.timeZone = TimeZone(identifier: "UTC")!
            } else {
                let digits = zone.dropFirst().filter(\.isNumber)
                let hours = Int(digits.prefix(2)) ?? 0
                let minutes = Int(digits.dropFirst(2)) ?? 0
                let seconds = (hours * 3600 + minutes * 60) * (zone.first == "-" ? -1 : 1)
                guard let offset = TimeZone(secondsFromGMT: seconds) else { return nil }
                calendar.timeZone = offset
            }
        }
        let parts = DateComponents(
            year: Int(m.1), month: Int(m.2), day: Int(m.3),
            hour: m.4.flatMap { Int($0) } ?? 0, minute: m.5.flatMap { Int($0) } ?? 0,
            second: m.6.flatMap { Int($0) } ?? 0)
        guard let date = calendar.date(from: parts) else { return nil }
        let fraction = m.7.flatMap { Double("0." + $0) } ?? 0
        return date.addingTimeInterval(fraction)
    }
}
