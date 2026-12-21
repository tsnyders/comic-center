import Foundation

/// Plain text from the small HTML some sources put in descriptions (Asura Scans).
/// Block tags become paragraph breaks, `<br>` a line break, `<li>` a bullet; every other tag
/// is dropped and entities are decoded. Text without tags only has its entities decoded
/// and its lines trimmed, so plain descriptions keep their own line breaks.
enum HTMLText {
    static func plainText(_ html: String) -> String {
        let hasTags = html.range(of: #"<[A-Za-z/!][^>]*>"#, options: .regularExpression) != nil
        var out = ""
        var index = html.startIndex
        while index < html.endIndex {
            let ch = html[index]
            if hasTags, ch == "<", let close = html[index...].firstIndex(of: ">") {
                out += separator(forTag: html[html.index(after: index)..<close])
                index = html.index(after: close)
                continue
            }
            // In HTML, source line breaks are plain whitespace.
            out.append(hasTags && ch.isNewline ? " " : ch)
            index = html.index(after: index)
        }
        return tidy(decodeEntities(out))
    }

    private static let paragraphTags: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "blockquote", "section", "article", "tr", "table",
    ]

    /// What a tag leaves in the text: a paragraph break, a line break, a bullet or nothing.
    private static func separator(forTag tag: Substring) -> String {
        let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
        if name == "br" { return "\n" }
        if name == "li" { return tag.hasPrefix("/") ? "" : "\n• " }
        return paragraphTags.contains(name) ? "\n\n" : ""
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "copy": "©", "trade": "™", "bull": "•", "middot": "·",
    ]

    /// Decodes `&name;`, `&#123;` and `&#x7B;`; unknown entities stay as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            if let semi = tail.prefix(10).firstIndex(of: ";"), let decoded = entity(tail[..<semi]) {
                out += decoded
                rest = tail[tail.index(after: semi)...]
            } else {
                out += "&"
                rest = tail
            }
        }
        return out + rest
    }

    private static func entity(_ name: Substring) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.lowercased().hasPrefix("x")
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
        }
        return namedEntities[name.lowercased()]
    }

    /// Collapses runs of spaces, trims each line and keeps at most one blank line between paragraphs.
    private static func tidy(_ text: String) -> String {
        var lines: [String] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
                .joined(separator: " ")
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
