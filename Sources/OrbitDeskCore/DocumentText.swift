import Foundation

/// Large document sectioning, minimal diff block extraction, and Markdown file link parsing.
public enum DocumentText {
    /// Splits large text into chunks without losing characters or breaking CRLF / UTF-16 surrogate boundaries.
    public static func sections(_ text: String, size: Int = 48_000) -> [String] {
        guard !text.isEmpty else { return [""] }
        let utf16 = text.utf16
        let total = utf16.count
        var result: [String] = []
        var offset = 0

        while offset < total {
            var endOffset = min(offset + size, total)
            if endOffset < total {
                let startIdx = utf16.index(utf16.startIndex, offsetBy: offset)
                let endIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
                let slice = utf16[startIdx..<endIdx]
                // Try breaking on the last newline past the midpoint
                let half = size / 2
                if let nlPos = slice.lastIndex(of: 0x0A) {
                    let dist = utf16.distance(from: startIdx, to: nlPos)
                    if dist > half {
                        endOffset = offset + dist + 1
                    }
                }
                if endOffset < total {
                    let prevUnit = utf16[utf16.index(utf16.startIndex, offsetBy: endOffset - 1)]
                    // Keep CRLF or UTF-16 high surrogate pairs intact
                    if prevUnit == 0x0D || (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) {
                        endOffset += 1
                    }
                }
            }
            let sIdx = utf16.index(utf16.startIndex, offsetBy: offset)
            let eIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
            result.append(String(utf16[sIdx..<eIdx]) ?? "")
            offset = endOffset
        }

        return result.isEmpty ? [""] : result
    }

    public struct DiffBlock: Equatable, Sendable {
        public let before: String
        public let after: String
    }

    public static func changedBlock(before: String, after: String, limit: Int = 5000) -> DiffBlock {
        let a = Array(before)
        let b = Array(after)
        var first = 0
        while first < a.count && first < b.count && a[first] == b[first] {
            first += 1
        }
        var last = 0
        let maxSuffix = min(a.count, b.count) - first
        while last < maxSuffix && a[a.count - 1 - last] == b[b.count - 1 - last] {
            last += 1
        }

        func slice(_ chars: [Character]) -> String {
            let end = chars.count - last
            guard end > first else { return "" }
            let count = end - first
            let capped = min(count, limit)
            let str = String(chars[first..<(first + capped)])
            return count > limit ? str + "…" : str
        }

        return DiffBlock(before: slice(a), after: slice(b))
    }

    /// Extracts a safe local/relative file path from a Markdown link, file:// URI, or `path:line:col` reference.
    public static func fileLink(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value.hasPrefix("#") || value.hasPrefix("//") {
            return ""
        }
        // Reject URL schemes other than file:///
        if value.range(of: #"^[A-Za-z0-9_.+-]+\.[A-Za-z0-9]+:\d+(?::\d+)?$"#, options: .regularExpression) == nil,
           let schemeRange = value.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) {
            let prefix = value[schemeRange].lowercased()
            if prefix != "file:" || !value.lowercased().hasPrefix("file:///") {
                return ""
            }
        }
        var clean = value
        if clean.lowercased().hasPrefix("file://") {
            clean = String(clean.dropFirst("file://".count))
        }
        if let queryOrHash = clean.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            clean = String(clean[..<queryOrHash])
        }
        if let lineSuffix = clean.range(of: #":\d+(?::\d+)?$"#, options: .regularExpression) {
            clean.removeSubrange(lineSuffix)
        }
        guard let decoded = clean.removingPercentEncoding else { return "" }
        if decoded.unicodeScalars.contains(where: { $0.value < 0x20 }) {
            return ""
        }
        return decoded
    }

    public static let inlineCodeFileRegex = try! NSRegularExpression(
        pattern: #"\.(?:md|markdown|txt|csv|json|log|pdf|png|jpg|jpeg|webp|gif|docx?|xlsx?|pptx?|py|js|jsx|tsx?|vue|swift|html|css|java|go|rs|yaml|yml|sh|toml|c|cpp|h|m|mm)(?::\d+(?::\d+)?)?$"#,
        options: [.caseInsensitive]
    )

    public static func isInlineFileReference(_ token: String) -> Bool {
        let range = NSRange(token.startIndex..<token.endIndex, in: token)
        return inlineCodeFileRegex.firstMatch(in: token, options: [], range: range) != nil
    }
}
