import Foundation

/// Bidirectional Markdown <-> Apple Notes HTML codec and timestamp-safe three-way sync decision engine.
public enum AppleNotesCodec {
    public enum SyncDecision: Equatable, Sendable {
        case upToDate
        case pushToAppleNotes
        case pullFromAppleNotes
        case conflictKeepLocalAndSaveRemoteCopy
        case conflictKeepRemoteAndSaveLocalCopy
    }

    /// Computes a safe sync decision between a local `NoteItem` and its linked Apple Note using a 2-second timestamp tolerance.
    public static func decideSync(
        localTitle: String,
        localBody: String,
        localUpdatedAt: Date,
        remoteTitle: String,
        remoteBody: String,
        remoteUpdatedAt: Date,
        lastSyncedAt: Date?
    ) -> SyncDecision {
        let normLocalTitle = normalizeForCompare(localTitle)
        let normRemoteTitle = normalizeForCompare(remoteTitle)
        let normLocalBody = normalizeForCompare(localBody)
        let normRemoteBody = normalizeForCompare(remoteBody)

        if normLocalTitle == normRemoteTitle && normLocalBody == normRemoteBody {
            return .upToDate
        }

        guard let baseline = lastSyncedAt else {
            return .pushToAppleNotes
        }

        let tolerance: TimeInterval = 2.0
        let localChanged = localUpdatedAt.timeIntervalSince(baseline) > tolerance
        let remoteChanged = remoteUpdatedAt.timeIntervalSince(baseline) > tolerance

        switch (localChanged, remoteChanged) {
        case (true, false):
            return .pushToAppleNotes
        case (false, true):
            return .pullFromAppleNotes
        case (true, true):
            // Both sides diverged since last sync -> keep the newer one active and preserve a conflict copy so nothing is lost.
            return localUpdatedAt >= remoteUpdatedAt
                ? .conflictKeepLocalAndSaveRemoteCopy
                : .conflictKeepRemoteAndSaveLocalCopy
        case (false, false):
            // Content differs even though timestamps are within tolerance (e.g. first edit right after sync) -> newer wins.
            return localUpdatedAt >= remoteUpdatedAt ? .pushToAppleNotes : .pullFromAppleNotes
        }
    }

    public static func normalizeForCompare(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Markdown -> Apple Notes HTML

    /// Converts a title + Markdown body into clean Apple Notes HTML (with `<h1>Title</h1>` as the first line so Notes.app displays the exact title).
    public static func markdownToAppleNotesHTML(title: String, body: String) -> String {
        let safeTitle = escapeHTML(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : title)
        var htmlParts: [String] = ["<div><h1>\(safeTitle)</h1></div>"]

        let normalized = body
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)

        var idx = 0
        while idx < lines.count {
            let raw = lines[idx]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            // Blank line
            if trimmed.isEmpty {
                htmlParts.append("<div><br></div>")
                idx += 1
                continue
            }

            // Fenced code block ```
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count && !lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[idx])
                    idx += 1
                }
                if idx < lines.count { idx += 1 }
                let escapedCode = escapeHTML(codeLines.joined(separator: "\n"))
                htmlParts.append("<pre style=\"font-family: Menlo, monospace; font-size: 12px;\"><code>\(escapedCode)</code></pre>")
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                htmlParts.append("<hr>")
                idx += 1
                continue
            }

            // Headings (#..####)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" }).count
                if hashes >= 1 && hashes <= 4 {
                    let rest = trimmed.dropFirst(hashes)
                    if rest.first == " " {
                        let content = convertInlineMarkdownToHTML(String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
                        let tag = "h\(min(hashes + 1, 4))"
                        htmlParts.append("<div><\(tag)>\(content)</\(tag)></div>")
                        idx += 1
                        continue
                    }
                }
            }

            // Blockquote (> ...)
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                var quoteLines: [String] = []
                while idx < lines.count {
                    let qt = lines[idx].trimmingCharacters(in: .whitespaces)
                    if qt.hasPrefix("> ") {
                        quoteLines.append(convertInlineMarkdownToHTML(String(qt.dropFirst(2))))
                    } else if qt == ">" {
                        quoteLines.append("")
                    } else {
                        break
                    }
                    idx += 1
                }
                htmlParts.append("<blockquote>\(quoteLines.joined(separator: "<br>"))</blockquote>")
                continue
            }

            // Unordered list (- / * / •)
            if isUnorderedListLine(trimmed) {
                var items: [String] = []
                while idx < lines.count {
                    let lt = lines[idx].trimmingCharacters(in: .whitespaces)
                    if isUnorderedListLine(lt) {
                        items.append("<li>\(convertInlineMarkdownToHTML(String(lt.dropFirst(2))))</li>")
                        idx += 1
                    } else {
                        break
                    }
                }
                htmlParts.append("<ul>\(items.joined())</ul>")
                continue
            }

            // Ordered list (1. ...)
            if let firstOrdered = stripOrderedListPrefix(trimmed) {
                var items: [String] = ["<li>\(convertInlineMarkdownToHTML(firstOrdered))</li>"]
                idx += 1
                while idx < lines.count {
                    let lt = lines[idx].trimmingCharacters(in: .whitespaces)
                    if let nextOrdered = stripOrderedListPrefix(lt) {
                        items.append("<li>\(convertInlineMarkdownToHTML(nextOrdered))</li>")
                        idx += 1
                    } else {
                        break
                    }
                }
                htmlParts.append("<ol>\(items.joined())</ol>")
                continue
            }

            // Normal paragraph line
            htmlParts.append("<div>\(convertInlineMarkdownToHTML(raw))</div>")
            idx += 1
        }

        return htmlParts.joined(separator: "\n")
    }

    // MARK: - Apple Notes HTML -> Markdown

    /// Converts Apple Notes HTML back into clean Markdown, stripping the leading title line so round-trips never duplicate titles.
    public static func appleNotesHTMLToMarkdown(html: String, fallbackTitle: String) -> (title: String, body: String) {
        var s = html
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Remove <style> / <script> / <head> blocks if any
        s = replaceRegex(s, pattern: #"(?is)<(style|script|head)\b[^>]*>.*?</\1>"#, template: "")

        // Convert <pre><code>...</code></pre> blocks first with placeholders so inner newlines & characters stay intact
        var codeBlocks: [String] = []
        if let preRegex = try? NSRegularExpression(pattern: #"(?is)<pre\b[^>]*>(?:\s*<code\b[^>]*>)?(.*?)(?:</code>\s*)?</pre>"#) {
            let ns = s as NSString
            let matches = preRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            var rebuilt = ""
            var lastLoc = 0
            for m in matches {
                rebuilt += ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc))
                let innerHTML = ns.substring(with: m.range(at: 1))
                let plainCode = decodeHTMLEntities(
                    replaceRegex(innerHTML, pattern: #"(?i)<br\s*/?>"#, template: "\n")
                        .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                ).trimmingCharacters(in: .newlines)
                let token = "§§ORBITCODE\(codeBlocks.count)§§"
                codeBlocks.append("\n```\n\(plainCode)\n```\n")
                rebuilt += token
                lastLoc = m.range.location + m.range.length
            }
            rebuilt += ns.substring(from: lastLoc)
            s = rebuilt
        }

        // Convert links <a href="url">label</a> -> [label](url)
        s = replaceRegex(s, pattern: #"(?is)<a\b[^>]*href\s*=\s*"([^"]+)"[^>]*>(.*?)</a>"#, template: "[$2]($1)")
        s = replaceRegex(s, pattern: #"(?is)<a\b[^>]*href\s*=\s*'([^']+)'[^>]*>(.*?)</a>"#, template: "[$2]($1)")

        // Inline formatting
        s = replaceRegex(s, pattern: #"(?is)<(b|strong)\b[^>]*>(.*?)</\1>"#, template: "**$2**")
        s = replaceRegex(s, pattern: #"(?is)<(i|em)\b[^>]*>(.*?)</\1>"#, template: "*$2*")
        s = replaceRegex(s, pattern: #"(?is)<code\b[^>]*>(.*?)</code>"#, template: "`$1`")

        // Ordered list items -> preserve numeric markers; unordered list items -> "- "
        s = convertHTMLListsToMarkdown(s)

        // Blockquotes
        s = replaceRegex(s, pattern: #"(?is)<blockquote\b[^>]*>(.*?)</blockquote>"#, template: "\n> $1\n")

        // Headings (note: Apple Notes uses <h1> for the title, <h2> -> ##, <h3> -> ###, <h4> -> ####)
        s = replaceRegex(s, pattern: #"(?is)<h1\b[^>]*>(.*?)</h1>"#, template: "\n$1\n")
        s = replaceRegex(s, pattern: #"(?is)<h2\b[^>]*>(.*?)</h2>"#, template: "\n## $1\n")
        s = replaceRegex(s, pattern: #"(?is)<h3\b[^>]*>(.*?)</h3>"#, template: "\n### $1\n")
        s = replaceRegex(s, pattern: #"(?is)<h4\b[^>]*>(.*?)</h4>"#, template: "\n#### $1\n")

        // Horizontal rules & breaks & block containers
        s = replaceRegex(s, pattern: #"(?i)<hr\s*/?>"#, template: "\n---\n")
        s = replaceRegex(s, pattern: #"(?i)<br\s*/?>"#, template: "\n")
        s = replaceRegex(s, pattern: #"(?i)</(div|p|tr)>"#, template: "\n")
        s = replaceRegex(s, pattern: #"(?i)<(div|p|tr)\b[^>]*>"#, template: "")
        s = replaceRegex(s, pattern: #"(?i)</(td|th)>"#, template: " | ")

        // Strip any remaining HTML tags
        s = replaceRegex(s, pattern: #"<[^>]+>"#, template: "")
        s = decodeHTMLEntities(s)

        // Restore fenced code blocks
        for (idx, block) in codeBlocks.enumerated() {
            s = s.replacingOccurrences(of: "§§ORBITCODE\(idx)§§", with: block)
        }

        // Clean whitespace and split title from body
        var lines = s
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " \t")) }

        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        while let last = lines.last, last.isEmpty { lines.removeLast() }

        let resolvedTitle: String
        let bodyLines: [String]
        if let first = lines.first, !first.isEmpty {
            let cleanFirst = first
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanFallback = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanFallback.isEmpty && cleanFirst == cleanFallback {
                resolvedTitle = cleanFallback
                bodyLines = Array(lines.dropFirst())
            } else if !cleanFirst.isEmpty && !cleanFirst.hasPrefix("```") && !cleanFirst.hasPrefix("- ") {
                resolvedTitle = cleanFirst
                bodyLines = Array(lines.dropFirst())
            } else {
                resolvedTitle = cleanFallback.isEmpty ? "未命名笔记" : cleanFallback
                bodyLines = lines
            }
        } else {
            resolvedTitle = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : fallbackTitle
            bodyLines = []
        }

        // Collapse excessive blank lines (max 2 consecutive newlines)
        var compact: [String] = []
        var blankRun = 0
        for line in bodyLines {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 && !compact.isEmpty {
                    compact.append("")
                }
            } else {
                blankRun = 0
                compact.append(line)
            }
        }
        while let last = compact.last, last.isEmpty { compact.removeLast() }

        return (title: resolvedTitle, body: compact.joined(separator: "\n"))
    }

    // MARK: - Helpers

    private static func convertHTMLListsToMarkdown(_ input: String) -> String {
        var text = input
        // Ordered lists <ol>...</ol>
        if let olRegex = try? NSRegularExpression(pattern: #"(?is)<ol\b[^>]*>(.*?)</ol>"#) {
            let ns = text as NSString
            let matches = olRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var out = ""
            var last = 0
            for m in matches {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let inner = ns.substring(with: m.range(at: 1))
                let items = extractListItems(from: inner)
                let md = items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                out += "\n\(md)\n"
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            text = out
        }
        // Unordered lists <ul>...</ul>
        if let ulRegex = try? NSRegularExpression(pattern: #"(?is)<ul\b[^>]*>(.*?)</ul>"#) {
            let ns = text as NSString
            let matches = ulRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            var out = ""
            var last = 0
            for m in matches {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let inner = ns.substring(with: m.range(at: 1))
                let items = extractListItems(from: inner)
                let md = items.map { "- \($0)" }.joined(separator: "\n")
                out += "\n\(md)\n"
                last = m.range.location + m.range.length
            }
            out += ns.substring(from: last)
            text = out
        }
        // Any stray <li>
        text = replaceRegex(text, pattern: #"(?is)<li\b[^>]*>(.*?)</li>"#, template: "\n- $1\n")
        return text
    }

    private static func extractListItems(from html: String) -> [String] {
        guard let liRegex = try? NSRegularExpression(pattern: #"(?is)<li\b[^>]*>(.*?)</li>"#) else {
            return []
        }
        let ns = html as NSString
        return liRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { m in
            ns.substring(with: m.range(at: 1))
                .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func convertInlineMarkdownToHTML(_ raw: String) -> String {
        var escaped = escapeHTML(raw)
        // Inline code `code`
        escaped = replaceRegex(escaped, pattern: #"`([^`\n]+)`"#, template: "<code>$1</code>")
        // Bold **text**
        escaped = replaceRegex(escaped, pattern: #"\*\*([^\*\n]+)\*\*"#, template: "<b>$1</b>")
        // Italic *text*
        escaped = replaceRegex(escaped, pattern: #"(?<!\*)\*([^\*\n]+)\*(?!\*)"#, template: "<i>$1</i>")
        // Links [label](url)
        escaped = replaceRegex(escaped, pattern: #"\[([^\]]+)\]\((https?://[^\)]+)\)"#, template: "<a href=\"$2\">$1</a>")
        return escaped
    }

    private static func isUnorderedListLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ")
    }

    private static func stripOrderedListPrefix(_ trimmed: String) -> String? {
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex && trimmed[idx].isASCII && trimmed[idx].isNumber {
            idx = trimmed.index(after: idx)
        }
        guard idx > trimmed.startIndex,
              idx < trimmed.endIndex,
              trimmed[idx] == "." else { return nil }
        let afterDot = trimmed.index(after: idx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " else { return nil }
        return String(trimmed[trimmed.index(after: afterDot)...])
    }

    private static func escapeHTML(_ s: String) -> String {
        s
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        var result = s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Numeric entities &#1234; and &#x1F600;
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = ""
                var last = 0
                for m in matches {
                    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    let token = ns.substring(with: m.range(at: 1))
                    let scalarVal: UInt32?
                    if token.hasPrefix("x") || token.hasPrefix("X") {
                        scalarVal = UInt32(token.dropFirst(), radix: 16)
                    } else {
                        scalarVal = UInt32(token, radix: 10)
                    }
                    if let v = scalarVal, let u = UnicodeScalar(v) {
                        out.append(Character(u))
                    } else {
                        out += ns.substring(with: m.range)
                    }
                    last = m.range.location + m.range.length
                }
                out += ns.substring(from: last)
                result = out
            }
        }
        return result
    }

    private static func replaceRegex(_ text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
