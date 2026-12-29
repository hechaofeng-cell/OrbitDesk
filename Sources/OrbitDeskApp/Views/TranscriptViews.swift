import AppKit
import OrbitDeskCore
import SwiftUI

enum TranscriptRow: Identifiable {
    case message(ChatMessage)
    case tools(id: String, commands: [String])

    var id: String {
        switch self {
        case .message(let m): m.id.uuidString
        case .tools(let id, _): id
        }
    }

    static func group(_ messages: [ChatMessage]) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        for msg in messages {
            if msg.role == .assistant {
                let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("::browser-complete{title=\""), trimmed.hasSuffix("\"}") {
                    continue
                }
            }
            if msg.role == .tool {
                if case .tools(let id, var cmds) = rows.last {
                    cmds.append(msg.text)
                    rows[rows.count - 1] = .tools(id: id, commands: cmds)
                } else {
                    rows.append(.tools(id: "tools-\(msg.id.uuidString)", commands: [msg.text]))
                }
            } else {
                rows.append(.message(msg))
            }
        }
        return rows
    }
}

struct TranscriptListView: View {
    let messages: [ChatMessage]
    let onOpenFile: (String) -> Void
    let onForkTurn: ((String) -> Void)?
    var onReusePrompt: ((String) -> Void)? = nil
    var highlightedTurnId: UUID? = nil
    var onUserTurnAppear: ((UUID) -> Void)? = nil

    var body: some View {
        let rows = TranscriptRow.group(messages)
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(rows) { row in
                switch row {
                case .tools(_, let commands):
                    ToolGroupCard(commands: commands)
                case .message(let msg):
                    switch msg.role {
                    case .user:
                        UserBubbleView(
                            text: msg.text,
                            attachments: msg.attachments,
                            isHighlighted: highlightedTurnId == msg.id,
                            onReusePrompt: onReusePrompt
                        )
                        .id("turn-\(msg.id.uuidString)")
                        .onAppear {
                            onUserTurnAppear?(msg.id)
                        }
                    case .assistant:
                        AssistantTurnView(
                            text: msg.text,
                            turnId: msg.turn,
                            onOpenFile: onOpenFile,
                            onForkTurn: onForkTurn
                        )
                    case .file:
                        FileChangeChip(path: msg.text, onOpen: { onOpenFile(msg.text) })
                    case .notice:
                        Text(msg.text)
                            .font(.system(size: 12.5))
                            .foregroundStyle(MacTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    case .tool:
                        EmptyView()
                    }
                }
            }
        }
    }
}

/// Native AppKit read-only NSTextView for reliable macOS drag-selection (I-beam cursor,
/// character/word/paragraph selection, ⌘C, and context menu) inside SwiftUI ScrollViews.
struct SelectableBubbleText: NSViewRepresentable {
    let text: String
    var font: NSFont = .systemFont(ofSize: 14, weight: .regular)
    var lineSpacing: CGFloat = 4
    var textColor: NSColor = .labelColor

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.lineBreakMode = .byWordWrapping
        tv.textContainer?.widthTracksTextView = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        tv.textStorage?.setAttributedString(makeAttributedString())
        return tv
    }

    func updateNSView(_ nsView: NSTextView, context: Context) {
        if nsView.string != text {
            nsView.textStorage?.setAttributedString(makeAttributedString())
        } else {
            nsView.textColor = textColor
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        let maxWidth: CGFloat
        if let w = proposal.width, w.isFinite, w > 0 {
            maxWidth = max(w, 24)
        } else {
            maxWidth = 540
        }
        return Self.measure(attributed: makeAttributedString(), maxWidth: maxWidth)
    }

    private func makeAttributedString() -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph
            ]
        )
    }

    private static func measure(attributed: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        let extra = layoutManager.extraLineFragmentRect
        let measuredHeight = max(used.height, extra.height > 0 ? extra.maxY : 0)
        return CGSize(
            width: min(maxWidth, ceil(used.width) + 2),
            height: max(ceil(measuredHeight), 20)
        )
    }
}

private struct UserBubbleView: View {
    let text: String
    var attachments: [AttachmentSummary] = []
    var isHighlighted: Bool = false
    var onReusePrompt: ((String) -> Void)? = nil

    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        HStack {
            Spacer(minLength: 72)
            VStack(alignment: .trailing, spacing: 5) {
                if !attachments.isEmpty {
                    SentAttachmentPills(attachments: attachments)
                }

                if !text.isEmpty {
                    SelectableBubbleText(text: text)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.accentColor.opacity(isHighlighted ? 0.22 : 0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.accentColor.opacity(isHighlighted ? 0.65 : 0.16), lineWidth: isHighlighted ? 1.4 : 0.75)
                        )
                        .animation(.easeOut(duration: 0.25), value: isHighlighted)

                    HStack(spacing: 10) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(copied ? MacTheme.connectedGreen : MacTheme.textTertiary)
                                .pointingHandCursor()
                        }
                        .buttonStyle(.plain)

                        if let onReusePrompt {
                            Button {
                                onReusePrompt(text)
                            } label: {
                                Label("填入输入框", systemImage: "arrow.uturn.left")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .pointingHandCursor()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.trailing, 4)
                    .opacity(hovered || copied ? 1 : 0.45)
                    .animation(.easeOut(duration: 0.15), value: hovered)
                }
            }
            .onHover { hovered = $0 }
        }
        .padding(.top, 6)
    }
}

struct FileChangeChip: View {
    let path: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text("查看文件")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MacTheme.textSecondary)
                Text(path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(MacTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(MacTheme.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(MacTheme.hairline, lineWidth: 0.75)
            )
            .macHover(cornerRadius: 8)
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
    }
}

struct ToolGroupCard: View {
    let commands: [String]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.18)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textTertiary)
                        .frame(width: 10)
                    Image(systemName: "terminal")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MacTheme.textSecondary)
                    Text("执行详情 · \(commands.count) 条")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MacTheme.textSecondary)
                    if !expanded, let latest = commands.last {
                        Text(latest.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(MacTheme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .pointingHandCursor()
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().opacity(0.55)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(commands.enumerated()), id: \.offset) { idx, cmd in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .frame(width: 20, alignment: .trailing)
                                    .padding(.top, 1)
                                Text(cmd)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(MacTheme.textPrimary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            if idx < commands.count - 1 {
                                Divider().opacity(0.35).padding(.leading, 36)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(MacTheme.hairline, lineWidth: 0.75)
        )
    }
}

private struct AssistantTurnView: View {
    let text: String
    let turnId: String?
    let onOpenFile: (String) -> Void
    let onForkTurn: ((String) -> Void)?

    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RichMarkdownView(markdown: text, onOpenFile: onOpenFile)

            HStack(spacing: 12) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5))
                        .foregroundStyle(copied ? MacTheme.connectedGreen : MacTheme.textTertiary)
                        .pointingHandCursor()
                }
                .buttonStyle(.plain)

                if let onForkTurn, let turnId, !turnId.isEmpty {
                    Button {
                        onForkTurn(turnId)
                    } label: {
                        Label("从此轮分支", systemImage: "arrow.triangle.branch")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textTertiary)
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                }
            }
            .opacity(hovered || copied ? 1 : 0.45)
            .animation(.easeOut(duration: 0.15), value: hovered)
        }
        .padding(.vertical, 4)
        .onHover { hovered = $0 }
    }
}

// MARK: - Rich Native SwiftUI Markdown Renderer (Headings, Lists, Tables, Blockquotes, Syntax-Highlighted Code Cards, File Links)

struct RichMarkdownView: View {
    let markdown: String
    var imageBaseDirectory: String? = nil
    var noteRelativePath: String? = nil
    let onOpenFile: (String) -> Void

    var body: some View {
        let blocks = MarkdownBlock.parse(markdown)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    inlineText(content)
                        .font(.system(size: headingSize(level), weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                        .padding(.top, level <= 2 ? 6 : 3)
                case .paragraph(let content):
                    inlineText(content)
                        .font(MacTheme.bodyFont)
                        .lineSpacing(4.5)
                        .foregroundStyle(MacTheme.textPrimary)
                case .image(let alt, let source):
                    MarkdownImageCard(
                        alt: alt,
                        source: source,
                        baseDirectory: imageBaseDirectory,
                        noteRelativePath: noteRelativePath
                    )
                case .code(let lang, let code):
                    CodeBlockCard(language: lang, code: code)
                case .quote(let content):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.6))
                            .frame(width: 3)
                        inlineText(content)
                            .font(.system(size: 13.5))
                            .lineSpacing(4)
                            .foregroundStyle(MacTheme.textSecondary)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                    .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .list(let ordered, let items):
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(ordered ? "\(idx + 1)." : "•")
                                    .font(.system(size: 13.5, weight: .medium, design: ordered ? .monospaced : .default))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .frame(minWidth: ordered ? 20 : 10, alignment: .trailing)
                                inlineText(item)
                                    .font(MacTheme.bodyFont)
                                    .lineSpacing(4)
                                    .foregroundStyle(MacTheme.textPrimary)
                            }
                        }
                    }
                    .padding(.leading, 4)
                case .table(let headers, let rows):
                    MarkdownTableView(headers: headers, rows: rows, onOpenFile: onOpenFile)
                case .divider:
                    Divider().padding(.vertical, 4)
                }
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "orbitdesk-file" {
                let raw = url.absoluteString.replacingOccurrences(of: "orbitdesk-file://open?path=", with: "")
                if let decoded = raw.removingPercentEncoding, !decoded.isEmpty {
                    onOpenFile(decoded)
                }
                return .handled
            }
            if url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
                return .handled
            }
            let filePath = DocumentText.fileLink(url.absoluteString)
            if !filePath.isEmpty {
                onOpenFile(filePath)
                return .handled
            }
            return .systemAction
        })
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 20
        case 2: 17
        case 3: 15.5
        default: 14.5
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let prepared = rewriteInlineFileLinks(raw)
        if let attr = try? AttributedString(
            markdown: prepared,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return Text(attr)
        }
        return Text(raw)
    }

    /// Converts inline `file.ext` code spans and local Markdown links into clickable `orbitdesk-file://` links.
    private func rewriteInlineFileLinks(_ text: String) -> String {
        var result = ""
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            // Markdown link [label](target)
            if chars[i] == "[" {
                if let closeBracket = chars[(i + 1)...].firstIndex(of: "]"),
                   closeBracket + 1 < chars.count,
                   chars[closeBracket + 1] == "(",
                   let closeParen = chars[(closeBracket + 2)...].firstIndex(of: ")") {
                    let label = String(chars[(i + 1)..<closeBracket])
                    let target = String(chars[(closeBracket + 2)..<closeParen])
                    let lower = target.lowercased()
                    if lower.hasPrefix("wikilink:") {
                        if let encoded = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                            result += "[\(label)](orbitdesk-file://open?path=\(encoded))"
                            i = closeParen + 1
                            continue
                        }
                    } else if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
                        let resolved = DocumentText.fileLink(target)
                        if !resolved.isEmpty,
                           let encoded = resolved.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                            result += "[\(label)](orbitdesk-file://open?path=\(encoded))"
                            i = closeParen + 1
                            continue
                        }
                    }
                }
            }

            // Inline backtick `foo/bar.swift:12`
            if chars[i] == "`" {
                if let closeTick = chars[(i + 1)...].firstIndex(of: "`") {
                    let token = String(chars[(i + 1)..<closeTick])
                    if !token.isEmpty && DocumentText.isInlineFileReference(token) {
                        let resolved = DocumentText.fileLink(token)
                        if !resolved.isEmpty,
                           let encoded = resolved.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                            result += "[`\(token)`](orbitdesk-file://open?path=\(encoded))"
                            i = closeTick + 1
                            continue
                        }
                    }
                    result += "`\(token)`"
                    i = closeTick + 1
                    continue
                }
            }

            result.append(chars[i])
            i += 1
        }
        return result
    }
}

private struct CodeBlockCard: View {
    let language: String
    let code: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "代码" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(MacTheme.textTertiary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copied ? "已拷贝" : "拷贝")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(copied ? MacTheme.connectedGreen : MacTheme.textSecondary)
                    .pointingHandCursor()
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))

            Divider().opacity(0.45)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(CodeHighlighter.highlight(code, language: language, colorScheme: colorScheme))
                    .font(MacTheme.codeFont)
                    .lineSpacing(4)
                    .padding(12)
                    .textSelection(.enabled)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.968))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(MacTheme.hairline, lineWidth: 0.75)
        )
    }
}

private struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]
    let onOpenFile: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                        Text(h)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(MacTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(MacTheme.subtleFill)
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    GridRow {
                        ForEach(0..<headers.count, id: \.self) { cIdx in
                            let val = cIdx < row.count ? row[cIdx] : ""
                            Text(val)
                                .font(.system(size: 12.5))
                                .foregroundStyle(MacTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if rIdx < rows.count - 1 {
                        Divider().opacity(0.4).gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(MacTheme.hairline, lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

private struct MarkdownImageCard: View {
    let alt: String
    let source: String
    let baseDirectory: String?
    let noteRelativePath: String?

    private var remoteURL: URL? {
        let lower = source.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        return URL(string: source)
    }

    private var localFileURL: URL? {
        guard remoteURL == nil else { return nil }
        let base = baseDirectory ?? ""
        return WorkbenchStorage.resolveNoteImageURL(source, workspacePath: base, noteRelativePath: noteRelativePath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let localURL = localFileURL, let nsImage = NSImage(contentsOf: localURL) {
                Button {
                    NSWorkspace.shared.open(localURL)
                } label: {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 640, maxHeight: 420, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(MacTheme.hairline, lineWidth: 0.75)
                        )
                        .pointingHandCursor()
                }
                .buttonStyle(.plain)
                .help("点按在预览中查看原图：\(localURL.lastPathComponent)")
            } else if let url = remoteURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 640, maxHeight: 420, alignment: .leading)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(MacTheme.hairline, lineWidth: 0.75)
                            )
                    case .failure:
                        missingPlaceholder("无法加载远程图片：\(source)")
                    default:
                        ProgressView()
                            .controlSize(.small)
                            .padding(16)
                    }
                }
            } else {
                missingPlaceholder("未找到图片文件：\(source)")
            }

            if !alt.isEmpty && alt != "图片" && alt != "截图" {
                Text(alt)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textTertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func missingPlaceholder(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 12))
                .foregroundStyle(MacTheme.textTertiary)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(MacTheme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private enum MarkdownBlock {
    case heading(Int, String)
    case paragraph(String)
    case image(String, String)
    case code(String, String)
    case quote(String)
    case list(Bool, [String])
    case table([String], [[String]])
    case divider

    static func parse(_ source: String) -> [MarkdownBlock] {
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
            var paraLines: [String] = []
            while i < lines.count {
                let cur = lines[i]
                let t = cur.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || t.hasPrefix("#") || t.hasPrefix(">")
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

    private static func parseImageLine(_ s: String) -> (alt: String, source: String)? {
        guard s.hasPrefix("!["),
              s.hasSuffix(")"),
              let mid = s.range(of: "](") else { return nil }
        let alt = String(s[s.index(s.startIndex, offsetBy: 2)..<mid.lowerBound])
        let rawTarget = String(s[mid.upperBound..<s.index(before: s.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        let source = rawTarget.split(separator: " ", maxSplits: 1).first.map(String.init) ?? rawTarget
        guard !source.isEmpty else { return nil }
        return (alt, source)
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
