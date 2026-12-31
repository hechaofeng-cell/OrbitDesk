import OrbitDeskCore
import SwiftUI

/// Codex-inspired ultra-clean macOS vibrancy sidebar with unified Local + SSH environment tree,
/// real directory paths, missing-folder badges, and one-click archive/delete cleanup.
struct SidebarView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppModel.self) private var model
    @State private var visitedModes: Set<WorkspaceMode> = [.agent]

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            GlassSegments("工作区模式", selection: $model.activeMode, height: 34, title: \.rawValue)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

            ZStack {
                if visitedModes.contains(.agent) || model.activeMode == .agent {
                    AgentSidebarContent()
                        .opacity(model.activeMode == .agent ? 1 : 0)
                        .allowsHitTesting(model.activeMode == .agent)
                        .accessibilityHidden(model.activeMode != .agent)
                }
                if visitedModes.contains(.collab) || model.activeMode == .collab {
                    CollabSidebarContent()
                        .opacity(model.activeMode == .collab ? 1 : 0)
                        .allowsHitTesting(model.activeMode == .collab)
                        .accessibilityHidden(model.activeMode != .collab)
                }
                if visitedModes.contains(.notes) || model.activeMode == .notes {
                    WorkbenchSidebar(notes: true)
                        .opacity(model.activeMode == .notes ? 1 : 0)
                        .allowsHitTesting(model.activeMode == .notes)
                        .accessibilityHidden(model.activeMode != .notes)
                }
                if visitedModes.contains(.todos) || model.activeMode == .todos {
                    WorkbenchSidebar(notes: false)
                        .opacity(model.activeMode == .todos ? 1 : 0)
                        .allowsHitTesting(model.activeMode == .todos)
                        .accessibilityHidden(model.activeMode != .todos)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: model.activeMode) { _, mode in
                visitedModes.insert(mode)
            }

            Divider().opacity(0.45)

            HStack(spacing: 4) {
                Button {
                    openWindow(id: "scheduled-jobs")
                } label: {
                    Label("定时任务", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .macHover(cornerRadius: 7)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                SettingsLink {
                    HStack(spacing: 8) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                            .frame(width: 16)
                        Text("设置")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MacTheme.textPrimary)
                        Spacer(minLength: 4)
                        Text("⌘,")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .macHover(cornerRadius: 7)
                    .pointingHandCursor()
                }
                .buttonStyle(.plain)
                .help("打开 OrbitDesk 设置 (⌘,)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .focusEffectDisabled()
    }
}

private struct AgentSidebarContent: View {
    @Environment(AppModel.self) private var model
    @State private var collapsedEnvironments: Set<String> = []

    var body: some View {
        @Bindable var model = model
        @Bindable var activeWs = model.currentWorkspace
        VStack(spacing: 0) {
            // Codex-style Quiet Header Actions
            VStack(spacing: 6) {
                // Compact Agent Switcher (Codex / Antigravity)
                HStack(spacing: 6) {
                    GlassSegments("Agent", selection: Binding(
                        get: { model.target.agent },
                        set: { model.switchTarget(AgentTarget(agent: $0, host: model.target.host)) }
                    ), height: 30, title: \.displayName)

                    let anyLoading = model.unifiedTargetsForCurrentAgent.contains { model.workspace(for: $0).isLoadingList }
                    Button {
                        for tgt in model.unifiedTargetsForCurrentAgent {
                            Task { await model.loadThreads(for: tgt, more: false, force: true) }
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(width: 24, height: 24)
                            .rotationEffect(.degrees(anyLoading ? 360 : 0))
                            .animation(anyLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: anyLoading)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MacTheme.textSecondary)
                    .macHover(cornerRadius: 6)
                    .pointingHandCursor()
                    .help("强制刷新全部会话列表 (⌘R)")
                }

                if !model.target.isRemote {
                    SidebarQuota(agent: model.target.agent, visible: model.activeMode == .agent && model.showSidebar)
                }

                // Antigravity Data Source Picker (全部 / 桌面端 / CLI)
                if model.target.agent == .agy {
                    HStack(spacing: 6) {
                        Text("数据源")
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.textTertiary)
                        GlassSegments("Antigravity 数据源", selection: Binding(
                            get: { model.preferences.agyDataSource },
                            set: { model.setAgyDataSource($0) }
                        ), height: 26, title: \.label)
                    }
                    .help("「全部」合并桌面端 (~/.gemini/antigravity) 与 CLI (~/.gemini/antigravity-cli) 的会话")
                }

                // Quiet Codex-style primary action rows (no bulky heavy blue block)
                VStack(spacing: 2) {
                    SidebarActionRow(icon: "square.and.pencil", title: "新对话", shortcut: "⌘N") {
                        model.startNewChat()
                    }
                    SidebarActionRow(icon: "folder.badge.plus", title: model.target.isRemote ? "打开远端项目…" : "打开本机项目…", shortcut: "⌘O") {
                        model.chooseLocalProject()
                    }
                    let sshTitle: String = {
                        if !model.connections.isEmpty {
                            return "远程 SSH（已连 \(model.connections.count) 台）"
                        }
                        if !model.connectingSSHHosts.isEmpty {
                            return "正在自动连接 SSH…"
                        }
                        return "连接远程 SSH…"
                    }()
                    SidebarActionRow(
                        icon: "server.rack",
                        title: sshTitle,
                        shortcut: "⇧⌘R",
                        accentDot: !model.connections.isEmpty ? MacTheme.connectedGreen : (!model.connectingSSHHosts.isEmpty ? MacTheme.editAmber : nil)
                    ) {
                        model.refreshConfiguredHosts()
                        model.showRemoteSheet = true
                    }
                }

                // Quiet macOS Search Field + Project Filter Popover Button
                HStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.textTertiary)
                        TextField("搜索项目、路径或对话", text: $activeWs.filterText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !activeWs.filterText.isEmpty {
                            Button {
                                activeWs.filterText = ""
                            } label: {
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

                    let hasCustomFilter = model.preferences.projectFilter.hasCustomActiveFilters && !model.showAllProjectsOverride
                    Button {
                        model.showProjectFilterPopover.toggle()
                    } label: {
                        Image(systemName: hasCustomFilter ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(model.showAllProjectsOverride ? MacTheme.editAmber : (hasCustomFilter ? Color.accentColor : MacTheme.textSecondary))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .macHover(cornerRadius: 6)
                    .pointingHandCursor()
                    .help(model.showAllProjectsOverride ? "当前正在临时显示全部项目（点按管理筛选）" : "筛选项目与管理隐藏目录")
                    .popover(isPresented: $model.showProjectFilterPopover, arrowEdge: .bottom) {
                        ProjectFilterPopover()
                            .environment(model)
                    }
                }

                if model.showAllProjectsOverride {
                    HStack(spacing: 6) {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                            .foregroundStyle(MacTheme.editAmber)
                        Text("正在预览全部项目")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                        Spacer(minLength: 4)
                        Button("恢复筛选") {
                            model.showAllProjectsOverride = false
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(MacTheme.editAmber)
                        .pointingHandCursor()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(MacTheme.editAmber.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.45)

            // Unified Environment + Project + Thread Tree
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // Active running & unsaved jobs across active workspace
                    let jobs = activeWs.activeJobs
                    if !jobs.isEmpty {
                        Text("进行中与草稿")
                            .font(MacTheme.sidebarGroupFont)
                            .foregroundStyle(MacTheme.textTertiary)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                            .padding(.bottom, 2)

                        ForEach(jobs) { job in
                            activeJobRow(job, selected: activeWs.currentChatId == job.id) {
                                activeWs.currentChatId = job.id
                            }
                        }
                    }

                    // Unified Tree: Local Mac + Every Connected SSH Host
                    ForEach(model.unifiedTargetsForCurrentAgent) { envTarget in
                        EnvironmentTreeSection(
                            envTarget: envTarget,
                            workspace: model.workspace(for: envTarget),
                            isActiveEnvironment: model.target == envTarget,
                            isCollapsed: collapsedEnvironments.contains(envTarget.id),
                            onToggleCollapse: {
                                if collapsedEnvironments.contains(envTarget.id) {
                                    collapsedEnvironments.remove(envTarget.id)
                                } else {
                                    collapsedEnvironments.insert(envTarget.id)
                                }
                            }
                        )
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func activeJobRow(_ job: ChatState, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if job.isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 14, height: 14)
                } else if job.hasUnsaved {
                    Circle()
                        .fill(MacTheme.editAmber)
                        .frame(width: 7, height: 7)
                        .frame(width: 14)
                } else {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 14)
                }

                Text((job.hasUnsaved ? "未保存 · " : "") + (job.title.isEmpty ? "草稿" : job.title))
                    .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? MacTheme.textPrimary : MacTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? MacTheme.selectedFill : .clear)
            )
            .macHover(cornerRadius: 7)
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }
}

private struct SidebarActionRow: View {
    let icon: String
    let title: String
    let shortcut: String
    var accentDot: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MacTheme.textSecondary)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(MacTheme.textPrimary)
                    .lineLimit(1)
                if let dot = accentDot {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                Spacer(minLength: 4)
                Text(shortcut)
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
    }
}

/// Top-level environment tree node (Local Mac or a connected SSH host) containing its projects and threads.
private struct EnvironmentTreeSection: View {
    @Environment(AppModel.self) private var model
    let envTarget: AgentTarget
    @Bindable var workspace: TargetWorkspace
    let isActiveEnvironment: Bool
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void

    var body: some View {
        let missingCount = workspace.missingDirectoryCount
        let isRemoteConnected = !envTarget.isRemote || model.connections[envTarget.host] != nil
        let filterResult = model.projectFilterResult(for: envTarget)

        LazyVStack(alignment: .leading, spacing: 2) {
            // Environment Tree Header
            HStack(spacing: 5) {
                Button {
                    if !isActiveEnvironment {
                        model.switchTarget(envTarget)
                    } else {
                        onToggleCollapse()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MacTheme.textTertiary)
                            .frame(width: 10)

                        if envTarget.isRemote {
                            let isConnecting = model.connectingSSHHosts.contains(envTarget.host)
                            Circle()
                                .fill(isRemoteConnected ? MacTheme.connectedGreen : (isConnecting ? MacTheme.editAmber : MacTheme.dangerRed))
                                .frame(width: 6.5, height: 6.5)
                            Text("SSH · \(envTarget.host)")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isActiveEnvironment ? MacTheme.textPrimary : MacTheme.textSecondary)
                                .lineLimit(1)
                        } else {
                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(MacTheme.textSecondary)
                            Text("本机")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(isActiveEnvironment ? MacTheme.textPrimary : MacTheme.textSecondary)
                        }

                        Text("· \(filterResult.visibleThreadCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.textTertiary)

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .contextMenu {
                    Button("展开全部项目") {
                        let allCwds = Set(filterResult.groups.map(\.cwd))
                        workspace.expandedProjects.formUnion(allCwds)
                    }
                    Button("收起全部项目") {
                        workspace.expandedProjects.removeAll()
                    }
                    Divider()
                    Button("筛选项目与管理隐藏…") {
                        model.showProjectFilterPopover = true
                    }
                    if !envTarget.isRemote && missingCount > 0 {
                        Button(model.preferences.projectFilter.hideMissingDirectories
                               ? "显示已删除目录的历史记录（\(missingCount) 个）"
                               : "隐藏已删除目录的历史记录") {
                            model.updateProjectFilter { $0.hideMissingDirectories.toggle() }
                        }
                    }
                }

                // Codex archive switcher
                if envTarget.agent == .codex {
                    Button {
                        model.switchTarget(envTarget)
                        workspace.showArchived.toggle()
                        workspace.threads = []
                        workspace.cursor = nil
                        Task { await model.loadThreads(for: envTarget, more: false, archived: workspace.showArchived, force: false) }
                    } label: {
                        if workspace.showArchived {
                            Text("返回")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "archivebox")
                                .font(.system(size: 11))
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .macHover(cornerRadius: 4)
                    .pointingHandCursor()
                    .help(workspace.showArchived ? "返回最近会话" : "查看已归档会话")
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 3)

            if !isCollapsed {
                if envTarget.isRemote && !isRemoteConnected {
                    let isConnecting = model.connectingSSHHosts.contains(envTarget.host)
                    if isConnecting {
                        HStack(spacing: 7) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("正在自动连接 \(envTarget.host)…")
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                        .padding(.horizontal, 10)
                    } else {
                        Button {
                            Task {
                                do {
                                    _ = try await model.ensureRemoteConnected(host: envTarget.host, persistHost: true)
                                } catch {
                                    model.globalError = "\(envTarget.host) · \(error.localizedDescription)"
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "wifi.slash")
                                Text("已断开 · 点按立即重连 \(envTarget.host)")
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.dangerRed)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .padding(.horizontal, 10)
                    }
                }

                if !workspace.listError.isEmpty {
                    Text(workspace.listError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.dangerRed)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .textSelection(.enabled)
                }

                if !workspace.listNotice.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(workspace.listNotice)
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.textSecondary)
                        Button {
                            model.copyText("agy acp --app-data-dir antigravity --login")
                            model.statusBanner = "已拷贝远端授权命令"
                        } label: {
                            Label("拷贝远端授权命令", systemImage: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(MacTheme.editAmber)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacTheme.editAmber.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(MacTheme.editAmber.opacity(0.22), lineWidth: 0.6))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                }

                let groups = filterResult.groups
                let isSearching = !workspace.filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ForEach(groups) { group in
                    let isExpanded = isSearching || workspace.expandedProjects.contains(group.cwd)
                    ProjectGroupRow(
                        envTarget: envTarget,
                        group: group,
                        isArchivedView: workspace.showArchived,
                        isFolded: !isExpanded,
                        activeThreadId: isActiveEnvironment ? workspace.currentChat.threadId : nil,
                        onToggleFold: {
                            withAnimation(.snappy(duration: 0.16)) {
                                if workspace.expandedProjects.contains(group.cwd) {
                                    workspace.expandedProjects.remove(group.cwd)
                                } else {
                                    workspace.expandedProjects.insert(group.cwd)
                                }
                            }
                        },
                        onNewChat: {
                            model.switchTarget(envTarget)
                            model.startNewChat(in: group.cwd)
                        },
                        onOpenProjectTree: {
                            model.switchTarget(envTarget)
                            if workspace.currentChat.cwd != group.cwd {
                                model.startNewChat(in: group.cwd)
                            }
                            model.openFileInInspector(".")
                        },
                        onSelectThread: { thread in
                            model.switchTarget(envTarget)
                            model.openThread(thread)
                        }
                    )
                }

                if !workspace.isLoadingList && groups.isEmpty && workspace.listError.isEmpty {
                    if !isSearching && filterResult.filteredOutProjectCount > 0 {
                        HStack(spacing: 6) {
                            Text("已隐藏 \(filterResult.filteredOutProjectCount) 个目录")
                                .font(.system(size: 11.5))
                                .foregroundStyle(MacTheme.textTertiary)
                            Button("调整筛选") {
                                model.showProjectFilterPopover = true
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .pointingHandCursor()
                        }
                        .padding(.leading, 26)
                        .padding(.vertical, 8)
                    } else {
                        Text(isSearching ? "无匹配结果" : "暂无会话")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textTertiary)
                            .padding(.leading, 26)
                            .padding(.vertical, 8)
                    }
                } else if !groups.isEmpty && filterResult.filteredOutProjectCount > 0 {
                    Button {
                        model.showProjectFilterPopover = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "eye.slash")
                                .font(.system(size: 9.5))
                            Text("已筛选隐藏 \(filterResult.filteredOutProjectCount) 个不常用/临时目录")
                                .font(.system(size: 10.5))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                        }
                        .foregroundStyle(MacTheme.textTertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .macHover(cornerRadius: 6)
                        .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .help("点按打开项目筛选，可预览或恢复被隐藏的目录")
                }

                if workspace.cursor != nil {
                    Button {
                        Task { await model.loadThreads(for: envTarget, more: true) }
                    } label: {
                        Text(workspace.isLoadingList ? "正在加载…" : "加载更多")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .disabled(workspace.isLoadingList)
                    .padding(.horizontal, 12)
                }
            }
        }
    }
}

private struct ProjectGroupRow: View {
    @Environment(AppModel.self) private var model
    let envTarget: AgentTarget
    let group: ProjectGroup
    let isArchivedView: Bool
    let isFolded: Bool
    let activeThreadId: String?
    let onToggleFold: () -> Void
    let onNewChat: () -> Void
    let onOpenProjectTree: () -> Void
    let onSelectThread: (ThreadSummary) -> Void

    @State private var groupHovered = false

    private var cwd: String { group.cwd }
    private var folderName: String { group.folderName }
    private var existsOnDisk: Bool { group.existsOnDisk }
    private var threads: [ThreadSummary] { group.items }

    var body: some View {
        let isPreviewHidden = model.showAllProjectsOverride && (group.isExplicitlyHidden || group.isTempOrScratch)
        LazyVStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Button(action: onToggleFold) {
                    HStack(alignment: .center, spacing: 5) {
                        Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(MacTheme.textTertiary)
                            .frame(width: 11)

                        Image(systemName: existsOnDisk ? "folder" : "folder.badge.questionmark")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(existsOnDisk ? MacTheme.textSecondary : MacTheme.editAmber)

                        HStack(spacing: 4) {
                            Text(folderName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(existsOnDisk ? MacTheme.textPrimary : MacTheme.textSecondary)
                                .strikethrough(!existsOnDisk, color: MacTheme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if group.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(Color.accentColor.opacity(0.85))
                                    .help("已置顶项目")
                            }

                            if !existsOnDisk {
                                Text("已删")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(MacTheme.editAmber)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(MacTheme.editAmber.opacity(0.14), in: Capsule())
                            } else if isPreviewHidden {
                                Text(group.isExplicitlyHidden ? "已隐藏" : "临时")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(MacTheme.textTertiary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(MacTheme.subtleFill, in: Capsule())
                            }
                        }

                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help(existsOnDisk ? cwd : "\(cwd)\n（此目录已从磁盘删除，右键可清理历史记录或定位原上级目录）")

                if !cwd.isEmpty {
                    ZStack(alignment: .trailing) {
                        if isFolded && !groupHovered {
                            Text("\(threads.count)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(MacTheme.textTertiary)
                                .padding(.trailing, 4)
                        }
                        HStack(spacing: 2) {
                            if existsOnDisk {
                                Button(action: onOpenProjectTree) {
                                    Image(systemName: "list.bullet.indent")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(MacTheme.textSecondary)
                                        .frame(width: 19, height: 19)
                                }
                                .buttonStyle(.plain)
                                .macHover(cornerRadius: 4)
                                .pointingHandCursor()
                                .help("打开项目目录树")

                                Button(action: onNewChat) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(MacTheme.textSecondary)
                                        .frame(width: 19, height: 19)
                                }
                                .buttonStyle(.plain)
                                .macHover(cornerRadius: 4)
                                .pointingHandCursor()
                                .help("在此项目新建对话")
                            } else {
                                Button {
                                    model.deleteProjectThreads(cwd: cwd, in: envTarget)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(MacTheme.dangerRed)
                                        .frame(width: 19, height: 19)
                                }
                                .buttonStyle(.plain)
                                .macHover(cornerRadius: 4)
                                .pointingHandCursor()
                                .help("清理该已删除目录的全部 \(envTarget.agent.displayName) 历史记录")
                            }
                        }
                        .opacity(groupHovered ? 1 : 0.001)
                    }
                }
            }
            .opacity(isPreviewHidden ? 0.65 : 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .macHover(cornerRadius: 7)
            .onHover { groupHovered = $0 }
            .contextMenu {
                projectContextMenu
            }
            .padding(.horizontal, 6)

            if !isFolded {
                ForEach(threads) { thread in
                    ThreadListRow(
                        envTarget: envTarget,
                        thread: thread,
                        isArchivedView: isArchivedView,
                        isSelected: activeThreadId == thread.id,
                        onSelect: { onSelectThread(thread) }
                    )
                }
            }
        }
        .padding(.bottom, 3)
    }

    @ViewBuilder
    private var projectContextMenu: some View {
        if !cwd.isEmpty {
            Button {
                model.togglePinProject(host: envTarget.host, cwd: cwd)
            } label: {
                Label(group.isPinned ? "取消置顶" : "置顶此项目", systemImage: group.isPinned ? "pin.slash" : "pin")
            }
            Divider()
        }
        if existsOnDisk {
            Button("在此项目新建对话") { onNewChat() }
            Button("在右侧打开目录树") { onOpenProjectTree() }
        }
        if !envTarget.isRemote && !cwd.isEmpty {
            Button(existsOnDisk ? "在访达中显示目录" : "定位原上级目录…") {
                model.revealProjectOrAncestor(cwd: cwd)
            }
        }
        if !cwd.isEmpty {
            Button("拷贝完整路径") { model.copyText(cwd) }
            Divider()
            let exactKey = ProjectFilterEngine.projectKey(host: envTarget.host, cwd: cwd)
            if model.preferences.projectFilter.hiddenProjects.contains(exactKey) {
                Button {
                    model.unhideProject(host: envTarget.host, cwd: cwd)
                } label: {
                    Label("取消隐藏此项目", systemImage: "eye")
                }
            } else if group.isExplicitlyHidden {
                Button("在筛选菜单管理忽略目录…") {
                    model.showProjectFilterPopover = true
                }
            } else {
                Button {
                    model.hideProject(host: envTarget.host, cwd: cwd)
                } label: {
                    Label("隐藏此项目（不删历史）", systemImage: "eye.slash")
                }
                if let parentDir = ProjectFilterEngine.hideableParentDirectory(for: cwd) {
                    let parentName = (parentDir as NSString).lastPathComponent
                    Button {
                        model.hideParentDirectory(host: envTarget.host, parentDir: parentDir)
                    } label: {
                        Label("隐藏父目录「\(parentName)」下的全部项目", systemImage: "folder.badge.minus")
                    }
                }
            }
        }
        if !threads.isEmpty {
            Divider()
            if envTarget.agent == .codex && !isArchivedView {
                Button("归档该项目全部会话（\(threads.count) 条）") {
                    model.archiveProjectThreads(cwd: cwd, in: envTarget)
                }
            }
            Button("永久删除该项目全部历史记录（\(threads.count) 条）", role: .destructive) {
                model.deleteProjectThreads(cwd: cwd, in: envTarget)
            }
        }
    }
}

private struct ProjectFilterPopover: View {
    @Environment(AppModel.self) private var model

    private var filter: ProjectFilterPreferences {
        model.preferences.projectFilter
    }

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("项目筛选")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if filter.hasNonDefaultFilterSettings || model.showAllProjectsOverride {
                    Button("恢复默认") {
                        model.resetProjectFiltersToDefault()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .pointingHandCursor()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("隐藏临时与一次性目录", isOn: Binding(
                        get: { filter.hideTempAndScratch },
                        set: { val in model.updateProjectFilter { $0.hideTempAndScratch = val } }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox)
                    Text("自动过滤 /tmp、Codex 日期聊天目录及内部空目录")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MacTheme.textTertiary)
                        .padding(.leading, 18)
                }

                Toggle("隐藏已删除的本机目录", isOn: Binding(
                    get: { filter.hideMissingDirectories },
                    set: { val in model.updateProjectFilter { $0.hideMissingDirectories = val } }
                ))
                .font(.system(size: 12))
                .toggleStyle(.checkbox)

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("仅显示置顶项目（\(filter.pinnedProjects.count)）", isOn: Binding(
                        get: { filter.onlyPinned },
                        set: { val in model.updateProjectFilter { $0.onlyPinned = val } }
                    ))
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox)
                    if filter.pinnedProjects.isEmpty {
                        Text("右键任意项目可置顶，置顶项目永不被自动隐藏")
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacTheme.textTertiary)
                            .padding(.leading, 18)
                    }
                }

                Toggle("仅显示多会话项目（≥2 条）", isOn: Binding(
                    get: { filter.hideSingleThreadProjects },
                    set: { val in model.updateProjectFilter { $0.hideSingleThreadProjects = val } }
                ))
                .font(.system(size: 12))
                .toggleStyle(.checkbox)
            }

            HStack(spacing: 8) {
                Text("活跃时间")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textSecondary)
                Picker("活跃时间", selection: Binding(
                    get: { filter.recentDaysLimit },
                    set: { val in model.updateProjectFilter { $0.recentDaysLimit = val } }
                )) {
                    Text("不限").tag(0)
                    Text("近 7 天").tag(7)
                    Text("近 30 天").tag(30)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
            }

            Divider().opacity(0.6)

            Toggle("暂时显示全部项目（预览模式）", isOn: $model.showAllProjectsOverride)
                .font(.system(size: 12))
                .toggleStyle(.switch)
                .controlSize(.mini)

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("手动隐藏与忽略目录")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(MacTheme.textSecondary)
                    Spacer()
                    if filter.hiddenRuleCount > 0 {
                        Button("全部恢复") {
                            model.clearHiddenProjectRules()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                        .pointingHandCursor()
                    }
                }

                if filter.hiddenRuleCount > 0 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(filter.ignoredPrefixes, id: \.self) { key in
                                let parsed = ProjectFilterEngine.parseProjectKey(key)
                                HStack(spacing: 6) {
                                    Image(systemName: "folder.badge.minus")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(MacTheme.editAmber)
                                    Text(ProjectFilterEngine.displayLabel(forKey: key))
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("整目录")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(MacTheme.textTertiary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 0.5)
                                        .background(MacTheme.subtleFill, in: Capsule())
                                    Spacer(minLength: 4)
                                    Button {
                                        model.removeIgnoredPrefix(key: key)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(MacTheme.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHandCursor()
                                    .help("取消忽略此目录")
                                }
                                .help(parsed.path)
                            }

                            ForEach(filter.hiddenProjects, id: \.self) { key in
                                let parsed = ProjectFilterEngine.parseProjectKey(key)
                                HStack(spacing: 6) {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(MacTheme.textTertiary)
                                    Text(ProjectFilterEngine.displayLabel(forKey: key))
                                        .font(.system(size: 11.5))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Button {
                                        model.unhideProject(key: key)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(MacTheme.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHandCursor()
                                    .help("恢复显示此项目")
                                }
                                .help(parsed.path)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                } else {
                    Text("右键项目可「隐藏此项目」或「隐藏整个父目录」")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MacTheme.textTertiary)
                }

                Button {
                    model.showProjectFilterPopover = false
                    model.chooseIgnoredLocalPrefix()
                } label: {
                    Label("添加要忽略的本机父目录…", systemImage: "folder.badge.minus")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

private struct ThreadListRow: View {
    @Environment(AppModel.self) private var model
    let envTarget: AgentTarget
    let thread: ThreadSummary
    let isArchivedView: Bool
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                if thread.parent != nil {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10))
                        .foregroundStyle(MacTheme.textTertiary)
                }
                Text(thread.title)
                    .font(MacTheme.sidebarItemFont)
                    .fontWeight(isSelected ? .medium : .regular)
                    .foregroundStyle(isSelected ? MacTheme.textPrimary : MacTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Text(MacTheme.relativeDate(thread.updatedMs))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MacTheme.textTertiary)
            }
            .padding(.leading, 24)
            .padding(.trailing, 10)
            .padding(.vertical, 5.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? MacTheme.selectedFill : (hovered ? MacTheme.hoverFill : .clear))
            )
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .contextMenu {
            if envTarget.agent == .codex {
                Button("重命名会话…") {
                    model.promptRenameThread(thread, in: envTarget)
                }
                if isArchivedView {
                    Button("取消归档") {
                        model.unarchiveThread(thread, in: envTarget)
                    }
                } else {
                    Button("归档会话") {
                        model.archiveThread(thread, in: envTarget)
                    }
                }
                Divider()
            }
            Button("永久删除会话", role: .destructive) {
                model.deleteThread(thread, in: envTarget)
            }
            Divider()
            Button("拷贝项目路径") { model.copyText(thread.cwd) }
            if !envTarget.isRemote && !thread.cwd.isEmpty {
                Button("在访达中显示项目目录") {
                    model.revealProjectOrAncestor(cwd: thread.cwd)
                }
            }
        }
        .padding(.horizontal, 6)
        .help("\(thread.title)\n\(thread.cwd)")
    }
}

private struct WorkbenchSidebar: View {
    @Environment(AppModel.self) private var model
    let notes: Bool

    var body: some View {
        Group {
            if notes { NotesSidebarContent() } else { TodosSidebarContent() }
        }
        .disabled(!model.workbenchReady || model.loadingWorkbench)
    }
}
