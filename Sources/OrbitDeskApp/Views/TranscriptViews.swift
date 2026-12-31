import AppKit
import OrbitDeskCore
import SwiftUI

struct TranscriptListView: View {
    let messages: [ChatMessage]
    let project: String?
    let live: Bool
    let onOpenFile: (String) -> Void
    let onForkTurn: ((String) -> Void)?
    var onReusePrompt: ((String) -> Void)? = nil
    var highlightedTurnId: UUID? = nil
    var onUserTurnAppear: ((UUID) -> Void)? = nil

    var body: some View {
        let previewID = messages.last(where: { $0.activity?.kind == .command && $0.activity?.output.isEmpty == false })?.id
        LazyVStack(alignment: .leading, spacing: 13) {
            ForEach(messages) { msg in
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
                    if !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("::browser-complete{") {
                        AssistantTurnView(text: msg.text, turnId: msg.turn, usage: msg.usage, project: project,
                                          onOpenFile: onOpenFile, onForkTurn: onForkTurn)
                    }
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
                    ToolActivityView(activity: msg.activity ?? ToolActivity(title: msg.text),
                                     project: project, onOpen: onOpenFile, live: live, preview: previewID == msg.id)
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
        let measuredHeight = attributed.string.hasSuffix("\n") ? max(used.height, extra.maxY) : used.height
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
                    SelectableBubbleText(text: text.trimmingCharacters(in: .newlines))
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color.accentColor.opacity(isHighlighted ? 0.22 : 0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(Color.accentColor.opacity(isHighlighted ? 0.65 : 0), lineWidth: isHighlighted ? 1.4 : 0.75)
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
                    .opacity(hovered || copied ? 1 : 0)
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

private struct AssistantTurnView: View {
    let text: String
    let turnId: String?
    let usage: ReplyUsage?
    let project: String?
    let onOpenFile: (String) -> Void
    let onForkTurn: ((String) -> Void)?

    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RichMarkdownView(markdown: text, transcriptProject: project, onOpenFile: onOpenFile)
            if let usage { ReplyUsageLine(usage: usage) }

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
            .opacity(hovered || copied ? 1 : 0)
            .frame(height: 6, alignment: .top)
            .animation(.easeOut(duration: 0.15), value: hovered)
        }
        .padding(.top, 3)
        .onHover { hovered = $0 }
    }
}

// MARK: - Rich Native SwiftUI Markdown Renderer (Headings, Lists, Tables, Blockquotes, Syntax-Highlighted Code Cards, File Links)

struct RichMarkdownView: View {
    let markdown: String
    var transcriptProject: String? = nil
    var imageBaseDirectory: String? = nil
    var noteRelativePath: String? = nil
    let onOpenFile: (String) -> Void

    var body: some View {
        let blocks = MarkdownBlock.parse(markdown)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    inlineText(content, size: headingSize(level), bold: true)
                        .font(.system(size: headingSize(level), weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                        .padding(.top, level <= 2 ? 6 : 3)
                case .paragraph(let content):
                    inlineText(content)
                        .font(MacTheme.bodyFont)
                        .lineSpacing(4.5)
                        .foregroundStyle(MacTheme.textPrimary)
                case .image(let alt, let source):
                    if let transcriptProject, !source.contains("://") {
                        TranscriptImage(path: source.removingPercentEncoding ?? source, project: transcriptProject, onOpen: onOpenFile)
                    } else {
                        MarkdownImageCard(
                            alt: alt,
                            source: source,
                            baseDirectory: imageBaseDirectory,
                            noteRelativePath: noteRelativePath
                        )
                    }
                case .code(let lang, let code):
                    CodeBlockCard(language: lang, code: code)
                case .quote(let content):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.6))
                            .frame(width: 3)
                        inlineText(content, size: 13.5)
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

    @ViewBuilder
    private func inlineText(_ raw: String, size: CGFloat = 14, bold: Bool = false) -> some View {
        if let math = MarkdownMath(raw) {
            MathText(content: math, prepared: rewriteInlineFileLinks(math.markdown), size: size, bold: bold)
        } else {
            nativeText(raw)
        }
    }

    private func nativeText(_ raw: String) -> Text {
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
    @ViewBuilder
    private func tableText(_ text: String, bold: Bool = false) -> some View {
        if let math = MarkdownMath(text) {
            MathText(content: math, prepared: math.markdown, size: 12.5, bold: bold)
                .frame(width: 180)
        } else {
            Text(text)
        }
    }

    let headers: [String]
    let rows: [[String]]
    let onOpenFile: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                        tableText(h, bold: true)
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
                            tableText(val)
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

    @State private var localImage: NSImage?
    @State private var loadedURL: URL?

    private var localFileURL: URL? {
        guard remoteURL == nil else { return nil }
        let base = baseDirectory ?? ""
        return WorkbenchStorage.resolveNoteImageURL(source, workspacePath: base, noteRelativePath: noteRelativePath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let localURL = loadedURL, let nsImage = localImage {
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
        .task(id: localFileURL) {
            let url = localFileURL
            loadedURL = nil
            localImage = nil
            guard let url else { return }
            let bytes = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
            guard !Task.isCancelled, let bytes else { return }
            localImage = NSImage(data: bytes)
            loadedURL = url
        }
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

struct ReplyUsageLine: View {
    let usage: ReplyUsage
    @State private var expanded = false

    private var details: String {
        var lines = ["本轮合计 \(usage.total.formatted()) tokens"]
        if let cached = usage.cached { lines.append("缓存输入 \(cached.formatted())") }
        if let reasoning = usage.reasoning { lines.append("推理输出 \(reasoning.formatted())") }
        if let seconds = usage.seconds {
            lines.append("计时 \(seconds.formatted(.number.precision(.fractionLength(1)))) 秒")
            if usage.excludedToolSeconds > 0 {
                lines.append("已扣除工具执行 \(usage.excludedToolSeconds.formatted(.number.precision(.fractionLength(1)))) 秒")
            }
            lines.append("输出 token ÷ 计时，含模型等待时间。")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    Text("输入 \(usage.input.formatted())")
                    Text("输出 \(usage.output.formatted())")
                    Text("·")
                    Text("\(usage.total.formatted()) tokens")
                    if let rate = usage.rate {
                        Text("·")
                        Image(systemName: "speedometer")
                        Text(usage.excludedToolSeconds > 0 ? "估算均速" : "整轮均速")
                        Text("\(rate.formatted(.number.precision(.fractionLength(1)))) tok/s")
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(details)
            if expanded { Text(details).textSelection(.enabled) }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(MacTheme.textSecondary)
    }
}
