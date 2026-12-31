import OrbitDeskCore
import SwiftUI

struct CommandPaletteItem: Identifiable {
    let id: String
    let category: String
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String
    let shortcut: String
    let run: @MainActor () -> Void
}

struct CommandPaletteOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var projectFiles: [String] = []
    @FocusState private var searchFocused: Bool

    private var filteredItems: [CommandPaletteItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = buildAllItems()
        guard !q.isEmpty else { return Array(all.prefix(24)) }
        let matched = all.filter { item in
            item.title.lowercased().contains(q)
                || item.subtitle.lowercased().contains(q)
                || item.category.lowercased().contains(q)
        }
        return Array(matched.prefix(30))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                // Search Input Header
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(MacTheme.textSecondary)

                    TextField("搜索会话、项目文件、笔记、待办或快捷命令…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($searchFocused)
                        .onSubmit {
                            executeSelected()
                        }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }

                    Text("ESC")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(MacTheme.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider().opacity(0.55)

                // Results List
                let items = filteredItems
                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(MacTheme.textTertiary)
                        Text("未找到匹配的命令、会话、文件或笔记")
                            .font(.system(size: 13))
                            .foregroundStyle(MacTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    let isSelected = idx == min(selectedIndex, items.count - 1)
                                    Button {
                                        close()
                                        item.run()
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: item.icon)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(isSelected ? .white : item.iconColor)
                                                .frame(width: 22, height: 22)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(isSelected ? Color.white.opacity(0.18) : item.iconColor.opacity(0.12))
                                                )

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(isSelected ? .white : MacTheme.textPrimary)
                                                    .lineLimit(1)
                                                if !item.subtitle.isEmpty {
                                                    Text(item.subtitle)
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.78) : MacTheme.textTertiary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                }
                                            }

                                            Spacer(minLength: 8)

                                            Text(item.category)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(isSelected ? Color.white.opacity(0.8) : MacTheme.textTertiary)

                                            if !item.shortcut.isEmpty {
                                                Text(item.shortcut)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : MacTheme.textSecondary)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 4)
                                                            .fill(isSelected ? Color.white.opacity(0.2) : MacTheme.subtleFill)
                                                    )
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(isSelected ? Color.accentColor : .clear)
                                        )
                                        .contentShape(Rectangle())
                                        .pointingHandCursor()
                                    }
                                    .buttonStyle(.plain)
                                    .id(idx)
                                    .onHover { hovering in
                                        if hovering { selectedIndex = idx }
                                    }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: selectedIndex) { _, next in
                            proxy.scrollTo(next, anchor: .center)
                        }
                    }
                }

                Divider().opacity(0.45)

                HStack(spacing: 14) {
                    Label("↑↓ 选择", systemImage: "arrow.up.arrow.down")
                    Label("Return 执行", systemImage: "return")
                    Spacer()
                    Text("\(items.count) 项结果")
                }
                .font(.system(size: 11))
                .foregroundStyle(MacTheme.textTertiary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .frame(width: 580)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(MacTheme.hairline, lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.24), radius: 28, y: 12)
            .padding(.top, 74)
        }
        .onAppear {
            if !model.workbenchReady && !model.loadingWorkbench { model.reloadWorkbenchData() }
            searchFocused = true
            selectedIndex = 0
            indexCurrentLocalProjectFiles()
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
        .onKeyPress(.downArrow) {
            let count = filteredItems.count
            if count > 0 { selectedIndex = (selectedIndex + 1) % count }
            return .handled
        }
        .onKeyPress(.upArrow) {
            let count = filteredItems.count
            if count > 0 { selectedIndex = (selectedIndex - 1 + count) % count }
            return .handled
        }
    }

    private func close() {
        withAnimation(.snappy(duration: 0.14)) {
            model.showCommandPalette = false
        }
    }

    private func executeSelected() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        let idx = min(selectedIndex, items.count - 1)
        close()
        items[idx].run()
    }

    private func indexCurrentLocalProjectFiles() {
        guard !model.target.isRemote else { projectFiles = []; return }
        let cwd = model.currentWorkspace.currentChat.cwd
        guard !cwd.isEmpty else { projectFiles = []; return }
        Task.detached(priority: .userInitiated) {
            let found = Self.scanLocalProjectFiles(cwd: cwd)
            await MainActor.run {
                self.projectFiles = found
            }
        }
    }

    private nonisolated static func scanLocalProjectFiles(cwd: String) -> [String] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: cwd).standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var found: [String] = []
        let prefix = rootURL.path + "/"
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name == "node_modules" || name == ".build" || name == "dist" || name == "target" {
                enumerator.skipDescendants()
                continue
            }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let path = url.standardizedFileURL.path
                if path.hasPrefix(prefix) {
                    found.append(String(path.dropFirst(prefix.count)))
                    if found.count >= 250 { break }
                }
            }
        }
        return found
    }

    private func buildAllItems() -> [CommandPaletteItem] {
        var list: [CommandPaletteItem] = []

        // 1. Core Actions
        list.append(CommandPaletteItem(
            id: "act-new-chat", category: "操作", icon: "square.and.pencil", iconColor: .accentColor,
            title: "新建 Agent 对话", subtitle: model.currentWorkspace.currentChat.cwd.abbreviatedHomePath, shortcut: "⌘N"
        ) {
            model.activeMode = .agent
            model.startNewChat()
        })

        list.append(CommandPaletteItem(
            id: "act-open-folder", category: "操作", icon: "folder.badge.plus", iconColor: .accentColor,
            title: "打开项目文件夹…", subtitle: "选择新的本机或远端项目目录", shortcut: "⌘O"
        ) {
            model.activeMode = .agent
            model.chooseLocalProject()
        })

        list.append(CommandPaletteItem(
            id: "act-ssh", category: "操作", icon: "server.rack", iconColor: MacTheme.connectedGreen,
            title: "连接或管理远程 SSH…", subtitle: "已连接 \(model.connections.count) 台主机", shortcut: "⇧⌘R"
        ) {
            model.refreshConfiguredHosts()
            model.showRemoteSheet = true
        })

        list.append(CommandPaletteItem(
            id: "act-new-note", category: "操作", icon: "doc.badge.plus", iconColor: Color(nsColor: .systemIndigo),
            title: "新建知识笔记", subtitle: "保存为本地 Markdown 文件", shortcut: "⇧⌘N"
        ) {
            _ = model.createNewNote()
        })

        list.append(CommandPaletteItem(
            id: "act-new-todo", category: "操作", icon: "checklist", iconColor: MacTheme.editAmber,
            title: "切换到待办清单", subtitle: "未完成 \(model.todos.filter { !$0.completed }.count) 项", shortcut: "⌥4"
        ) {
            model.activeMode = .todos
        })

        list.append(CommandPaletteItem(
            id: "act-zip-backup", category: "备份", icon: "archivebox", iconColor: Color(nsColor: .systemTeal),
            title: "导出笔记、图片和待办 ZIP 备份…", subtitle: model.preferences.workspaceDirectory.abbreviatedHomePath, shortcut: "⇧⌘B"
        ) {
            model.exportWorkspaceZipBackup()
        })

        list.append(CommandPaletteItem(
            id: "act-open-settings", category: "操作", icon: "gearshape", iconColor: MacTheme.textSecondary,
            title: "打开设置…", subtitle: "外观、本地数据目录、智能体与插件、CLI 环境", shortcut: "⌘,"
        ) {
            openSettings()
        })

        // 2. Mode & Agent switching
        for mode in WorkspaceMode.allCases {
            list.append(CommandPaletteItem(
                id: "mode-\(mode.rawValue)", category: "工作区", icon: mode.icon, iconColor: .accentColor,
                title: "切换到\(mode.rawValue)", subtitle: "", shortcut: ""
            ) {
                model.activeMode = mode
            })
        }

        // 3. Project Files (current local project)
        for rel in projectFiles {
            list.append(CommandPaletteItem(
                id: "file-\(rel)", category: "项目文件", icon: "doc.text", iconColor: MacTheme.textSecondary,
                title: (rel as NSString).lastPathComponent, subtitle: rel, shortcut: ""
            ) {
                model.activeMode = .agent
                model.openFileInInspector(rel)
            })
        }

        // 4. Knowledge Notes
        for note in model.notes {
            list.append(CommandPaletteItem(
                id: "note-\(note.relativePath)", category: "知识笔记", icon: note.pinned ? "pin.fill" : "doc.plaintext",
                iconColor: Color(nsColor: .systemIndigo),
                title: note.title,
                subtitle: note.tags.isEmpty ? note.excerpt : note.tags.map { "#\($0)" }.joined(separator: " "),
                shortcut: ""
            ) {
                model.selectedNotePath = note.relativePath
                model.activeMode = .notes
            })
        }

        // 5. Todos
        for todo in model.todos {
            list.append(CommandPaletteItem(
                id: "todo-\(todo.id.uuidString)", category: "待办清单",
                icon: todo.completed ? "checkmark.circle.fill" : "circle",
                iconColor: todo.completed ? MacTheme.connectedGreen : MacTheme.editAmber,
                title: todo.title,
                subtitle: todo.projectTag.isEmpty ? "优先级：\(todo.priority.label)" : "#\(todo.projectTag) · 优先级：\(todo.priority.label)",
                shortcut: ""
            ) {
                model.selectedTodoId = todo.id
                model.activeMode = .todos
            })
        }

        // 6. Loaded Agent Threads (across Local & Connected SSH)
        for envTarget in model.desktopTargets {
            let ws = model.workspace(for: envTarget)
            let prefix = envTarget.isRemote ? "SSH · \(envTarget.host)" : "本机"
            for thread in ws.threads {
                list.append(CommandPaletteItem(
                    id: "thread-\(envTarget.id)-\(thread.id)", category: "对话",
                    icon: "bubble.left.and.bubble.right", iconColor: .accentColor,
                    title: thread.title,
                    subtitle: "\(envTarget.agent.displayName) · \(prefix) · \(thread.cwd.abbreviatedHomePath)",
                    shortcut: ""
                ) {
                    model.activeMode = .agent
                    model.switchTarget(envTarget)
                    model.openThread(thread)
                })
            }
        }

        return list
    }
}
