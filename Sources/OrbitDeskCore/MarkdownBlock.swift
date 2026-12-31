import Foundation

public enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    case image(String, String)
    case code(String, String)
    case quote(String)
    case list(Bool, [String])
    case table([String], [[String]])
    case divider

    public static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.code(lang, codeLines.joined(separator: "\n")))
                continue
            }

            // Keep multiline TeX together even when a row starts with a list marker.
            if let end = displayEnd(trimmed) {
                let start = i
                var j = i + 1
                while j < lines.count {
                    let row = lines[j].trimmingCharacters(in: .whitespaces)
                    if row.hasPrefix(#"\["#) || row.hasPrefix("```") { break }
                    if row.hasSuffix(end) {
                        blocks.append(.paragraph(lines[i...j].joined(separator: "\n")))
                        i = j + 1
                        break
                    }
                    j += 1
                }
                if i != start { continue }
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.divider)
                i += 1
                continue
            }

            // Standalone Markdown image: ![alt](source)
            if let img = parseImageLine(trimmed) {
                blocks.append(.image(img.alt, img.source))
                i += 1
                continue
            }

            // Heading
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if hashes >= 1 && hashes <= 6 {
                    let rest = trimmed.dropFirst(hashes)
                    if rest.first == " " {
                        blocks.append(.heading(hashes, String(rest.dropFirst())))
                        i += 1
                        continue
                    }
                }
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    i += 1
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n")))
                continue
            }

            // GFM Table
            if trimmed.contains("|"),
               i + 1 < lines.count,
               isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty && rowLine.contains("|") else { break }
                    rows.append(splitTableRow(rowLine))
                    i += 1
                }
                blocks.append(.table(headers, rows))
                continue
            }

            // Unordered list
            if isUnorderedListItem(trimmed) {
                var items: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard isUnorderedListItem(t) else { break }
                    items.append(String(t.dropFirst(2)))
                    i += 1
                }
                blocks.append(.list(false, items))
                continue
            }

            // Ordered list
            if let firstText = stripOrderedPrefix(trimmed) {
                var items: [String] = [firstText]
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard let nextItem = stripOrderedPrefix(t) else { break }
                    items.append(nextItem)
                    i += 1
                }
                blocks.append(.list(true, items))
                continue
            }

            // Paragraph
            var paraLines = [lines[i]]
            i += 1
            while i < lines.count {
                let cur = lines[i]
                let t = cur.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || displayEnd(t) != nil || t.hasPrefix("```") || t.hasPrefix("#") || t.hasPrefix(">")
                    || t == "---" || parseImageLine(t) != nil || isUnorderedListItem(t) || stripOrderedPrefix(t) != nil {
                    break
                }
                paraLines.append(cur)
                i += 1
            }
            blocks.append(.paragraph(paraLines.joined(separator: "\n")))
        }

        return blocks
    }

    private static func displayEnd(_ line: String) -> String? {
        if line.hasPrefix("$$"), !line.dropFirst(2).contains("$$") { return "$$" }
        if line.hasPrefix(#"\["#), !line.contains(#"\]"#) { return #"\]"# }
        return nil
    }

    private static func parseImageLine(_ s: String) -> (alt: String, source: String)? {
        WorkbenchStorage.parseMarkdownImageLine(s)
    }

    private static func isUnorderedListItem(_ s: String) -> Bool {
        s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("+ ")
    }

    private static func stripOrderedPrefix(_ s: String) -> String? {
        let digits = s.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let rest = s.dropFirst(digits.count)
        guard rest.hasPrefix(". ") else { return nil }
        return String(rest.dropFirst(2))
    }

    private static func isTableSeparator(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|:- ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
