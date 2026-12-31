import AppKit
import OrbitDeskCore
import SwiftUI
import WebKit

@MainActor
final class DocumentEditorHandle {
    var wordView: WKWebView?
    var serialize: (() async throws -> Data)?
    var requestSelection: (() -> Void)?
}

struct InspectorView: View {
    @Environment(AppModel.self) private var model
    var host: String
    @Bindable var chat: ChatState

    var body: some View {
        HSplitView {
            // Left: Recursive Local / Remote SSH File Directory Tree
            if chat.showFileTree {
                FileTreeSidebarView(
                    host: host,
                    cwd: chat.cwd,
                    activeFile: chat.activeTab,
                    onSelectFile: { relPath in
                        model.openFileInInspector(relPath)
                    }
                )
                .frame(minWidth: 175, idealWidth: 215, maxWidth: 320, maxHeight: .infinity)
            }

            // Right: Multi-tab Document Preview & Editor
            VStack(spacing: 0) {
                // Compact macOS Tab Strip
                HStack(spacing: 2) {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            chat.showFileTree.toggle()
                        }
                    } label: {
                        Image(systemName: "list.bullet.indent")
                            .font(.system(size: 12))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(chat.showFileTree ? Color.accentColor : MacTheme.textSecondary)
                    .macHover(cornerRadius: 6)
                    .pointingHandCursor()
                    .help(chat.showFileTree ? "隐藏目录树" : "显示目录树")

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(chat.openTabs, id: \.self) { tab in
                                InspectorTabPill(
                                    title: tab == "." ? "项目文件" : (tab as NSString).lastPathComponent,
                                    fullPath: tab,
                                    isActive: chat.activeTab == tab,
                                    isDirty: chat.dirtyTabs.contains(tab),
                                    onSelect: { chat.activeTab = tab },
                                    onClose: { model.closeTab(tab) }
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Spacer(minLength: 4)

                    // One-click expand / restore split view
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            chat.inspectorExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: chat.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MacTheme.textSecondary)
                    .macHover(cornerRadius: 6)
                    .pointingHandCursor()
                    .help(chat.inspectorExpanded ? "返回分栏" : "放大占满工作区")

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            chat.inspectorExpanded = false
                            chat.inspectorOpen = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MacTheme.textSecondary)
                    .macHover(cornerRadius: 6)
                    .pointingHandCursor()
                    .help("收起面板（保留所有标签）")
                }
                .padding(.horizontal, 8)
                .frame(height: 36)
                .background(MacTheme.windowBackground)

                Divider().opacity(0.6)

                // Keep mounted DocumentPanes alive across tab switches
                ZStack {
                    ForEach(chat.openTabs, id: \.self) { tab in
                        let isTabVisible = chat.inspectorOpen && chat.activeTab == tab
                        if let pane = chat.panes[tab] {
                            DocumentPaneView(
                                host: host,
                                cwd: chat.cwd,
                                file: tab,
                                isVisible: isTabVisible,
                                onOpenFile: { next in model.openFileInInspector(next) },
                                onDirtyChanged: { dirty in
                                    guard chat.panes[tab] === pane else { return }
                                    if dirty {
                                        chat.dirtyTabs.insert(tab)
                                    } else {
                                        chat.dirtyTabs.remove(tab)
                                    }
                                },
                                onAskAI: { selected in
                                    chat.inspectorExpanded = false
                                    model.quoteSelectionToComposer(selected, file: tab)
                                },
                                state: pane
                            )
                            .id(ObjectIdentifier(pane))
                            .opacity(isTabVisible ? 1 : 0)
                            .allowsHitTesting(isTabVisible)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            .background(MacTheme.canvasBackground)
        }
    }
}

private struct InspectorTabPill: View {
    let title: String
    let fullPath: String
    let isActive: Bool
    let isDirty: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 4) {
                    if isDirty {
                        Circle()
                            .fill(MacTheme.editAmber)
                            .frame(width: 6, height: 6)
                    }
                    Text(title)
                        .font(.system(size: 12, weight: isActive ? .medium : .regular))
                        .foregroundStyle(isActive ? MacTheme.textPrimary : MacTheme.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: 130, alignment: .leading)
                }
                .pointingHandCursor()
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(MacTheme.textTertiary)
                    .frame(width: 14, height: 14)
                    .pointingHandCursor()
            }
            .buttonStyle(.plain)
            .opacity(hovered || isActive ? 1 : 0.001)
            .help("关闭 \(title)")
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive ? MacTheme.canvasBackground : (hovered ? MacTheme.hoverFill : .clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(isActive ? MacTheme.hairline : .clear, lineWidth: 0.75)
        )
        .onHover { hovered = $0 }
        .help(fullPath)
    }
}

@MainActor @Observable
final class DocumentPaneState {
    var result: FileResult?
    var pendingDisk: FileResult?
    var history: [FileResult] = []
    var isDirty = false
    var isSaving = false
    var isEditingMarkdown = false
    var showDiff = false
    var parts: [String] = [""]
    var currentPage: Int = 0
    var errorMessage = ""
    var noticeMessage = ""
    var lastSyncText = ""
    var reloadToken = 0
    var editorHandle = DocumentEditorHandle()

    var pdfEdits: [PdfEdit] = []
}

struct DocumentPaneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    let host: String
    let cwd: String
    let file: String
    let isVisible: Bool
    let onOpenFile: (String) -> Void
    let onDirtyChanged: (Bool) -> Void
    let onAskAI: (String) -> Void

    @Bindable var state: DocumentPaneState

    private var relativePath: String {
        file.hasPrefix(cwd + "/") ? String(file.dropFirst(cwd.count + 1)) : file
    }

    private var parentPath: String {
        if relativePath == "." || !relativePath.contains("/") { return "." }
        let p = (relativePath as NSString).deletingLastPathComponent
        return p.isEmpty ? "." : p
    }

    private func childPath(_ next: String) -> String {
        if relativePath == "." || next.hasPrefix("/") { return next }
        return "\(relativePath)/\(next)"
    }

    private func siblingPath(_ href: String) -> String {
        if href.hasPrefix("/") { return href }
        if parentPath == "." { return href }
        return "\(parentPath)/\(href)"
    }

    private var currentRequest: FileRequest {
        FileRequest(host: host, cwd: cwd, file: file)
    }

    private var isMarkdown: Bool { state.result?.kind == .markdown }
    private var isOffice: Bool { state.result?.kind == .docx || state.result?.kind == .pdf }
    private var isEditable: Bool { state.result?.kind.isEditable == true }

    var body: some View {
        VStack(spacing: 0) {
            // Slim Context Action Bar
            HStack(spacing: 6) {
                Button {
                    onOpenFile(parentPath)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacTheme.textSecondary)
                .macHover(cornerRadius: 5)
                .pointingHandCursor(file != ".")
                .disabled(file == ".")
                .help("返回上一级")

                Text(state.isDirty ? "未保存更改" : (state.lastSyncText.isEmpty ? "读取中…" : "已同步 · \(state.lastSyncText)"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(state.isDirty ? MacTheme.editAmber : MacTheme.textTertiary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if isMarkdown {
                    Button(state.isEditingMarkdown ? "预览" : "编辑") {
                        state.isEditingMarkdown.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor()

                    if state.isDirty || !state.history.isEmpty {
                        Button("对比") {
                            state.showDiff.toggle()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .pointingHandCursor()
                    }
                }

                if isMarkdown || isOffice || state.result?.kind == .text {
                    Button {
                        askFromCurrentSelection()
                    } label: {
                        Label("问 AI", systemImage: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor()
                    .help("将选中文字引用到聊天输入框")
                }

                if isEditable {
                    Button {
                        Task { await saveCurrent(restore: nil) }
                    } label: {
                        Text(state.isSaving ? "保存中…" : "保存")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .pointingHandCursor(state.isDirty && !state.isSaving && state.pendingDisk == nil)
                    .disabled(!state.isDirty || state.isSaving || state.pendingDisk != nil)
                    .help("保存当前文件 (⌘S)")
                }

                Button {
                    state.reloadToken += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MacTheme.textSecondary)
                .macHover(cornerRadius: 5)
                .pointingHandCursor()
                .help("手动刷新")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MacTheme.canvasBackground)

            Divider().opacity(0.45)

            if !state.errorMessage.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(MacTheme.dangerRed)
                    Text(state.errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(MacTheme.dangerRed)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(MacTheme.dangerRed.opacity(0.08))
            }

            if let disk = state.pendingDisk {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(MacTheme.editAmber)
                    Text("磁盘文件已变更，已暂停自动覆盖。")
                        .font(.system(size: 12))
                    Spacer()
                    Button("载入磁盘版本") {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "放弃尚未保存的编辑并载入磁盘版本？"
                        alert.informativeText = "如需保留当前内容，请先拷贝后再载入。"
                        alert.addButton(withTitle: "取消")
                        alert.addButton(withTitle: "载入磁盘版本")
                        if alert.runModal() == .alertSecondButtonReturn {
                            applyLoaded(disk, rememberHistory: true)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(MacTheme.editAmber.opacity(0.12))
            }

            if state.showDiff, isMarkdown {
                let baseText = state.isDirty ? (state.result?.content ?? "") : (state.history.first?.content ?? "")
                let nextText = state.pendingDisk?.content ?? state.parts.joined()
                let diff = DocumentText.changedBlock(before: baseText, after: nextText)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if !diff.before.isEmpty {
                            Text("− \(diff.before)")
                                .font(MacTheme.codeFont)
                                .foregroundStyle(MacTheme.dangerRed)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        if !diff.after.isEmpty {
                            Text("＋ \(diff.after)")
                                .font(MacTheme.codeFont)
                                .foregroundStyle(MacTheme.connectedGreen)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MacTheme.connectedGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(10)
                    .textSelection(.enabled)
                }
                .frame(maxHeight: 160)
                .background(MacTheme.subtleFill)
                Divider().opacity(0.45)
            }

            if state.parts.count > 1 && (isMarkdown || state.result?.kind == .text) {
                HStack(spacing: 8) {
                    Button("上一段") {
                        state.currentPage = max(0, state.currentPage - 1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor(state.currentPage > 0)
                    .disabled(state.currentPage == 0)

                    Menu {
                        ForEach(0..<state.parts.count, id: \.self) { idx in
                            Button("第 \(idx + 1) / \(state.parts.count) 段") {
                                state.currentPage = idx
                            }
                        }
                    } label: {
                        Text("\(state.currentPage + 1) / \(state.parts.count)")
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Button("下一段") {
                        state.currentPage = min(state.parts.count - 1, state.currentPage + 1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor(state.currentPage < state.parts.count - 1)
                    .disabled(state.currentPage >= state.parts.count - 1)
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(MacTheme.subtleFill)
                Divider().opacity(0.4)
            }

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !state.noticeMessage.isEmpty {
                HStack {
                    Text(state.noticeMessage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(state.noticeMessage == "已保存" ? Color.accentColor : MacTheme.dangerRed)
                    Spacer()
                    Button {
                        state.noticeMessage = ""
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(MacTheme.subtleFill)
            }

            Divider().opacity(0.45)

            // Compact macOS Footer
            HStack(spacing: 10) {
                Text("\(host.isEmpty ? "本机" : host) · \(relativePath)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(file)

                Spacer(minLength: 4)

                if !state.history.isEmpty {
                    Menu {
                        ForEach(Array(state.history.enumerated()), id: \.offset) { idx, snapshot in
                            Button("恢复前 \(idx + 1) 个版本") {
                                Task { await saveCurrent(restore: snapshot) }
                            }
                        }
                    } label: {
                        Label("恢复版本", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 11))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(state.isDirty || state.isSaving)
                }

                if host.isEmpty && state.errorMessage.isEmpty {
                    if state.result != nil && state.result?.kind != .directory {
                        Button("快速查看") {
                            model.quickLookFile(currentRequest)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textSecondary)
                        .pointingHandCursor()
                        .help("使用 macOS 快速查看预览")
                    }

                    Button("访达中显示") {
                        model.revealInFinder(currentRequest)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textSecondary)
                    .pointingHandCursor()

                    if state.result != nil && state.result?.kind != .directory {
                        Button {
                            model.openInDefaultApp(currentRequest)
                        } label: {
                            Label("打开", systemImage: "arrow.up.forward.square")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(MacTheme.textSecondary)
                        .pointingHandCursor()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(MacTheme.windowBackground.opacity(0.65))
        }
        .disabled(state.isSaving)
        .task(id: "\(isVisible)-\(host)-\(cwd)-\(file)-\(state.reloadToken)") {
            guard isVisible else { return }
            await pollLoop()
        }
        .onChange(of: model.saveTriggerCount) { _, _ in
            guard isVisible, isEditable else { return }
            Task { await saveCurrent(restore: nil) }
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let item = state.result {
            switch item.kind {
            case .directory:
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let entries = item.entries, !entries.isEmpty {
                            ForEach(entries) { entry in
                                Button {
                                    onOpenFile(childPath(entry.name))
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: entry.isDirectory ? "folder.fill" : fileIconName(entry.name))
                                            .font(.system(size: 13))
                                            .foregroundStyle(entry.isDirectory ? Color.accentColor : MacTheme.textSecondary)
                                            .frame(width: 18)
                                        Text(entry.name)
                                            .font(.system(size: 13))
                                            .foregroundStyle(MacTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if entry.isDirectory {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10))
                                                .foregroundStyle(MacTheme.textTertiary)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                    .macHover(cornerRadius: 6)
                                    .pointingHandCursor()
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Text("文件夹为空")
                                .font(.system(size: 12.5))
                                .foregroundStyle(MacTheme.textTertiary)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 36)
                        }
                    }
                    .padding(10)
                }

            case .markdown:
                let currentText = state.currentPage < state.parts.count ? state.parts[state.currentPage] : ""
                if state.isEditingMarkdown {
                    VSplitView {
                        TextEditor(text: Binding(
                            get: { state.currentPage < state.parts.count ? state.parts[state.currentPage] : "" },
                            set: { newVal in
                                guard state.currentPage < state.parts.count else { return }
                                let preserved = state.parts[state.currentPage].contains("\r\n")
                                    ? newVal.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
                                    : newVal
                                state.parts[state.currentPage] = preserved
                                markDirty(true)
                                state.noticeMessage = ""
                            }
                        ))
                        .font(MacTheme.codeFont)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .background(MacTheme.subtleFill)
                        .frame(minHeight: 160)

                        ScrollView {
                            RichMarkdownView(markdown: currentText, onOpenFile: { onOpenFile(siblingPath($0)) })
                                .padding(18)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 140)
                    }
                } else {
                    ScrollView {
                        RichMarkdownView(markdown: currentText, onOpenFile: { onOpenFile(siblingPath($0)) })
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

            case .text:
                let currentText = state.currentPage < state.parts.count ? state.parts[state.currentPage] : ""
                let ext = (file as NSString).pathExtension.lowercased()
                SelectableCodeTextView(
                    code: currentText,
                    language: ext,
                    colorScheme: colorScheme,
                    handle: state.editorHandle,
                    onAskAI: onAskAI
                )

            case .image:
                if let bytes = item.bytes, let nsImage = NSImage(data: bytes) {
                    ScrollView([.vertical, .horizontal]) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .padding(20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    Text("无法解码图片。")
                        .foregroundStyle(MacTheme.textTertiary)
                }

            case .pdf:
                if let bytes = item.bytes {
                    NativePdfEditorView(
                        bytes: bytes,
                        edits: $state.pdfEdits,
                        handle: state.editorHandle,
                        onChanged: { dirty in markDirty(dirty) },
                        onAskAI: onAskAI
                    )
                    .id(item.version)
                }

            case .docx:
                if let bytes = item.bytes {
                    WordWebEditorView(
                        bytes: bytes,
                        handle: state.editorHandle,
                        onChanged: { markDirty(true) },
                        onSaveShortcut: { Task { await saveCurrent(restore: nil) } },
                        onError: { msg in state.noticeMessage = msg },
                        onAskAI: onAskAI
                    )
                    .id(item.version)
                }

            case .binary:
                VStack(spacing: 10) {
                    Image(systemName: "doc.zipper")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(MacTheme.textTertiary)
                    Text("暂不支持直接预览此二进制格式。")
                        .font(.system(size: 13))
                        .foregroundStyle(MacTheme.textSecondary)
                    if host.isEmpty {
                        Button("使用本机默认应用打开") {
                            model.openInDefaultApp(currentRequest)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .pointingHandCursor()
                    }
                }

            case .unchanged:
                EmptyView()
            }
        } else if state.errorMessage.isEmpty {
            ProgressView("正在读取…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Spacer()
        }
    }

    private func fileIconName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "txt": return "doc.plaintext"
        case "pdf": return "doc.richtext"
        case "docx", "doc": return "doc.text.fill"
        case "png", "jpg", "jpeg", "webp", "gif": return "photo"
        case "swift", "ts", "tsx", "js", "py", "rs", "go", "json", "yml", "yaml": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }

    private func markDirty(_ dirty: Bool) {
        guard dirty != state.isDirty else { return }
        state.isDirty = dirty
        onDirtyChanged(dirty)
    }

    private func applyLoaded(_ data: FileResult, rememberHistory: Bool) {
        if rememberHistory, let prev = state.result, prev.version != data.version, prev.kind.isEditable, prev.kind == data.kind {
            state.history = Array(([prev] + state.history).prefix(3))
        }
        state.pdfEdits = []
        state.editorHandle = DocumentEditorHandle()
        state.result = data
        state.pendingDisk = nil
        state.errorMessage = ""
        state.noticeMessage = ""
        markDirty(false)
        state.showDiff = false
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        state.lastSyncText = fmt.string(from: Date())

        if (data.kind == .markdown || data.kind == .text), let text = data.content {
            let chunks = DocumentText.sections(text)
            state.parts = chunks
            state.currentPage = min(state.currentPage, max(0, chunks.count - 1))
        } else {
            state.parts = [""]
            state.currentPage = 0
        }
    }

    private func pollLoop() async {
        while !Task.isCancelled && isVisible {
            if !state.isSaving {
                do {
                    let prevVersion = state.pendingDisk?.version ?? state.result?.version
                    let req = FileRequest(host: host, cwd: cwd, file: file, version: prevVersion)
                    let data = try await model.previewFile(req)
                    if Task.isCancelled { return }
                    if !state.isSaving && (state.pendingDisk?.version ?? state.result?.version) == prevVersion && data.kind != .unchanged {
                        if state.isDirty {
                            state.pendingDisk = data
                        } else {
                            applyLoaded(data, rememberHistory: true)
                        }
                    }
                    state.errorMessage = ""
                } catch {
                    if Task.isCancelled { return }
                    let msg = error.localizedDescription
                    state.errorMessage = msg
                    if msg.contains("项目之外") || msg.contains("路径无效") || msg.contains("请先打开") || msg.contains("请先连接") {
                        return
                    }
                }
            }
            let intervalNs: UInt64 = host.isEmpty ? 950_000_000 : 2_200_000_000
            try? await Task.sleep(nanoseconds: intervalNs)
        }
    }

    private func saveCurrent(restore: FileResult?) async {
        guard !state.isSaving, let current = state.result, state.pendingDisk == nil, (restore != nil || state.isDirty) else { return }
        if restore != nil {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "用所选历史版本替换当前文件？"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "确认恢复")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        if !host.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "保存更改到远端主机 \(host)？"
            alert.informativeText = relativePath
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "保存")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }

        state.isSaving = true
        state.noticeMessage = ""
        defer { state.isSaving = false }

        do {
            let contentToSave: String?
            let bytesToSave: Data

            if let restore {
                contentToSave = restore.content
                if let b = restore.bytes {
                    bytesToSave = b
                } else if let c = restore.content, let data = c.data(using: .utf8) {
                    bytesToSave = data
                } else {
                    throw CoreError("未取得可恢复的历史内容。")
                }
            } else if isMarkdown {
                let merged = state.parts.joined()
                contentToSave = merged
                guard let data = merged.data(using: .utf8) else {
                    throw CoreError("编码 Markdown 失败。")
                }
                bytesToSave = data
            } else {
                contentToSave = nil
                guard let serializer = state.editorHandle.serialize else {
                    throw CoreError("编辑器尚未就绪，无法保存。")
                }
                bytesToSave = try await serializer()
            }

            let req = FileRequest(host: host, cwd: cwd, file: file, version: current.version)
            let newVersion = try await model.saveFile(req, bytes: bytesToSave)
            let updated = FileResult(
                kind: current.kind,
                version: newVersion,
                content: contentToSave,
                bytes: isOffice ? bytesToSave : nil
            )
            applyLoaded(updated, rememberHistory: true)
            state.noticeMessage = "已保存"
        } catch {
            state.noticeMessage = error.localizedDescription
        }
    }

    private func askFromCurrentSelection() {
        if isOffice || state.result?.kind == .text {
            state.editorHandle.requestSelection?()
            return
        }
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
            let range = tv.selectedRange()
            if range.length > 0, let swiftRange = Range(range, in: tv.string) {
                let selected = String(tv.string[swiftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !selected.isEmpty {
                    onAskAI(selected)
                    return
                }
            }
        }
        state.noticeMessage = "请先选中文字（Markdown 需点按「编辑」后选字），再点按「问 AI」。"
    }
}

/// AppKit read-only NSTextView for crisp syntax-highlighted code viewing + native text selection ("问 AI").
private struct SelectableCodeTextView: NSViewRepresentable {
    let code: String
    let language: String
    let colorScheme: ColorScheme
    let handle: DocumentEditorHandle
    let onAskAI: (String) -> Void

    final class Box {
        weak var textView: NSTextView?
    }

    func makeCoordinator() -> Box { Box() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 14, height: 14)
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scroll.documentView = tv
        context.coordinator.textView = tv
        applyText(to: tv)
        bindSelection(box: context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if tv.string != code {
            applyText(to: tv)
        }
        bindSelection(box: context.coordinator)
    }

    private func applyText(to tv: NSTextView) {
        let highlighted = CodeHighlighter.highlight(code, language: language, colorScheme: colorScheme)
        let nsAttr = NSMutableAttributedString(attributedString: NSAttributedString(highlighted))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let full = NSRange(location: 0, length: nsAttr.length)
        nsAttr.addAttributes([
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular),
            .paragraphStyle: paragraph
        ], range: full)
        tv.textStorage?.setAttributedString(nsAttr)
    }

    private func bindSelection(box: Box) {
        handle.requestSelection = {
            guard let tv = box.textView else { return }
            let range = tv.selectedRange()
            guard range.length > 0, let r = Range(range, in: tv.string) else { return }
            onAskAI(String(tv.string[r]))
        }
    }
}
