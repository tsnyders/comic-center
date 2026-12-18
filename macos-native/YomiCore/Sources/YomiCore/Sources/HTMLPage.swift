import Foundation
import SwiftSoup

/// Small helpers over SwiftSoup for the sources that scrape HTML.
enum HTMLPage {
    static func parse(_ data: Data, base: URL) throws -> Document {
        do {
            return try SwiftSoup.parse(String(decoding: data, as: UTF8.self), base.absoluteString)
        } catch {
            throw SourceError.invalidResponse("The page from \(base.host ?? "the site") could not be read.")
        }
    }

    /// An absolute URL for an href or src. Sites put literal spaces in image paths; they are escaped.
    static func url(_ value: String?, base: URL) -> URL? {
        guard var text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              !text.hasPrefix("data:"), !text.hasPrefix("javascript:")
        else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        text = text.replacingOccurrences(of: " ", with: "%20")
        return URL(string: text, relativeTo: base)?.absoluteURL
    }

    /// Percent-decodes until the text stops changing; some sites double-encode slugs.
    static func fullyDecoded(_ text: String) -> String {
        var current = text
        for _ in 0..<5 {
            guard let next = current.removingPercentEncoding, next != current else { return current }
            current = next
        }
        return current
    }
}

extension Element {
    /// The first element matching a CSS query, or nil.
    func one(_ query: String) -> Element? { try? select(query).first() }

    /// Every element matching a CSS query, in document order.
    func all(_ query: String) -> [Element] { (try? select(query).array()) ?? [] }

    /// An attribute's value, or nil when it is missing or empty.
    func nonEmptyAttr(_ name: String) -> String? {
        guard let value = try? attr(name), !value.isEmpty else { return nil }
        return value
    }

    /// The element's text with whitespace collapsed and trimmed.
    var trimmedText: String { ((try? text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
}
