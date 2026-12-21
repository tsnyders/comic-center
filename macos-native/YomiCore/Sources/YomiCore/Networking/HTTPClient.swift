import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPStatusError: Error, Equatable {
    public let status: Int
    public let url: URL?
}

/// Async HTTP for sources: optional per-source rate limit, rejects non-2xx.
/// A 429 pauses the limiter for the server's `Retry-After` and retries, up to
/// `maxRetries` times; waits longer than `maxWait` fail at once instead.
/// A Cloudflare challenge is cleared once through `clearance` and retried with
/// the browser's cookie and user agent, else fails with `SiteCheckRequired`.
/// Tests swap the `Transport` for recorded fixtures.
public struct HTTPClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    let transport: Transport
    let limiter: RateLimiter?
    /// Sent when a request has no User-Agent of its own.
    let userAgent: String?
    let clearance: CloudflareClearance?
    var maxRetries = 2
    var maxWait: Duration = .seconds(60)
    /// Waits out a 429 when there is no limiter to pause; swapped in tests.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public init(
        session: URLSession = .shared, limiter: RateLimiter? = nil, userAgent: String? = nil,
        clearance: CloudflareClearance? = nil
    ) {
        self.init(limiter: limiter, userAgent: userAgent, clearance: clearance, transport: Self.transport(session))
    }

    /// Sends with `session`; anything but an HTTP answer throws.
    public static func transport(_ session: URLSession) -> Transport {
        { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http)
        }
    }

    /// An image download (covers, reader pages, chapter downloads): the clearance cookie and
    /// browser user agent when the host has one. A Cloudflare check throws `SiteCheckRequired`
    /// without opening the browser (the app offers Verify in Browser); other non-2xx answers
    /// throw `HTTPStatusError`.
    static func image(
        _ request: URLRequest, clearance: CloudflareClearance?, transport: Transport
    ) async throws -> (Data, HTTPURLResponse) {
        let request = await clearance?.authorize(request) ?? request
        let (data, response) = try await transport(request)
        if Cloudflare.isChallenge(response, body: data) { throw SiteCheckRequired(url: request.url, underlying: nil) }
        guard (200..<300).contains(response.statusCode) else {
            throw HTTPStatusError(status: response.statusCode, url: request.url)
        }
        return (data, response)
    }

    public init(
        limiter: RateLimiter? = nil, userAgent: String? = nil, clearance: CloudflareClearance? = nil,
        transport: @escaping Transport
    ) {
        self.transport = transport
        self.limiter = limiter
        self.userAgent = userAgent
        self.clearance = clearance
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
        if let clearance { request = await clearance.authorize(request) }
        let (data, response) = try await sendRetrying(request)
        guard Cloudflare.isChallenge(response, body: data) else { return (data, response) }
        guard let clearance, let url = request.url else {
            throw SiteCheckRequired(url: request.url, underlying: nil)
        }
        do {
            if let cookie = try await clearance.solve(url) { clearance.apply(cookie, to: &request) }
        } catch {
            throw SiteCheckRequired(url: url, underlying: error)
        }
        let retried = try await sendRetrying(request)
        guard !Cloudflare.isChallenge(retried.1, body: retried.0) else {
            await clearance.forget(url)
            throw SiteCheckRequired(url: url, underlying: nil)
        }
        return retried
    }

    private func sendRetrying(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            try await limiter?.acquire()
            let (data, response) = try await transport(request)
            guard response.statusCode == 429, attempt < maxRetries else { return (data, response) }
            attempt += 1
            let wait = Self.retryDelay(response, now: Date()) ?? .seconds(1 << attempt)
            guard wait <= maxWait else { return (data, response) }
            if let limiter {
                // Every request through this limiter holds off, not just this one.
                await limiter.pause(for: wait)
            } else {
                try await sleep(wait)
            }
        }
    }

    /// How long a 429 asks us to wait: `Retry-After` (seconds or an HTTP date),
    /// else MangaDex's `X-RateLimit-Retry-After` (epoch seconds).
    static func retryDelay(_ response: HTTPURLResponse, now: Date) -> Duration? {
        func clamp(_ seconds: Double) -> Duration { .milliseconds(Int64(max(seconds, 0) * 1000)) }
        if let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) {
            if let seconds = Double(value) { return clamp(seconds) }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value) { return clamp(date.timeIntervalSince(now)) }
        }
        if let value = response.value(forHTTPHeaderField: "X-RateLimit-Retry-After"),
           let epoch = Double(value.trimmingCharacters(in: .whitespaces)) {
            return clamp(epoch - now.timeIntervalSince1970)
        }
        return nil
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
