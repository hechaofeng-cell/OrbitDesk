import AppKit
import SwiftUI

enum MacTheme {
    // Semantic Apple HIG surfaces (adapts natively to macOS Light/Dark & Increase Contrast)
    static let canvasBackground = Color(nsColor: .textBackgroundColor)
    static let windowBackground = Color(nsColor: .windowBackgroundColor)
    static let controlSurface = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor).opacity(0.65)
    static let subtleFill = Color.primary.opacity(0.05)
    static let hoverFill = Color.primary.opacity(0.07)
    static let selectedFill = Color.primary.opacity(0.09)

    static let textPrimary = Color(nsColor: .labelColor)
    static let textSecondary = Color(nsColor: .secondaryLabelColor)
    static let textTertiary = Color(nsColor: .tertiaryLabelColor)

    static let editAmber = Color(nsColor: .systemOrange)
    static let highRiskRust = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.96, green: 0.48, blue: 0.34, alpha: 1)
            : NSColor(red: 0.66, green: 0.23, blue: 0.08, alpha: 1)
    })
    static let connectedGreen = Color(nsColor: .systemGreen)
    static let dangerRed = Color(nsColor: .systemRed)

    // Typography (native SF Pro + PingFang SC + SF Mono)
    static let sidebarItemFont = Font.system(size: 13, weight: .regular)
    static let sidebarGroupFont = Font.system(size: 11.5, weight: .semibold)
    static let bodyFont = Font.system(size: 14, weight: .regular)
    static let codeFont = Font.system(size: 12.5, weight: .regular, design: .monospaced)
    static let captionFont = Font.system(size: 11.5, weight: .regular)

    static func relativeDate(_ ms: Double) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: ms / 1000)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: date)
    }

    static func accentColor(hex: String?) -> Color {
        guard let hex else { return .accentColor }
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) else {
            return .accentColor
        }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

/// Lightweight, zero-dependency syntax highlighter for SwiftUI code blocks & Inspector code preview.
enum CodeHighlighter {
    private static let keywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "actor", "protocol", "extension",
        "import", "return", "if", "else", "guard", "switch", "case", "default", "for", "while",
        "in", "do", "try", "catch", "throw", "throws", "async", "await", "public", "private",
        "internal", "fileprivate", "static", "final", "override", "init", "self", "Self",
        "true", "false", "nil", "null", "undefined", "const", "function", "export", "from",
        "type", "interface", "implements", "extends", "new", "def", "class", "lambda", "with",
        "as", "pass", "None", "True", "False", "fn", "pub", "mut", "impl", "trait", "match",
        "use", "mod", "package", "defer", "go", "select", "chan", "SELECT", "FROM", "WHERE",
        "INSERT", "UPDATE", "DELETE", "CREATE", "TABLE", "JOIN"
    ]

    static func highlight(_ code: String, language: String?, colorScheme: ColorScheme) -> AttributedString {
        var result = AttributedString()
        let isDark = colorScheme == .dark

        let plainColor = isDark ? Color(red: 0.90, green: 0.91, blue: 0.94) : Color(red: 0.14, green: 0.16, blue: 0.20)
        let keywordColor = isDark ? Color(red: 0.99, green: 0.45, blue: 0.65) : Color(red: 0.67, green: 0.09, blue: 0.56)
        let stringColor = isDark ? Color(red: 0.99, green: 0.52, blue: 0.44) : Color(red: 0.77, green: 0.10, blue: 0.09)
        let commentColor = isDark ? Color(red: 0.50, green: 0.55, blue: 0.62) : Color(red: 0.42, green: 0.47, blue: 0.52)
        let numberColor = isDark ? Color(red: 0.82, green: 0.74, blue: 0.42) : Color(red: 0.11, green: 0.00, blue: 0.81)
        let typeColor = isDark ? Color(red: 0.58, green: 0.84, blue: 0.98) : Color(red: 0.08, green: 0.43, blue: 0.58)

        let lines = code.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (lineIdx, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("--") {
                var attr = AttributedString(line)
                attr.foregroundColor = commentColor
                result.append(attr)
            } else {
                result.append(tokenizeLine(
                    line,
                    plain: plainColor,
                    keyword: keywordColor,
                    string: stringColor,
                    comment: commentColor,
                    number: numberColor,
                    type: typeColor
                ))
            }
            if lineIdx < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private static func tokenizeLine(
        _ line: String,
        plain: Color,
        keyword: Color,
        string: Color,
        comment: Color,
        number: Color,
        type: Color
    ) -> AttributedString {
        var out = AttributedString()
        let chars = Array(line)
        var i = 0

        func append(_ s: String, _ color: Color) {
            var a = AttributedString(s)
            a.foregroundColor = color
            out.append(a)
        }

        while i < chars.count {
            let c = chars[i]

            // Inline // comment
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                append(String(chars[i...]), comment)
                break
            }

            // String literals
            if c == "\"" || c == "'" || c == "`" {
                let quote = c
                var j = i + 1
                while j < chars.count {
                    if chars[j] == "\\" && j + 1 < chars.count {
                        j += 2
                        continue
                    }
                    if chars[j] == quote {
                        j += 1
                        break
                    }
                    j += 1
                }
                append(String(chars[i..<j]), string)
                i = j
                continue
            }

            // Numbers
            if c.isNumber && (i == 0 || !(chars[i - 1].isLetter || chars[i - 1] == "_")) {
                var j = i + 1
                while j < chars.count && (chars[j].isNumber || chars[j] == "." || chars[j] == "x" || chars[j].isHexDigit) {
                    j += 1
                }
                append(String(chars[i..<j]), number)
                i = j
                continue
            }

            // Identifiers / Keywords / Types
            if c.isLetter || c == "_" || c == "@" {
                var j = i + 1
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") {
                    j += 1
                }
                let word = String(chars[i..<j])
                if word.hasPrefix("@") || keywords.contains(word) {
                    append(word, keyword)
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    append(word, type)
                } else {
                    append(word, plain)
                }
                i = j
                continue
            }

            // Punctuation / whitespace
            var j = i + 1
            while j < chars.count {
                let next = chars[j]
                if next.isLetter || next.isNumber || next == "_" || next == "@" || next == "\"" || next == "'" || next == "`" || next == "/" {
                    break
                }
                j += 1
            }
            append(String(chars[i..<j]), plain)
            i = j
        }
        return out
    }
}

struct HoverHighlightModifier: ViewModifier {
    var cornerRadius: CGFloat = 6
    var fill: Color = MacTheme.hoverFill
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(hovered ? fill : .clear)
            )
            .onHover { hovered = $0 }
    }
}

/// AppKit cursor-rect backed view that reliably shows the macOS pointing hand cursor without leaking NSCursor stack.
private struct PointingHandCursorView: NSViewRepresentable {
    final class CursorNSView: NSView {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            nil // Never intercept mouse clicks or scrolling
        }
    }

    func makeNSView(context: Context) -> CursorNSView {
        CursorNSView()
    }

    func updateNSView(_ nsView: CursorNSView, context: Context) {
        // AppKit resets cursor rects on layout. Content-only changes need no invalidation.
    }
}

extension View {
    func macHover(cornerRadius: CGFloat = 6, fill: Color = MacTheme.hoverFill) -> some View {
        modifier(HoverHighlightModifier(cornerRadius: cornerRadius, fill: fill))
    }

    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        overlay {
            if enabled {
                PointingHandCursorView()
                    .allowsHitTesting(false)
            }
        }
    }
}

extension String {
    /// Shortens `/Users/<name>/...` to `~/...` for clean macOS path display.
    var abbreviatedHomePath: String {
        let home = NSHomeDirectory()
        if self == home { return "~" }
        if hasPrefix(home + "/") {
            return "~" + dropFirst(home.count)
        }
        return self
    }
}

struct SidebarPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.055 : 0.11),
                       value: configuration.isPressed)
    }
}
