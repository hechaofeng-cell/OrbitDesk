import OrbitDeskCore
import SwiftUI

/// Sidebar list rendered inside the unified macOS NavigationSplitView when `activeMode == .notes`.
struct NotesSidebarContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Button {
                    _ = model.createNewNote(folder: model.noteSelectedFolder ?? "")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 16)
                        Text("新建知识笔记")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MacTheme.textPrimary)
                        Spacer()
                        Text("⇧⌘N")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .contentShape(Rectangle())
                    .macHover(cornerRadius: 7)
                    .pointingHandCursor()
                }
                .buttonStyle(.plain)

                // Search bar
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(MacTheme.textTertiary)
                    TextField("搜索标题、标签或正文", text: $model.noteFilterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !model.noteFilterText.isEmpty {
                        Button { model.noteFilterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                // Folder chips
                if !model.noteFolders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            folderChip(label: "全部", folder: nil)
                            ForEach(model.noteFolders, id: \.self) { folder in
                                folderChip(label: folder, folder: folder)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.45)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    let list = model.filteredNotes
                    ForEach(list) { note in
                        let selected = model.selectedNotePath == note.relativePath
                        Button {
                            model.selectedNotePath = note.relativePath
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    if note.pinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(MacTheme.editAmber)
                                    }
                                    Text(note.title)
                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(MacTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(MacTheme.relativeDate(note.updatedAt.timeIntervalSince1970 * 1000))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(MacTheme.textTertiary)
                                }

                                if !note.excerpt.isEmpty {
                                    Text(note.excerpt)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(MacTheme.textSecondary)
                                        .lineLimit(2)
                                }

                                if !note.tags.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(note.tags.prefix(3), id: \.self) { tag in
                                            Text("#\(tag)")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.1), in: Capsule())
                                        }
                                    }
                                    .padding(.top, 1)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? MacTheme.selectedFill : .clear)
                            )
                            .contentShape(Rectangle())
                            .macHover(cornerRadius: 8)
                            .pointingHandCursor()
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(note.pinned ? "取消置顶" : "置顶笔记") {
                                var updated = note
                                updated.pinned.toggle()
                                model.saveNote(updated)
                            }
                            Button("引用到 Agent 对话") {
                                model.sendNoteToAgent(note)
                            }
                            Button("在访达中显示") {
                                model.revealNoteInFinder(note)
                            }
                            Divider()
                            Button("删除笔记", role: .destructive) {
                                model.deleteNote(note)
                            }
                        }
                    }

                    if list.isEmpty {
                        Text(model.noteFilterText.isEmpty ? "暂无笔记，点按上方「新建知识笔记」开始记录" : "未找到匹配笔记")
                            .font(.system(size: 12))
                            .foregroundStyle(MacTheme.textTertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .padding(.horizontal, 16)
                    }
                }
                .padding(8)
            }
        }
    }

    private func folderChip(label: String, folder: String?) -> some View {
        let active = model.noteSelectedFolder == folder
        return Button {
            model.noteSelectedFolder = folder
        } label: {
            Text(label)
                .font(.system(size: 11, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.accentColor : MacTheme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Color.accentColor.opacity(0.12) : MacTheme.subtleFill, in: Capsule())
                .pointingHandCursor()
        }
        .buttonStyle(.plain)
    }
}

/// Detail workspace for Knowledge Notes: Apple-style Markdown editor + live preview + Outline & Backlinks inspector.
struct NotesDetailView: View {
    @Environment(AppModel.self) private var model

    enum ViewMode: String, CaseIterable, Identifiable {
        case edit = "编辑"
        case split = "分栏"
        case preview = "预览"
        var id: String { rawValue }
    }

    @State private var viewMode: ViewMode = .split
    @State private var showOutline: Bool = true
    @State private var draftTitle: String = ""
    @State private var draftBody: String = ""
    @State private var draftTagsText: String = ""
    @State private var draftPinned: Bool = false
    @State private var isDirty: Bool = false
    @State private var loadedPath: String = ""

    var body: some View {
        if let note = model.selectedNote {
            HSplitView {
                VStack(spacing: 0) {
                    // Header Metadata Bar
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            TextField("笔记标题", text: $draftTitle)
                                .textFieldStyle(.plain)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(MacTheme.textPrimary)
                                .onChange(of: draftTitle) { _, _ in isDirty = true }

                            Spacer()

                            Picker("模式", selection: $viewMode) {
                                ForEach(ViewMode.allCases) { m in
                                    Text(m.rawValue).tag(m)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 150)

                            Button {
                                saveCurrentNote(note)
                            } label: {
                                Text(isDirty ? "保存" : "已保存")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!isDirty)
                            .pointingHandCursor(isDirty)

                            Button {
                                model.sendNoteToAgent(currentDraftNote(from: note))
                            } label: {
                                Label("发给 Agent", systemImage: "sparkles")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .pointingHandCursor()
                            .help("将此笔记内容引用到 Agent 对话输入框")

                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    showOutline.toggle()
                                }
                            } label: {
                                Image(systemName: "list.bullet.indent")
                                    .foregroundStyle(showOutline ? Color.accentColor : MacTheme.textSecondary)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .pointingHandCursor()
                            .help("大纲与双向链接")
                        }

                        // Tags + Pin + Word count
                        HStack(spacing: 10) {
                            Image(systemName: "tag")
                                .font(.system(size: 11))
                                .foregroundStyle(MacTheme.textTertiary)
                            TextField("标签（用逗号分隔，如 Swift, 架构）", text: $draftTagsText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .foregroundStyle(MacTheme.textSecondary)
                                .onChange(of: draftTagsText) { _, _ in isDirty = true }

                            Spacer()

                            Button {
                                draftPinned.toggle()
                                isDirty = true
                                saveCurrentNote(note)
                            } label: {
                                Label(draftPinned ? "已置顶" : "置顶", systemImage: draftPinned ? "pin.fill" : "pin")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(draftPinned ? MacTheme.editAmber : MacTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()

                            Text("\(currentDraftNote(from: note).wordCount) 字")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)

                    Divider().opacity(0.45)

                    // Editor / Preview Canvas
                    Group {
                        switch viewMode {
                        case .edit:
                            markdownEditor
                        case .preview:
                            markdownPreview
                        case .split:
                            HSplitView {
                                markdownEditor
                                    .frame(minWidth: 260)
                                markdownPreview
                                    .frame(minWidth: 260)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                .background(MacTheme.canvasBackground)

                if showOutline {
                    noteOutlineInspector(note: currentDraftNote(from: note))
                        .frame(minWidth: 200, idealWidth: 230, maxWidth: 290, maxHeight: .infinity)
                }
            }
            .onAppear { syncDraft(from: note) }
            .onChange(of: note.relativePath) { _, _ in
                syncDraft(from: note)
            }
            .onChange(of: model.saveTriggerCount) { _, _ in
                guard model.activeMode == .notes else { return }
                saveCurrentNote(note)
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "doc.text")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(MacTheme.textTertiary)
                Text("本地 Markdown 知识笔记")
                    .font(.system(size: 17, weight: .semibold))
                Text("支持双向链接 [[笔记名]]、实时大纲、标签检索与一键发给 Agent")
                    .font(.system(size: 13))
                    .foregroundStyle(MacTheme.textSecondary)
                Button("新建第一篇笔记") {
                    _ = model.createNewNote()
                }
                .buttonStyle(.borderedProminent)
                .pointingHandCursor()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacTheme.canvasBackground)
        }
    }

    private var markdownEditor: some View {
        TextEditor(text: $draftBody)
            .font(MacTheme.codeFont)
            .scrollContentBackground(.hidden)
            .padding(16)
            .background(MacTheme.canvasBackground)
            .onChange(of: draftBody) { _, _ in isDirty = true }
    }

    private var markdownPreview: some View {
        ScrollView {
            let rendered = rewriteWikiLinksForMarkdown(draftBody)
            RichMarkdownView(markdown: rendered) { target in
                if target.hasPrefix("wikilink:") {
                    model.openOrCreateWikiLink(String(target.dropFirst("wikilink:".count)))
                } else {
                    model.activeMode = .agent
                    model.openFileInInspector(target)
                }
            }
            .padding(22)
            .frame(maxWidth: 740, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(MacTheme.canvasBackground)
    }

    private func noteOutlineInspector(note: NoteItem) -> some View {
        let backlinks = model.backlinks(for: note)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Outline
                VStack(alignment: .leading, spacing: 6) {
                    Label("目录大纲", systemImage: "list.bullet.indent")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textSecondary)

                    if note.headings.isEmpty {
                        Text("输入 # 标题自动生成大纲")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textTertiary)
                    } else {
                        ForEach(note.headings) { h in
                            Text(h.title)
                                .font(.system(size: 12, weight: h.level == 1 ? .semibold : .regular))
                                .foregroundStyle(MacTheme.textPrimary)
                                .padding(.leading, CGFloat(max(0, h.level - 1)) * 12)
                                .lineLimit(1)
                        }
                    }
                }

                Divider().opacity(0.45)

                // Outgoing WikiLinks
                VStack(alignment: .leading, spacing: 6) {
                    Label("提及的笔记 (\(note.wikiLinks.count))", systemImage: "link")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textSecondary)

                    if note.wikiLinks.isEmpty {
                        Text("使用 [[笔记名]] 创建双向链接")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textTertiary)
                    } else {
                        ForEach(note.wikiLinks, id: \.self) { target in
                            Button {
                                model.openOrCreateWikiLink(target)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color.accentColor)
                                    Text(target)
                                        .font(.system(size: 12))
                                        .foregroundStyle(MacTheme.textPrimary)
                                        .lineLimit(1)
                                }
                                .padding(.vertical, 3)
                                .macHover(cornerRadius: 5)
                                .pointingHandCursor()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().opacity(0.45)

                // Incoming Backlinks
                VStack(alignment: .leading, spacing: 6) {
                    Label("反向链接 (\(backlinks.count))", systemImage: "arrow.uturn.left.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textSecondary)

                    if backlinks.isEmpty {
                        Text("暂无其他笔记链接到此页")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textTertiary)
                    } else {
                        ForEach(backlinks) { source in
                            Button {
                                model.selectedNotePath = source.relativePath
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                    Text(source.excerpt)
                                        .font(.system(size: 11))
                                        .foregroundStyle(MacTheme.textTertiary)
                                        .lineLimit(2)
                                }
                                .padding(7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                                .pointingHandCursor()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().opacity(0.45)

                Button("在访达中显示此文件") {
                    model.revealNoteInFinder(note)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(MacTheme.textSecondary)
                .pointingHandCursor()
            }
            .padding(14)
        }
        .background(MacTheme.windowBackground.opacity(0.55))
    }

    private func syncDraft(from note: NoteItem) {
        loadedPath = note.relativePath
        draftTitle = note.title
        draftBody = note.body
        draftTagsText = note.tags.joined(separator: ", ")
        draftPinned = note.pinned
        isDirty = false
    }

    private func currentDraftNote(from base: NoteItem) -> NoteItem {
        let parsedTags = draftTagsText
            .split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var next = base
        next.title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名笔记" : draftTitle
        next.body = draftBody
        next.tags = parsedTags
        next.pinned = draftPinned
        return next
    }

    private func saveCurrentNote(_ base: NoteItem) {
        guard loadedPath == base.relativePath else { return }
        let updated = currentDraftNote(from: base)
        model.saveNote(updated)
        isDirty = false
    }

    private func rewriteWikiLinksForMarkdown(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\n]+)\]\]"#) else { return text }
        let ns = text as NSString
        var out = text
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed()
        for match in matches {
            let full = match.range
            let inner = ns.substring(with: match.range(at: 1))
            let parts = inner.split(separator: "|", maxSplits: 1).map(String.init)
            let target = parts[0].trimmingCharacters(in: .whitespaces)
            let label = (parts.count > 1 ? parts[1] : parts[0]).trimmingCharacters(in: .whitespaces)
            let replacement = "[\(label)](wikilink:\(target))"
            if let r = Range(full, in: out) {
                out.replaceSubrange(r, with: replacement)
            }
        }
        return out
    }
}
