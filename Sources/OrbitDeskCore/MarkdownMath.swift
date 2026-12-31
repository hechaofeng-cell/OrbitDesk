import Foundation

/// Protect TeX from Markdown emphasis and backslash processing.
public struct MarkdownMath: Equatable, Sendable {
    public struct Formula: Equatable, Sendable {
        public let source: String
        public let tex: String
        public let display: Bool
    }

    public let original: String
    public let markdown: String
    public let formulas: [Formula]
    public static let marker: Character = "\u{FFFC}"

    public init?(_ input: String) {
        guard input.contains("$") || input.contains(#"\("#) || input.contains(#"\["#),
              !input.contains(Self.marker) else { return nil }
        var prepared = ""
        var found: [Formula] = []
        var rest = input[...]
        while let first = rest.first {
            if first == "`" {
                let ticks = rest.prefix { $0 == first }
                rest = rest.dropFirst(ticks.count)
                prepared += ticks
                if let close = rest.range(of: ticks) {
                    prepared += rest[..<close.upperBound]
                    rest = rest[close.upperBound...]
                }
                continue
            }
            let close: String
            let display: Bool
            if rest.hasPrefix("$$") { close = "$$"; display = true }
            else if rest.hasPrefix(#"\["#) { close = #"\]"#; display = true }
            else if rest.hasPrefix(#"\("#) { close = #"\)"#; display = false }
            else if first == "$" && rest.dropFirst().first?.isWhitespace == false {
                close = "$"; display = false
            } else {
                prepared.append(rest.removeFirst())
                if first == "\\", !rest.isEmpty { prepared.append(rest.removeFirst()) }
                continue
            }
            let body = rest.dropFirst(close.count)
            var cursor = body
            while let char = cursor.first {
                if cursor.hasPrefix(close) { break }
                if char == "\\", (cursor.hasPrefix(#"\("#) || cursor.hasPrefix(#"\["#)) { break }
                if (!display && char.isNewline) || char == "`" { break }
                cursor.removeFirst()
                if char == "\\", !cursor.isEmpty { cursor.removeFirst() }
            }
            let value = body[..<cursor.startIndex]
            let end = cursor.dropFirst(close.count)
            guard cursor.hasPrefix(close), !value.isEmpty,
                  close != "$" || (value.last?.isWhitespace == false && end.first?.isNumber != true && !cursor.hasPrefix("$$")) else {
                prepared += rest.prefix(close.count)
                rest = body
                continue
            }
            found.append(Formula(source: String(rest[..<end.startIndex]), tex: String(value), display: display))
            prepared.append(Self.marker)
            rest = end
        }
        guard !found.isEmpty else { return nil }
        original = input
        markdown = prepared
        formulas = found
    }
}
