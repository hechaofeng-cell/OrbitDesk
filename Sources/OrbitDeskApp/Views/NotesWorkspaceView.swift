import AppKit
import OrbitDeskCore
import SwiftUI
import UniformTypeIdentifiers

/// Sidebar list rendered inside the unified macOS NavigationSplitView when `activeMode == .notes`.
struct NotesSidebarContent: View {
    @Environment(AppModel.self) private var model

    @State private var showingNewFolder = false
    @State private var folderName = ""

    var body: some View {
        @Bindable var model = model
        @Bindable var appleNotes = model.appleNotes
        let linkedCount = appleNotes.linkedNoteCount(in: model.notes)

        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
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
                    .buttonStyle(SidebarPressStyle())

                    Button {
                        folderName = ""
                        showingNewFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            .macHover(cornerRadius: 7)
                    }
                    .buttonStyle(SidebarPressStyle())
                    .disabled(!model.workbenchReady || model.loadingWorkbench)
                    .help("新建文件夹")
                    .accessibilityLabel("新建文件夹")
                }
                .alert("新建文件夹", isPresented: $showingNewFolder) {
                    TextField("文件夹名称", text: $folderName)
                    Button("取消", role: .cancel) {}
                    Button("创建") { model.createNoteFolder(folderName) }
                        .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                // Apple Notes opt-in import & linked-notes sync bar
                HStack(spacing: 6) {
                    Button {
                        appleNotes.showImportSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(MacTheme.editAmber)
                            Text("导入备忘录…")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(MacTheme.textSecondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .macHover(cornerRadius: 6)
                        .pointingHandCursor()
                    }
                    .buttonStyle(SidebarPressStyle())
                    .help("从 Apple 备忘录导入笔记（可选保持双向同步或存为独立本地笔记）")

                    if linkedCount > 0 {
                        Button {
                            Task { await appleNotes.syncAllLinkedNotes(model: model) }
                        } label: {
                            HStack(spacing: 4) {
                                Group {
                                    if appleNotes.isBusy {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .scaleEffect(0.75)
                                    } else {
                                        Image(systemName: "arrow.triangle.2.circlepath")
                                            .font(.system(size: 10.5, weight: .medium))
                                    }
                                }
                                .frame(width: 14, height: 14)
                                Text("同步 \(linkedCount)")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(MacTheme.editAmber)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(MacTheme.editAmber.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .pointingHandCursor()
                        }
                        .buttonStyle(SidebarPressStyle())
                        .disabled(appleNotes.isBusy)
                        .help("与 Apple 备忘录双向同步全部 \(linkedCount) 篇已关联笔记")
                    }

                    Spacer(minLength: 0)
                }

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
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                folderChip(label: "全部", folder: nil).id("")
                                ForEach(model.noteFolders, id: \.self) { folder in
                                    folderChip(label: folder, folder: folder).id(folder)
                                }
                            }
                        }
                        .onChange(of: model.noteSelectedFolder, initial: true) { _, folder in
                            proxy.scrollTo(folder ?? "", anchor: .center)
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
                                    if note.isLinkedToAppleNotes {
                                        Image(systemName: "note.text")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(MacTheme.editAmber)
                                            .help("已与 Apple 备忘录双向关联")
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
                            Menu("移动到文件夹") {
                                Button("根目录") { model.moveNote(note, to: "") }
                                    .disabled(note.folder.isEmpty)
                                ForEach(model.noteFolders, id: \.self) { folder in
                                    Button(folder) { model.moveNote(note, to: folder) }
                                        .disabled(note.folder == folder)
                                }
                            }
                            Button("引用到 Agent 对话") {
                                model.sendNoteToAgent(note)
                            }
                            Divider()
                            if note.isLinkedToAppleNotes {
                                Button("立即与 Apple 备忘录双向同步") {
                                    Task { await model.appleNotes.syncNote(note, model: model) }
                                }
                                if let appleId = note.appleNoteId {
                                    Button("在 Apple 备忘录中打开") {
                                        model.appleNotes.openInAppleNotes(noteId: appleId, model: model)
                                    }
                                }
                                Button("取消关联备忘录（保留原稿）") {
                                    model.appleNotes.unlinkNote(note, model: model)
                                }
                            } else {
                                Button("关联到 Apple 备忘录（双向同步）") {
                                    Task { await model.appleNotes.linkNote(note, model: model) }
                                }
                            }
                            Divider()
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
        .sheet(isPresented: $appleNotes.showImportSheet) {
            AppleNotesImportSheet()
                .environment(model)
        }
    }

    private func folderChip(label: String, folder: String?) -> some View {
        let active = model.noteSelectedFolder == folder
        return Button {
            model.selectNoteFolder(folder)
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
    @State private var isImageDropTargeted: Bool = false
    @State private var pendingInsertion: NoteMarkdownInsertion? = nil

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
                                .onChange(of: draftTitle) { _, value in if value != note.title { isDirty = true } }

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
                                chooseAndInsertImages(into: note)
                            } label: {
                                Label("插入图片", systemImage: "photo.badge.plus")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .pointingHandCursor()
                            .help("插入图片到光标位置（也支持直接拖入或 ⌘V 粘贴截图）")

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
                                .onChange(of: draftTagsText) { _, value in if value != note.tags.joined(separator: ", ") { isDirty = true } }

                            Spacer()

                            if model.appleNotes.isSyncing(note.relativePath) {
                                HStack(spacing: 4) {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .scaleEffect(0.75)
                                    Text("同步备忘录…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(MacTheme.editAmber)
                                }
                            } else if note.isLinkedToAppleNotes {
                                Menu {
                                    Button {
                                        if isDirty { saveCurrentNote(note); guard !isDirty else { return } }
                                        let target = model.notes.first(where: { $0.relativePath == note.relativePath }) ?? note
                                        Task { await model.appleNotes.syncNote(target, model: model) }
                                    } label: {
                                        Label("立即双向同步", systemImage: "arrow.triangle.2.circlepath")
                                    }
                                    if let appleId = note.appleNoteId {
                                        Button {
                                            model.appleNotes.openInAppleNotes(noteId: appleId, model: model)
                                        } label: {
                                            Label("在 Apple 备忘录中打开", systemImage: "arrow.up.forward.app")
                                        }
                                    }
                                    Divider()
                                    Button {
                                        model.appleNotes.unlinkNote(note, model: model)
                                    } label: {
                                        Label("取消关联（保留备忘录原稿）", systemImage: "link.badge.minus")
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "note.text")
                                            .font(.system(size: 10.5, weight: .medium))
                                        Text("已关联备忘录")
                                            .font(.system(size: 11, weight: .medium))
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 8.5, weight: .semibold))
                                    }
                                    .foregroundStyle(MacTheme.editAmber)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(MacTheme.editAmber.opacity(0.11), in: Capsule())
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("此笔记已与 Apple 备忘录「OrbitDesk」文件夹双向关联")
                            } else {
                                Button {
                                    if isDirty { saveCurrentNote(note); guard !isDirty else { return } }
                                    let target = model.notes.first(where: { $0.relativePath == note.relativePath }) ?? note
                                    Task { await model.appleNotes.linkNote(target, model: model) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "note.text.badge.plus")
                                            .font(.system(size: 10.5))
                                        Text("关联备忘录")
                                            .font(.system(size: 11))
                                    }
                                    .foregroundStyle(MacTheme.textSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(MacTheme.subtleFill, in: Capsule())
                                    .macHover(cornerRadius: 10)
                                    .pointingHandCursor()
                                }
                                .buttonStyle(.plain)
                                .help("将此笔记同步到 Apple 备忘录「OrbitDesk」文件夹，实现双向关联（不勾选则仅保存在 OrbitDesk）")
                            }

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
                .overlay {
                    if isImageDropTargeted {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                            .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: 28, weight: .light))
                                        .foregroundStyle(Color.accentColor)
                                    Text("松开以插入图片到笔记（保存到工作区 assets/）")
                                        .font(.system(size: 13.5, weight: .medium))
                                }
                                .padding(18)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .padding(14)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isImageDropTargeted) { providers in
                    for provider in providers {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            Task { @MainActor in
                                insertImageURLs([url], into: note)
                            }
                        }
                    }
                    return true
                }

                if showOutline {
                    noteOutlineInspector(note: currentDraftNote(from: note))
                        .frame(minWidth: 200, idealWidth: 230, maxWidth: 290, maxHeight: .infinity)
                }
            }
            .onAppear { if !isDirty || loadedPath != note.relativePath { syncDraft(from: note) } }
            .onChange(of: isDirty) { _, dirty in
                model.unsavedNotePath = dirty ? loadedPath : nil
            }
            .onDisappear { flushDraft() }
            .onChange(of: note.relativePath) { _, _ in
                flushDraft()
                syncDraft(from: note)
            }
            .onChange(of: note.appleNoteSyncedAt) { _, _ in
                if !isDirty && loadedPath == note.relativePath && (draftTitle != note.title || draftBody != note.body) {
                    syncDraft(from: note)
                }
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
                Text("支持双向链接 [[笔记名]]、实时大纲、按篇关联 Apple 备忘录与一键发给 Agent")
                    .font(.system(size: 13))
                    .foregroundStyle(MacTheme.textSecondary)
                HStack(spacing: 10) {
                    Button("新建第一篇笔记") {
                        _ = model.createNewNote()
                    }
                    .buttonStyle(.borderedProminent)
                    .pointingHandCursor()

                    Button("从 Apple 备忘录导入…") {
                        model.appleNotes.showImportSheet = true
                    }
                    .buttonStyle(.bordered)
                    .pointingHandCursor()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacTheme.canvasBackground)
        }
    }

    private var markdownEditor: some View {
        NoteMarkdownTextView(
            text: $draftBody,
            pendingInsertion: $pendingInsertion,
            onUserEdit: { isDirty = true },
            onDropImageURLs: { urls in
                if let note = model.selectedNote {
                    insertImageURLs(urls, into: note)
                }
            },
            onPasteImage: { image in
                if let note = model.selectedNote {
                    insertPastedImage(image, into: note)
                }
            }
        )
        .id(loadedPath)
        .background(MacTheme.canvasBackground)
    }

    private var markdownPreview: some View {
        ScrollView {
            let rendered = rewriteWikiLinksForMarkdown(draftBody)
            RichMarkdownView(
                markdown: rendered,
                imageBaseDirectory: model.preferences.workspaceDirectory,
                noteRelativePath: model.selectedNote?.relativePath
            ) { target in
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

    private func chooseAndInsertImages(into note: NoteItem) {
        let panel = NSOpenPanel()
        panel.title = "选择要插入笔记的图片"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            insertImageURLs(panel.urls, into: note)
        }
    }

    private func insertImageURLs(_ urls: [URL], into note: NoteItem) {
        var snippets: [String] = []
        var lastError = ""
        for url in urls {
            do {
                let saved = try WorkbenchStorage.saveNoteImage(from: url, workspacePath: model.preferences.workspaceDirectory)
                snippets.append("![\(saved.altText)](\(saved.relativePath))")
            } catch {
                lastError = error.localizedDescription
            }
        }
        if !snippets.isEmpty {
            let block = "\n" + snippets.joined(separator: "\n\n") + "\n"
            insertMarkdownSnippet(block, into: note)
            model.statusBanner = "已插入 \(snippets.count) 张图片到笔记"
        }
        if !lastError.isEmpty {
            model.globalError = lastError
        }
    }

    private func insertPastedImage(_ image: NSImage, into note: NoteItem) {
        do {
            let saved = try WorkbenchStorage.saveNoteImage(image, suggestedName: "截图", workspacePath: model.preferences.workspaceDirectory)
            let block = "\n![\(saved.altText)](\(saved.relativePath))\n"
            insertMarkdownSnippet(block, into: note)
            model.statusBanner = "已粘贴图片到笔记（\(saved.relativePath)）"
        } catch {
            model.globalError = error.localizedDescription
        }
    }

    private func insertMarkdownSnippet(_ snippet: String, into note: NoteItem) {
        if viewMode == .preview {
            // In preview-only mode, append cleanly and save
            draftBody = draftBody.hasSuffix("\n") || draftBody.isEmpty ? (draftBody + snippet) : (draftBody + "\n" + snippet)
            isDirty = true
            saveCurrentNote(note)
        } else {
            pendingInsertion = NoteMarkdownInsertion(snippet: snippet)
            isDirty = true
            // Save right after insertion applies to draftBody so Apple Notes sync & disk stay consistent
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                if let latest = model.notes.first(where: { $0.relativePath == note.relativePath }) {
                    saveCurrentNote(latest)
                }
            }
        }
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

    private func flushDraft() {
        defer { model.unsavedNotePath = nil }
        guard isDirty, let base = model.notes.first(where: { $0.relativePath == loadedPath }) else { return }
        let draft = currentDraftNote(from: base)
        model.recoveredNoteDrafts[loadedPath] = draft
        saveCurrentNote(base)
    }

    private func syncDraft(from original: NoteItem) {
        let recovered = model.recoveredNoteDrafts[original.relativePath]
        let note = recovered ?? original
        loadedPath = note.relativePath
        draftTitle = note.title
        draftBody = note.body
        draftTagsText = note.tags.joined(separator: ", ")
        draftPinned = note.pinned
        isDirty = recovered != nil
        model.unsavedNotePath = isDirty ? loadedPath : nil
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
        if model.saveNote(updated) {
            model.recoveredNoteDrafts[loadedPath] = nil
            if model.unsavedNotePath == loadedPath { model.unsavedNotePath = nil }
            isDirty = false
        }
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

// MARK: - Apple Notes Importer Sheet

private struct AppleNotesImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var items: [RemoteAppleNoteSummary] = []
    @State private var searchText: String = ""
    @State private var keepSynced: Bool = true
    @State private var isLoading: Bool = true
    @State private var loadError: String = ""
    @State private var importingId: String?

    private var filtered: [RemoteAppleNoteSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.name.lowercased().contains(q) || $0.folderName.lowercased().contains(q)
        }
    }

    private var linkedIds: Set<String> {
        Set(model.notes.compactMap(\.appleNoteId))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("从 Apple 备忘录导入", systemImage: "note.text")
                    .font(.system(size: 15.5, weight: .semibold))
                Spacer()
                Button {
                    Task { await reloadList() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoading)
                .pointingHandCursor(!isLoading)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textTertiary)
                TextField("搜索备忘录标题或文件夹…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Toggle("导入后与 Apple 备忘录保持双向同步（取消勾选则仅存为 OrbitDesk 独立笔记）", isOn: $keepSynced)
                .font(.system(size: 12))
                .toggleStyle(.checkbox)

            Divider().opacity(0.5)

            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取 Apple 备忘录列表…")
                        .font(.system(size: 12))
                        .foregroundStyle(MacTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !loadError.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 24))
                        .foregroundStyle(MacTheme.editAmber)
                    Text(loadError)
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button("前往系统设置 → 自动化…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                Text(items.isEmpty ? "Apple 备忘录中暂无可导入的笔记" : "无匹配结果")
                    .font(.system(size: 12.5))
                    .foregroundStyle(MacTheme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(filtered) { item in
                            let alreadyLinked = linkedIds.contains(item.id)
                            HStack(spacing: 8) {
                                Image(systemName: item.isLocked ? "lock.fill" : "note.text")
                                    .font(.system(size: 12))
                                    .foregroundStyle(item.isLocked ? MacTheme.textTertiary : MacTheme.editAmber)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(item.isLocked ? MacTheme.textTertiary : MacTheme.textPrimary)
                                            .lineLimit(1)
                                        if alreadyLinked {
                                            Text("已关联")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .foregroundStyle(MacTheme.connectedGreen)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(MacTheme.connectedGreen.opacity(0.12), in: Capsule())
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        if !item.folderName.isEmpty {
                                            Text(item.folderName)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(MacTheme.textTertiary)
                                        }
                                        Text("· \(MacTheme.relativeDate(item.modifiedAt.timeIntervalSince1970 * 1000))")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(MacTheme.textTertiary)
                                    }
                                }

                                Spacer(minLength: 6)

                                if item.isLocked {
                                    Text("已上锁")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(MacTheme.textTertiary)
                                } else {
                                    Button(alreadyLinked && keepSynced ? "定位并同步" : "导入") {
                                        importingId = item.id
                                        Task {
                                            await model.appleNotes.importAppleNote(item, keepSynced: keepSynced, model: model)
                                            importingId = nil
                                            dismiss()
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(importingId != nil)
                                    .pointingHandCursor(importingId == nil)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(MacTheme.hairline.opacity(0.7), lineWidth: 0.6))
                        }
                    }
                }
            }

            HStack {
                Text("仅操作你手动勾选的笔记，不影响其他备忘录")
                    .font(.system(size: 11))
                    .foregroundStyle(MacTheme.textTertiary)
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(18)
        .frame(width: 500, height: 440)
        .task {
            await reloadList()
        }
    }

    private func reloadList() async {
        isLoading = true
        loadError = ""
        do {
            items = try await model.appleNotes.fetchImportableNotes()
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Native AppKit Markdown Editor with Image Paste (⌘V), Image Drop, and Caret Insertion

private struct NoteMarkdownInsertion: Equatable {
    let id = UUID()
    let snippet: String
}

private struct NoteMarkdownTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var pendingInsertion: NoteMarkdownInsertion?
    var onUserEdit: () -> Void
    var onDropImageURLs: ([URL]) -> Void
    var onPasteImage: (NSImage) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let tv = NoteEditorNSTextView()
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        context.coordinator.textView = tv
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 16, height: 16)
        tv.textContainer?.widthTracksTextView = true
        tv.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        tv.textColor = .labelColor
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.registerForDraggedTypes([.fileURL, .string])
        tv.replaceDraft(text)

        scrollView.documentView = tv
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scrollView.documentView as? NoteEditorNSTextView else { return }

        if tv.string != text {
            let savedSelection = tv.selectedRange()
            tv.replaceDraft(text)
            let clampedLoc = min(savedSelection.location, (text as NSString).length)
            tv.setSelectedRange(NSRange(location: clampedLoc, length: 0))
        }

        if let insertion = pendingInsertion, context.coordinator.lastHandledInsertionId != insertion.id {
            context.coordinator.lastHandledInsertionId = insertion.id
            let range = tv.selectedRange()
            if tv.shouldChangeText(in: range, replacementString: insertion.snippet) {
                tv.replaceCharacters(in: range, with: insertion.snippet)
                tv.didChangeText()
                let newCaret = range.location + (insertion.snippet as NSString).length
                tv.setSelectedRange(NSRange(location: newCaret, length: 0))
                tv.scrollRangeToVisible(NSRange(location: newCaret, length: 0))
            }
            Task { @MainActor in
                self.pendingInsertion = nil
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteMarkdownTextView
        weak var textView: NoteEditorNSTextView?
        var lastHandledInsertionId: UUID?

        init(_ parent: NoteMarkdownTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            if parent.text != tv.string {
                parent.text = tv.string
                parent.onUserEdit()
            }
        }
    }

    final class NoteEditorNSTextView: NSTextView {
        private let editHistory = UndoManager()
        override var undoManager: UndoManager? { editHistory }

        func replaceDraft(_ value: String) {
            breakUndoCoalescing()
            string = value
            editHistory.removeAllActions()
        }
        weak var coordinator: Coordinator?

        private static let imagePasteboardTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.jpeg"),
            NSPasteboard.PasteboardType("public.heic")
        ]

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            super.readablePasteboardTypes + [.fileURL] + Self.imagePasteboardTypes
        }

        override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
            if item.action == #selector(paste(_:)) && isEditable {
                let pb = NSPasteboard.general
                if pb.availableType(from: [.fileURL] + Self.imagePasteboardTypes) != nil {
                    return true
                }
            }
            return super.validateUserInterfaceItem(item)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                return .copy
            }
            return super.draggingEntered(sender)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                coordinator?.parent.onDropImageURLs(urls)
                return true
            }
            return super.performDragOperation(sender)
        }

        override func paste(_ sender: Any?) {
            let pb = NSPasteboard.general
            // 1. Finder-copied image/files (Finder also puts filename into .string, so check fileURL first!)
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                coordinator?.parent.onDropImageURLs(urls)
                return
            }
            // 2. Screenshots & copied images (macOS screenshot / Preview / WeChat / browser)
            if let imgType = pb.availableType(from: Self.imagePasteboardTypes) {
                if let data = pb.data(forType: imgType), let img = NSImage(data: data) {
                    coordinator?.parent.onPasteImage(img)
                    return
                }
                if let img = NSImage(pasteboard: pb) {
                    coordinator?.parent.onPasteImage(img)
                    return
                }
            }
            super.paste(sender)
        }
    }
}
