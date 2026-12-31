import OrbitDeskCore
import SwiftUI
import UniformTypeIdentifiers

struct ConversationView: View {
    @Environment(AppModel.self) private var model
    var workspace: TargetWorkspace
    var chat: ChatState

    @State private var isDropTargeted = false
    @State private var activeTurnId: UUID?
    @State private var highlightedTurnId: UUID?
    @State private var suppressAppearTracking = false

    var body: some View {
        let turns = chat.turns

        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ZStack(alignment: .topLeading) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                if chat.threadId == nil && chat.messages.isEmpty && !chat.isBusy && chat.error.isEmpty {
                                    AgentWelcomeCanvas(workspace: workspace, chat: chat)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: max(geo.size.height - 36, 320), alignment: .center)
                                } else {
                                    if chat.messages.count > chat.messageLimit {
                                        Button {
                                            chat.messageLimit += 100
                                        } label: {
                                            Label("显示更早的消息（还有 \(chat.messages.count - chat.messageLimit) 条）", systemImage: "arrow.up.circle")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .background(Color.accentColor.opacity(0.08), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .frame(maxWidth: .infinity)
                                        .padding(.bottom, 16)
                                    }

                                    let visibleMessages = Array(chat.messages.suffix(chat.messageLimit))
                                    let canFork = !model.isCurrentTargetOffline
                                        && chat.threadId != nil
                                        && !chat.isBusy
                                        && model.target.agent == .codex
                                        && !workspace.showArchived

                                    TranscriptListView(
                                        messages: visibleMessages,
                                        project: model.target.isRemote ? nil : chat.cwd,
                                        live: chat.isBusy,
                                        onOpenFile: { path in model.openFileInInspector(path) },
                                        onForkTurn: canFork ? { turnId in
                                            guard let tid = chat.threadId else { return }
                                            let summary = ThreadSummary(id: tid, title: chat.title, cwd: chat.cwd, updatedMs: 0, model: chat.model, sourceDataDir: chat.sourceDataDir)
                                            model.openThread(summary, fork: true, turn: turnId)
                                        } : nil,
                                        onReusePrompt: { text in
                                            chat.draft = text
                                        },
                                        highlightedTurnId: highlightedTurnId,
                                        onUserTurnAppear: { turnId in
                                            if !suppressAppearTracking {
                                                activeTurnId = turnId
                                            }
                                        }
                                    )
                                }

                                if !chat.status.isEmpty {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("\(chat.status)…")
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .padding(.vertical, 12)
                                    .id("status-anchor")
                                }

                                if !chat.error.isEmpty {
                                    HStack(alignment: .top, spacing: 10) {
                                        Image(systemName: "exclamationmark.circle.fill")
                                            .foregroundStyle(MacTheme.dangerRed)
                                            .padding(.top, 1)
                                        Text(chat.error)
                                            .font(.system(size: 13))
                                            .foregroundStyle(MacTheme.textPrimary)
                                            .textSelection(.enabled)
                                        Spacer(minLength: 8)
                                    }
                                    .padding(12)
                                    .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(MacTheme.dangerRed.opacity(0.22), lineWidth: 0.75)
                                    )
                                    .padding(.vertical, 10)
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom-anchor")
                            }
                            .frame(maxWidth: 740, alignment: .leading)
                            .padding(.leading, turns.count >= 2 ? 38 : 28)
                            .padding(.trailing, 26)
                            .padding(.top, 18)
                            .padding(.bottom, 16)
                            .frame(maxWidth: .infinity)
                        }
                        .onChange(of: chat.messages.count) { _, _ in
                            activeTurnId = chat.turns.last?.id
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        }
                        .onChange(of: chat.messages.last?.text.count) { _, _ in
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }
                        .onChange(of: chat.id) { _, _ in
                            activeTurnId = chat.turns.last?.id
                            highlightedTurnId = nil
                            proxy.scrollTo("bottom-anchor", anchor: .bottom)
                        }

                        if turns.count >= 2 {
                            TurnTimelineRailView(
                                turns: turns,
                                activeTurnId: activeTurnId,
                                viewportSize: geo.size,
                                onSelectTurn: { turn in
                                    let needed = chat.messages.count - turn.messageIndex
                                    let needsExpand = needed > chat.messageLimit
                                    if needsExpand {
                                        chat.messageLimit = needed + 20
                                    }
                                    activeTurnId = turn.id
                                    highlightedTurnId = turn.id
                                    suppressAppearTracking = true

                                    if needsExpand {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                            withAnimation(.easeInOut(duration: 0.24)) {
                                                proxy.scrollTo(turn.anchorId, anchor: .top)
                                            }
                                        }
                                    } else {
                                        withAnimation(.easeInOut(duration: 0.24)) {
                                            proxy.scrollTo(turn.anchorId, anchor: .top)
                                        }
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                                        suppressAppearTracking = false
                                    }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.35) {
                                        if highlightedTurnId == turn.id {
                                            highlightedTurnId = nil
                                        }
                                    }
                                }
                            )
                        }
                    }
                }
            }

            ComposerView(workspace: workspace, chat: chat)
                .frame(maxWidth: 796)
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
                .padding(.top, 4)
        }
        .background(MacTheme.canvasBackground)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(Color.accentColor.opacity(0.06).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: model.target.isRemote ? "paperclip.circle" : "folder.badge.plus")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(Color.accentColor)
                            Text(model.target.isRemote
                                 ? "松开以添加为附件（图片、PDF、PPTX、Word、Excel 与代码；不写入远端）"
                                 : "松开以添加附件，或拖入文件夹切换项目")
                                .font(.system(size: 13.5, weight: .medium))
                        }
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(16)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        model.handleDroppedURLs([url])
                    }
                }
            }
            return true
        }
    }

}

// MARK: - Refined Agent Welcome Canvas (Codex & Antigravity)

private struct AgentWelcomeCanvas: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    var workspace: TargetWorkspace
    @Bindable var chat: ChatState

    private var isCodex: Bool { model.target.agent == .codex }

    private var quickProjects: [ProjectGroup] {
        Array(model.projectFilterResult(for: model.target).groups.prefix(4))
    }

    private var activeProjectDisplay: String {
        if chat.cwd.isEmpty {
            return model.target.isRemote ? "未选择远端目录" : "未选择项目"
        }
        if !model.target.isRemote && chat.cwd == model.defaultLocalProject {
            return "默认工作目录"
        }
        return chat.folderName
    }

    private var statusBadgeText: String {
        if model.target.isRemote {
            return "SSH · \(model.target.host)"
        }
        if isCodex {
            return "Codex · 本机"
        }
        return "Antigravity · \(model.preferences.agyDataSource.label)"
    }

    private var starterItems: [WelcomeStarter] {
        if isCodex {
            return [
                WelcomeStarter(
                    icon: "map",
                    tint: Color(nsColor: .systemBlue),
                    title: "梳理项目结构",
                    subtitle: "快速了解目录划分、核心模块与程序入口",
                    action: {
                        chat.draft = "请先梳理当前项目的目录结构、核心模块划分和关键入口逻辑，给我一份简洁概览。"
                    }
                ),
                WelcomeStarter(
                    icon: "wrench.and.screwdriver",
                    tint: MacTheme.editAmber,
                    title: "排查报错与隐患",
                    subtitle: "定位 Bug、分析报错原因并给出最小修复方案",
                    action: {
                        chat.draft = "请帮我检查当前项目的核心代码，排查潜在 Bug、边界异常或可改进的风险点。"
                    }
                ),
                WelcomeStarter(
                    icon: "person.2.wave.2",
                    tint: Color(nsColor: .systemIndigo),
                    title: "进入多智能体协作",
                    subtitle: "在同一窗口同时 @Codex 与 @Antigravity 接力讨论",
                    action: {
                        model.activeMode = .collab
                    }
                )
            ]
        } else {
            return [
                WelcomeStarter(
                    icon: "square.stack.3d.up",
                    tint: Color(nsColor: .systemIndigo),
                    title: "拆解方案与规划",
                    subtitle: "先做需求分析与架构设计，再分步稳妥推进",
                    action: {
                        chat.draft = "请结合当前项目上下文，帮我拆解接下来的需求并给出一份清晰的实施方案与步骤。"
                    }
                ),
                WelcomeStarter(
                    icon: "checkmark.seal",
                    tint: Color(nsColor: .systemTeal),
                    title: "审查代码与体验",
                    subtitle: "从架构、性能与交互细节检查当前项目",
                    action: {
                        chat.draft = "请帮我审查当前项目的代码结构、交互细节与潜在风险，列出优先级最高的改进建议。"
                    }
                ),
                WelcomeStarter(
                    icon: "person.2.wave.2",
                    tint: Color(nsColor: .systemPurple),
                    title: "进入多智能体协作",
                    subtitle: "在同一窗口邀请已启用的智能体接力讨论",
                    action: {
                        model.activeMode = .collab
                    }
                )
            ]
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            // Hero Emblem + Title Block
            VStack(spacing: 14) {
                AgentHeroEmblem(agent: model.target.agent)

                VStack(spacing: 8) {
                    // Subtle environment status capsule
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.isCurrentTargetOffline ? MacTheme.dangerRed : MacTheme.connectedGreen)
                            .frame(width: 6, height: 6)
                        Text(statusBadgeText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3.5)
                    .background(MacTheme.subtleFill, in: Capsule())
                    .overlay(Capsule().stroke(MacTheme.hairline.opacity(0.75), lineWidth: 0.6))

                    Text(isCodex ? "想让 Codex 处理什么？" : "想让 Antigravity 协助什么？")
                        .font(.system(size: 23, weight: .semibold))
                        .tracking(-0.35)
                        .foregroundStyle(MacTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(model.target.isRemote
                         ? "当前目录：\(activeProjectDisplay) · 可直接浏览远端目录或输入任务"
                         : "当前目录：\(activeProjectDisplay) · 支持拖入任意文件夹或文件快速开始")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MacTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .workspaceEntrance(after: 0.045, lift: 5)

            // Quick Project Switcher & Environment Actions
            WelcomeWrapLayout(spacing: 8, rowSpacing: 8) {
                ForEach(quickProjects) { group in
                    let isSelected = !chat.cwd.isEmpty && group.cwd == chat.cwd
                    Button {
                        guard !chat.hasUnsaved else {
                            model.globalError = "请先保存检查器中的编辑，再切换项目。"
                            return
                        }
                        model.grantRoot(host: model.target.host, cwd: group.cwd)
                        chat.cwd = group.cwd
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: group.isPinned ? "pin.fill" : "folder")
                                .font(.system(size: group.isPinned ? 9.5 : 11, weight: .medium))
                                .foregroundStyle(isSelected ? Color.accentColor : (group.isPinned ? Color.accentColor.opacity(0.85) : MacTheme.textSecondary))
                            Text(group.folderName)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? MacTheme.textPrimary : MacTheme.textSecondary)
                                .lineLimit(1)
                            Text("\(group.items.count)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(MacTheme.textTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10) : MacTheme.controlSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? Color.accentColor.opacity(0.45) : MacTheme.hairline, lineWidth: isSelected ? 1 : 0.75)
                        )
                        .macHover(cornerRadius: 8)
                        .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .help(group.cwd)
                }

                Button {
                    model.chooseLocalProject()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                        Text(model.target.isRemote ? "浏览远端目录…" : "选取其他项目…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacTheme.textPrimary)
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

                if !model.target.isRemote {
                    Button {
                        model.refreshConfiguredHosts()
                        model.showRemoteSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "server.rack")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(model.connections.isEmpty ? MacTheme.textSecondary : MacTheme.connectedGreen)
                            Text(model.connections.isEmpty ? "连接远程 SSH" : "远程 SSH（\(model.connections.count)）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MacTheme.textPrimary)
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
            .frame(maxWidth: 580)
            .workspaceEntrance(after: 0.085, lift: 6)

            UsagePanel()

            // 3 Airy Starter Cards (adapts cleanly to narrow split panes via ViewThatFits)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(starterItems) { item in
                        WelcomeStarterCard(item: item)
                    }
                }
                .frame(maxWidth: 600)

                VStack(spacing: 8) {
                    ForEach(starterItems) { item in
                        WelcomeStarterCard(item: item, compact: true)
                    }
                }
                .frame(maxWidth: 460)
            }
            .workspaceEntrance(after: 0.12, lift: 7)

            // Quiet footer info + shortcut hint
            VStack(spacing: 6) {
                if let info = model.currentRemoteInfo {
                    let projectCount = Set(workspace.threads.map(\.cwd)).count
                    Text(workspace.isLoadingList
                         ? "正在同步远端会话…"
                         : (!workspace.listError.isEmpty
                            ? "远端会话暂不可用"
                            : "\(projectCount) 个远端项目 · \(workspace.threads.count) 条会话 · 主目录 \(info.home)"))
                        .font(.system(size: 11))
                        .foregroundStyle(MacTheme.textTertiary)
                }

                HStack(spacing: 10) {
                    shortcutHint(key: "⌘K", label: "命令面板")
                    Text("·").foregroundStyle(MacTheme.textTertiary.opacity(0.6))
                    shortcutHint(key: "⌘O", label: "打开项目")
                    Text("·").foregroundStyle(MacTheme.textTertiary.opacity(0.6))
                    SettingsLink {
                        shortcutHint(key: "⌘,", label: "设置")
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                }
                .font(.system(size: 11))
                .foregroundStyle(MacTheme.textTertiary)
            }
            .padding(.top, 2)
            .workspaceEntrance(after: 0.14, lift: 5)
        }
        .padding(.vertical, 12)
        .focusEffectDisabled()
    }

    private func shortcutHint(key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(MacTheme.subtleFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
        }
    }
}

private struct AgentHeroEmblem: View {
    @Environment(\.colorScheme) private var colorScheme
    let agent: AgentKind

    var body: some View {
        ZStack {
            // Subtle atmospheric halo
            Circle()
                .fill(
                    RadialGradient(
                        colors: agent == .codex
                            ? [Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), .clear]
                            : [Color(red: 0.36, green: 0.38, blue: 0.96).opacity(colorScheme == .dark ? 0.28 : 0.16), .clear],
                        center: .center,
                        startRadius: 6,
                        endRadius: 44
                    )
                )
                .frame(width: 88, height: 88)

            if agent == .codex {
                // Codex: Architectural dark graphite squircle + crisp terminal prompt glyph
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color(red: 0.22, green: 0.24, blue: 0.29), Color(red: 0.12, green: 0.13, blue: 0.17)]
                                : [Color(red: 0.19, green: 0.21, blue: 0.26), Color(red: 0.09, green: 0.10, blue: 0.14)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 54, height: 54)
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.26), .white.opacity(0.05)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                    )
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.16), radius: 12, y: 5)

                HStack(spacing: 3.5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Color(red: 0.95, green: 0.97, blue: 1.0))
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color(red: 0.44, green: 0.86, blue: 0.98))
                        .frame(width: 9, height: 2.6)
                        .offset(y: 5.5)
                }
            } else {
                // Antigravity: Deep midnight-indigo squircle + custom orbital star harmonizing with OrbitDesk
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.11, green: 0.10, blue: 0.34),
                                Color(red: 0.21, green: 0.17, blue: 0.56),
                                Color(red: 0.11, green: 0.09, blue: 0.30)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 54, height: 54)
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [Color(red: 0.56, green: 0.86, blue: 1.0).opacity(0.45), .white.opacity(0.08)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                    )
                    .shadow(color: Color(red: 0.18, green: 0.16, blue: 0.56).opacity(colorScheme == .dark ? 0.45 : 0.24), radius: 14, y: 6)

                ZStack {
                    Ellipse()
                        .stroke(
                            LinearGradient(
                                colors: [Color(red: 0.26, green: 0.90, blue: 1.0), Color(red: 0.55, green: 0.72, blue: 1.0).opacity(0.35)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            lineWidth: 1.5
                        )
                        .frame(width: 34, height: 13)
                        .rotationEffect(.degrees(-28))

                    FourPointStarShape()
                        .fill(
                            LinearGradient(
                                colors: [.white, Color(red: 0.82, green: 0.89, blue: 1.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 19, height: 19)

                    Circle()
                        .fill(Color(red: 1.0, green: 0.76, blue: 0.28))
                        .frame(width: 4.5, height: 4.5)
                        .offset(x: 13, y: -7.5)
                }
            }
        }
        .frame(width: 64, height: 64)
    }
}

private struct FourPointStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width / 2
        let ry = rect.height / 2
        let inner: CGFloat = 0.24

        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + rx * inner, y: cy - ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + rx * inner, y: cy + ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - rx * inner, y: cy + ry * inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - rx * inner, y: cy - ry * inner))
        path.closeSubpath()
        return path
    }
}

private struct WelcomeStarter: Identifiable {
    let id = UUID()
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void
}

private struct WelcomeStarterCard: View {
    let item: WelcomeStarter
    var compact: Bool = false
    @State private var hovered = false

    var body: some View {
        Button(action: item.action) {
            Group {
                if compact {
                    HStack(spacing: 10) {
                        iconBadge
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MacTheme.textPrimary)
                            Text(item.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(MacTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(MacTheme.textTertiary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            iconBadge
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(hovered ? MacTheme.textSecondary : MacTheme.textTertiary.opacity(0.6))
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MacTheme.textPrimary)
                                .lineLimit(1)
                            Text(item.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(MacTheme.textSecondary)
                                .lineSpacing(2)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(hovered ? MacTheme.hoverFill : MacTheme.controlSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(hovered ? item.tint.opacity(0.35) : MacTheme.hairline, lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(hovered ? 0.06 : 0.02), radius: hovered ? 8 : 3, y: hovered ? 3 : 1)
            .animation(.easeOut(duration: 0.14), value: hovered)
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    private var iconBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(item.tint.opacity(0.12))
                .frame(width: 26, height: 26)
            Image(systemName: item.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(item.tint)
        }
    }
}

/// Centered wrapping layout for sleek project chips on macOS 14+.
private struct WelcomeWrapLayout: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { acc, row in
            acc + row.height
        } + CGFloat(max(rows.count - 1, 0)) * rowSpacing
        let maxRowWidth = rows.map(\.width).max() ?? 0
        return CGSize(width: min(maxWidth, maxRowWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX + max(0, (bounds.width - row.width) / 2)
            for (index, size) in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + rowSpacing
        }
    }

    private struct Row {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (idx, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.items.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.items.append((idx, size))
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}
