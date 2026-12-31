// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import OrbitDeskCore
import SwiftUI

struct MainWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @State private var presented = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                // The system toggle lives outside SidebarView's focus environment.
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
                            }
                        } label: {
                            Label("切换侧边栏", systemImage: "sidebar.left")
                        }
                        .focusable(false)
                        .focusEffectDisabled()
                        .help("切换侧边栏")
                    }
                }
                .workspaceEntrance(after: 0)
                .navigationSplitViewColumnWidth(min: 246, ideal: 276, max: 360)
        } detail: {
            ZStack(alignment: .top) {
                WorkspacePages { mode in
                    WorkspaceDetail(mode: mode)
                }

                if !model.globalError.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(MacTheme.dangerRed)
                        Text(model.globalError)
                            .font(.system(size: 12.5))
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button {
                            model.globalError = ""
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(MacTheme.dangerRed.opacity(0.35), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                    .padding(.top, 10)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if let host = model.autoConnectErrors.keys.sorted().first {
                    HStack {
                        Text("SSH · " + host + " · " + (model.autoConnectErrors[host] ?? "")).lineLimit(2)
                        Button("关闭") { model.autoConnectErrors[host] = nil }
                    }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                } else if !model.statusBanner.isEmpty {
                    Text(model.statusBanner).lineLimit(2)
                        .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .allowsHitTesting(false)
                        .task(id: model.statusBanner) {
                            do { try await Task.sleep(for: .seconds(3)) } catch { return }
                            model.statusBanner = ""
                        }
                }
            }
            .workspaceEntrance(after: 0.045)
            .background(MacTheme.canvasBackground)
            .toolbar {
                // Codex-style clean leading workspace title & path breadcrumb
                ToolbarItem(placement: .navigation) {
                    WorkspaceTitle().environment(model)
                }

                // Flexible spacer keeps action buttons cleanly pinned to the far trailing edge of the macOS toolbar
                ToolbarItem(placement: .automatic) {
                    Spacer()
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    // Global ⌘K Command Palette button
                    Button {
                        withAnimation(.snappy(duration: 0.16)) {
                            model.showCommandPalette.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                            Text("⌘K")
                                .font(.system(size: 11, design: .monospaced))
                        }
                        .foregroundStyle(MacTheme.textSecondary)
                        .padding(.horizontal, 6)
                    }
                    .pointingHandCursor()
                    .help("打开全局命令面板 (⌘K)")

                    WorkspaceActions().environment(model)
                }
            }
        }
        .environment(\.workspacePresented, presented)
        .task {
            // Commit initial layout before revealing content. Never wait for SSH or the model list.
            guard !presented else { return }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            presented = true
        }
        .overlay {
            if model.showCommandPalette {
                CommandPaletteOverlay()
                    .environment(model)
                    .transition(.opacity)
            }
        }
        .onChange(of: model.showSidebar) { _, show in
            columnVisibility = show ? .all : .detailOnly
        }
        .onChange(of: columnVisibility) { _, vis in
            model.showSidebar = (vis != .detailOnly)
        }
        .sheet(isPresented: $model.showRemoteSheet) {
            RemotePickerSheet()
                .environment(model)
        }
        .sheet(isPresented: $model.showRemoteFoldersSheet) {
            if let info = model.currentRemoteInfo {
                RemoteFolderSheet(info: info, startPath: model.currentWorkspace.currentChat.cwd.isEmpty ? info.home : model.currentWorkspace.currentChat.cwd) { chosen in
                    model.showRemoteFoldersSheet = false
                    model.startNewChat(in: chosen)
                }
                .environment(model)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.collabRemoteFolderHost != nil },
            set: { shown in if !shown { model.collabRemoteFolderHost = nil } }
        )) {
            if let host = model.collabRemoteFolderHost,
               let info = model.connections[host],
               let room = model.selectedCollabRoom {
                let startPath = (room.host == host && !room.cwd.isEmpty) ? room.cwd : info.home
                RemoteFolderSheet(info: info, startPath: startPath) { chosen in
                    model.collabRemoteFolderHost = nil
                    model.setCollabHost(host, cwd: chosen, for: room.id)
                }
                .environment(model)
            }
        }
    }
}

private struct WorkspacePresentedKey: EnvironmentKey {
    static let defaultValue = true
}

private extension EnvironmentValues {
    var workspacePresented: Bool {
        get { self[WorkspacePresentedKey.self] }
        set { self[WorkspacePresentedKey.self] = newValue }
    }
}

private struct WorkspaceEntrance: ViewModifier {
    @Environment(\.workspacePresented) private var presented
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let delay: Double
    let lift: CGFloat

    func body(content: Content) -> some View {
        let visible = presented || reduceMotion
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : lift)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22).delay(delay), value: presented)
    }
}

extension View {
    func workspaceEntrance(after delay: Double, lift: CGFloat = 0) -> some View {
        modifier(WorkspaceEntrance(delay: delay, lift: lift))
    }
}

private struct WorkbenchLoadingView: View {
    @State private var showProgress = false

    var body: some View {
        ZStack {
            if showProgress { ProgressView("正在读取本地数据…") }
        }
        .task {
            // Fast local reads should never flash a progress indicator.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            showProgress = true
        }
    }
}

private struct WorkspaceDetail: View {
    @Environment(AppModel.self) private var model
    let mode: WorkspaceMode

    var body: some View {
        let ws = model.currentWorkspace
        let chat = ws.currentChat
        switch mode {
        case .agent:
            if let id = model.directID, let p = model.agentProfile(for: id) {
                DirectChatView(profile: p).id(id)
            } else if model.noChat {
                VStack(spacing: 18) {
                    Label("欢迎使用 OrbitDesk", systemImage: "sparkles").font(.title2.bold())
                    Text("启用本机助手或在「智能体与插件」添加 OpenAI 兼容 API。")
                    SettingsLink { Text("管理智能体") }
                    Button("重新检测") { model.detectAgents(); model.reconcileDesktop() }
                    Button("暂时跳过，打开笔记") { model.activeMode = .notes }
                }
            } else if chat.inspectorOpen && model.activeMode == .agent {
                if chat.inspectorExpanded {
                    InspectorView(host: model.target.host, chat: chat)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HSplitView {
                        ConversationView(workspace: ws, chat: chat)
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)

                        InspectorView(host: model.target.host, chat: chat)
                            .frame(minWidth: 380, idealWidth: max(model.preferences.inspectorWidth, 540), maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                ConversationView(workspace: ws, chat: chat)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .collab:
            if model.showRoomHome {
                ScrollView {
                    VStack(spacing: 20) {
                        Text("协作首页").font(.title.bold())
                        Button("新建协作室") { _ = model.createCollabRoom() }
                        UsagePanel(rooms: true)
                    }.padding(30).frame(maxWidth: .infinity)
                }
            } else if let room = model.selectedCollabRoom {
                let roomInspector = model.collabInspectorChat(for: room)
                if roomInspector.inspectorOpen && model.activeMode == .collab {
                    if roomInspector.inspectorExpanded {
                        InspectorView(host: room.host, chat: roomInspector)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        HSplitView {
                            CollaborationRoomView(room: room)
                                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)

                            InspectorView(host: room.host, chat: roomInspector)
                                .frame(minWidth: 380, idealWidth: max(model.preferences.inspectorWidth, 540), maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                } else {
                    CollaborationRoomView(room: room)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 12) {
                    Text("还没有协作室")
                        .font(.system(size: 16, weight: .semibold))
                    Button("新建多智能体协作室") {
                        _ = model.createCollabRoom()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .notes, .todos:
            if model.loadingWorkbench {
                WorkbenchLoadingView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.workbenchReady {
                Button("重新读取笔记与待办") { model.reloadWorkbenchData() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if mode == .notes {
                NotesDetailView().id(model.preferences.workspaceDirectory)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TodosDetailView().id(model.preferences.workspaceDirectory)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// One lazily mounted host per mode. Hide inactive pages at the AppKit boundary so
/// switching does not invalidate the enabled state and layout of every row.
struct WorkspacePages<Page: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var page: (WorkspaceMode) -> Page

    var body: some View {
        PageContainer(selection: model.activeMode, page: page)
    }
}

private struct PageContainer<Page: View>: NSViewRepresentable {
    let selection: WorkspaceMode
    @Environment(AppModel.self) private var model
    @ViewBuilder var page: (WorkspaceMode) -> Page

    final class Container: NSView {
        var pages: [WorkspaceMode: NSView] = [:]
        weak var current: NSView?
    }

    func makeNSView(context: Context) -> Container { Container(frame: .zero) }

    func updateNSView(_ container: Container, context: Context) {
        let next: NSView
        if let existing = container.pages[selection] {
            next = existing
        } else {
            let host = NSHostingView(rootView: page(selection).environment(model))
            host.sizingOptions = []
            host.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                host.topAnchor.constraint(equalTo: container.topAnchor),
                host.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            container.pages[selection] = host
            next = host
        }
        guard container.current !== next else { return }
        if let previous = container.current {
            if let responder = previous.window?.firstResponder as? NSView, responder.isDescendant(of: previous) {
                previous.window?.makeFirstResponder(nil)
            }
            previous.isHidden = true
        }
        next.isHidden = false
        container.current = next
    }
}

private struct WorkspaceTitle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chat = model.currentWorkspace.currentChat
        if model.activeMode == .agent && (model.directID != nil || model.noChat) {
            Text(model.directID.flatMap { model.agentProfile(for: $0)?.name } ?? "OrbitDesk")
        } else if model.activeMode == .collab && model.showRoomHome {
            Text("协作首页")
        } else if model.activeMode == .agent {
            let localMissing = !model.target.isRemote && !chat.cwd.isEmpty && !FileManager.default.fileExists(atPath: chat.cwd)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(chat.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if model.target.isRemote {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(model.currentRemoteInfo != nil ? MacTheme.connectedGreen : MacTheme.dangerRed)
                                .frame(width: 6, height: 6)
                            Text(model.target.host)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(MacTheme.subtleFill, in: Capsule())
                    }
                }

                Button {
                    if !model.target.isRemote && !chat.cwd.isEmpty {
                        model.revealProjectOrAncestor(cwd: chat.cwd)
                    } else if !chat.cwd.isEmpty {
                        model.openFileInInspector(".")
                    }
                } label: {
                    HStack(spacing: 4) {
                        if localMissing {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(MacTheme.editAmber)
                        }
                        Text(chat.cwd.isEmpty ? "未选择项目" : chat.cwd.abbreviatedHomePath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(localMissing ? MacTheme.editAmber : MacTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)
                .pointingHandCursor(!chat.cwd.isEmpty)
                .help(chat.cwd.isEmpty ? "" : "\(chat.cwd)\n点按定位或查看项目目录")
            }
            .frame(maxWidth: 420, alignment: .leading)
        } else if model.activeMode == .collab, !model.showRoomHome, let room = model.selectedCollabRoom {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(room.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(model.roomParticipants(for: room).count) 位智能体")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                    if room.isRemote {
                        Text("SSH · \(room.host)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(MacTheme.connectedGreen)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(MacTheme.connectedGreen.opacity(0.12), in: Capsule())
                    }
                }
                Button {
                    if room.isRemote {
                        if model.connections[room.host] != nil {
                            model.collabRemoteFolderHost = room.host
                        } else {
                            model.refreshConfiguredHosts()
                            model.showRemoteSheet = true
                        }
                    } else if !room.cwd.isEmpty {
                        model.revealProjectOrAncestor(cwd: room.cwd)
                    } else {
                        model.chooseCollabProject(for: room.id)
                    }
                } label: {
                    Text(room.cwd.isEmpty ? "未选择项目" : room.cwd.abbreviatedHomePath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MacTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help(room.isRemote ? "点按浏览或更换 \(room.host) 上的远端项目目录" : room.cwd)
            }
            .frame(maxWidth: 440, alignment: .leading)
        } else if model.activeMode == .notes {
            VStack(alignment: .leading, spacing: 1) {
                Text("知识笔记")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(model.preferences.workspaceDirectory.abbreviatedHomePath + "/notes")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(MacTheme.textSecondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text("待办清单")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("已完成 \(model.todos.filter(\.completed).count) / \(model.todos.count)")
                    .font(.system(size: 11))
                    .foregroundStyle(MacTheme.textSecondary)
            }
        }
    }
}

private struct WorkspaceActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ws = model.currentWorkspace
        let chat = ws.currentChat
        HStack(spacing: 8) {
            if model.activeMode == .agent && model.directID == nil && !model.noChat {
                if let threadId = chat.threadId {
                    Button {
                        let summary = ThreadSummary(id: threadId, title: chat.title, cwd: chat.cwd, updatedMs: 0, model: chat.model, sourceDataDir: chat.sourceDataDir)
                        model.openThread(summary, reload: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(chat.isBusy)
                    .pointingHandCursor(!chat.isBusy)
                    .help("重新读取会话")

                    if model.target.agent == .codex && !ws.showArchived && !model.isCurrentTargetOffline {
                        Button {
                            let summary = ThreadSummary(id: threadId, title: chat.title, cwd: chat.cwd, updatedMs: 0, model: chat.model, sourceDataDir: chat.sourceDataDir)
                            model.openThread(summary, fork: true)
                        } label: {
                            Label("分支", systemImage: "arrow.triangle.branch")
                        }
                        .disabled(chat.isBusy)
                        .pointingHandCursor(!chat.isBusy)
                        .help("从当前对话创建分支")
                    }
                }

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.toggleInspector()
                    }
                } label: {
                    Label("目录与文件", systemImage: "sidebar.right")
                        .symbolVariant(chat.inspectorOpen ? .fill : .none)
                }
                .disabled(chat.cwd.isEmpty)
                .pointingHandCursor(!chat.cwd.isEmpty)
                .help("显示或隐藏项目目录树与文档预览 (⌘⇧E)")
            } else if model.activeMode == .collab, !model.showRoomHome, let room = model.selectedCollabRoom {
                let roomInspector = model.collabInspectorChat(for: room)
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.toggleInspector()
                    }
                } label: {
                    Label("目录与文件", systemImage: "sidebar.right")
                        .symbolVariant(roomInspector.inspectorOpen ? .fill : .none)
                }
                .disabled(room.cwd.isEmpty)
                .pointingHandCursor(!room.cwd.isEmpty)
                .help("显示或隐藏协作室共享的项目文件检查器 (⌘⇧E)")
            } else {
                Button {
                    model.exportWorkspaceZipBackup()
                } label: {
                    Label("ZIP 备份", systemImage: "archivebox")
                }
                .pointingHandCursor()
                .help("导出笔记、图片和待办 ZIP 备份 (⇧⌘B)")
            }
        }
        .labelStyle(.iconOnly)
    }
}
