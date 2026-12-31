import AppKit
import OrbitDeskCore
import SwiftUI
import UniformTypeIdentifiers

/// Sidebar list rendered when `activeMode == .collab`.
struct CollabSidebarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Button { model.showRoomHome = true } label: {
                    Label("协作首页", systemImage: "chart.bar").frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }.buttonStyle(.plain)
                Button {
                    _ = model.createCollabRoom()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.bubble")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                            .frame(width: 16)
                        Text("新建协作室")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MacTheme.textPrimary)
                        Spacer()
                        Text("⇧⌘G")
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

                Button {
                    openSettings()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                            .frame(width: 16)
                        Text("智能体接口管理…")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MacTheme.textPrimary)
                        Spacer()
                        Text("\(model.enabledAgentProfiles.count)")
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
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.45)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text("协作室 · \(model.collabRooms.count)")
                        .font(MacTheme.sidebarGroupFont)
                        .foregroundStyle(MacTheme.textTertiary)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 2)

                    ForEach(model.collabRooms) { room in
                        CollabRoomRow(
                            room: room,
                            participants: model.roomParticipants(for: room),
                            isSelected: !model.showRoomHome && model.selectedCollabRoom?.id == room.id,
                            isBusy: model.isCollabRoomBusy(room.id),
                            onSelect: {
                                model.showRoomHome = false
                                model.selectedCollabRoomId = room.id
                            }
                        )
                        .contextMenu {
                            Button("重命名协作室…") { model.renameCollabRoom(room.id) }
                            Button("更换项目目录…") { model.chooseCollabProject(for: room.id) }
                            Divider()
                            Button("删除协作室", role: .destructive) {
                                model.deleteCollabRoom(room.id)
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }
}

private struct CollabRoomRow: View {
    let room: CollabRoom
    let participants: [AgentProfile]
    let isSelected: Bool
    let isBusy: Bool
    let onSelect: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 12, height: 12)
                    } else {
                        Image(systemName: "person.2.wave.2")
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? Color.accentColor : MacTheme.textTertiary)
                    }

                    Text(room.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? MacTheme.textPrimary : MacTheme.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    // Overlapping colored dots for participating agents
                    HStack(spacing: -3) {
                        ForEach(participants.prefix(4)) { p in
                            Circle()
                                .fill(MacTheme.accentColor(hex: p.accentColorHex))
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(MacTheme.windowBackground, lineWidth: 1))
                        }
                    }
                }

                if room.isRemote {
                    Text("SSH · \(room.host)")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(MacTheme.connectedGreen)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(MacTheme.connectedGreen.opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? MacTheme.selectedFill : (hovered ? MacTheme.hoverFill : .clear))
            )
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .padding(.horizontal, 8)
        .help(room.cwd.isEmpty ? room.title : "\(room.title)\n\(room.cwd)")
    }
}

/// Main unified group-chat timeline & @mention handoff workspace.
struct CollaborationRoomView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    let room: CollabRoom

    @State private var editorHeight: CGFloat = 54
    @State private var isFocused: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var activeTurnId: UUID?
    @State private var outlineRoomID: UUID?
    @State private var preparedTurns: [ConversationTurnPreview] = []
    @State private var highlightedTurnId: UUID?

    private var participants: [AgentProfile] {
        model.roomParticipants(for: room)
    }

    private var pendingAttachments: [PromptAttachment] {
        model.collabPendingAttachments[room.id] ?? []
    }

    private var runningSet: Set<String> {
        model.collabRunningAgents[room.id] ?? []
    }

    private var isBusy: Bool {
        !runningSet.isEmpty
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { model.collabDrafts[room.id] ?? "" },
            set: { model.collabDrafts[room.id] = $0 }
        )
    }

    private var canSend: Bool {
        let hasText = !(model.collabDrafts[room.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !isBusy && (hasText || !pendingAttachments.isEmpty)
    }

    private var activeMentionSuggestions: [AgentProfile] {
        let text = model.collabDrafts[room.id] ?? ""
        guard let atIdx = text.lastIndex(of: "@") else { return [] }
        // Only trigger autocomplete when @ is at start or preceded by whitespace and has no whitespace after it
        if atIdx > text.startIndex {
            let prev = text[text.index(before: atIdx)]
            if !prev.isWhitespace { return [] }
        }
        let query = String(text[text.index(after: atIdx)...])
        if query.contains(where: \.isWhitespace) { return [] }
        let lower = query.lowercased()
        if lower.isEmpty { return participants }
        return participants.filter {
            $0.mentionHandle.lowercased().contains(lower) || $0.name.lowercased().contains(lower)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            participantStrip
            Divider().opacity(0.5)

            if room.isRemote && model.connections[room.host] == nil {
                let isConnecting = model.connectingSSHHosts.contains(room.host)
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在自动连接远端 SSH 主机「\(room.host)」…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textSecondary)
                        Spacer()
                    } else {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.editAmber)
                        Text("远端 SSH 主机「\(room.host)」当前未连接；发消息时将自动重连，也可直接点按重连。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.textSecondary)
                        Spacer()
                        Button("立即重连") {
                            Task {
                                do {
                                    _ = try await model.ensureRemoteConnected(host: room.host, persistHost: true)
                                } catch {
                                    model.globalError = "\(room.host) · \(error.localizedDescription)"
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        Button("管理 SSH…") {
                            model.refreshConfiguredHosts()
                            model.showRemoteSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(isConnecting ? MacTheme.subtleFill : MacTheme.editAmber.opacity(0.08))
                Divider().opacity(0.45)
            }

            let collabTurns = outlineRoomID == room.id ? preparedTurns : []
            let hasRail = room.messages.lazy.filter { $0.senderType == .user }.prefix(2).count == 2

            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ZStack(alignment: .topLeading) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                if room.messages.isEmpty {
                                    UsagePanel(rooms: true).frame(maxWidth: .infinity)
                                    emptyState
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, 56)
                                } else {
                                    ForEach(room.messages) { msg in
                                        CollabMessageRow(
                                            message: msg,
                                            room: room,
                                            participants: participants,
                                            isRoomBusy: isBusy,
                                            isHighlighted: highlightedTurnId == msg.id,
                                            onOpenFile: { path in model.openFileInInspector(path) },
                                            onHandoff: { target in
                                                model.handoffCollabMessage(msg, to: target, in: room.id)
                                            },
                                            onReusePrompt: { text in
                                                model.collabDrafts[room.id] = text
                                            }
                                        )
                                        .id("turn-\(msg.id.uuidString)")
                                    }
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id("collab-bottom")
                            }
                            .frame(maxWidth: 780, alignment: .leading)
                            .padding(.leading, hasRail ? 38 : 28)
                            .padding(.trailing, 26)
                            .padding(.top, 16)
                            .padding(.bottom, 16)
                            .frame(maxWidth: .infinity)
                        }
                        .onChange(of: room.messages.count) { _, _ in
                            activeTurnId = room.messages.last(where: { $0.senderType == .user })?.id
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo("collab-bottom", anchor: .bottom)
                            }
                        }
                        .onChange(of: room.messages.last?.text.count) { _, _ in
                            proxy.scrollTo("collab-bottom", anchor: .bottom)
                        }
                        .onChange(of: room.id) { _, _ in
                            activeTurnId = room.messages.last(where: { $0.senderType == .user })?.id
                            highlightedTurnId = nil
                            proxy.scrollTo("collab-bottom", anchor: .bottom)
                        }

                        if hasRail && collabTurns.count >= 2 {
                            TurnTimelineRailView(
                                turns: collabTurns,
                                activeTurnId: activeTurnId,
                                viewportSize: geo.size,
                                onSelectTurn: { turn in
                                    activeTurnId = turn.id
                                    highlightedTurnId = turn.id
                                    withAnimation(.easeInOut(duration: 0.24)) {
                                        proxy.scrollTo(turn.anchorId, anchor: .top)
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

            composerPanel
                .task(id: OutlineInput(roomID: room.id, messages: room.messages)) {
                    // Keep parsing and formatting off the first frame. Coalesce streaming edits.
                    let input = room.messages
                    if isBusy && outlineRoomID == room.id {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    }
                    let turns = await Task.detached(priority: .utility) {
                        ConversationOutlineBuilder.turns(from: input)
                    }.value
                    guard !Task.isCancelled else { return }
                    preparedTurns = turns
                    outlineRoomID = room.id
                }
                .frame(maxWidth: 820)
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
                            Image(systemName: "paperclip.circle")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(Color.accentColor)
                            Text("松开以作为协作室附件发送（图片、PDF、PPTX、Word、Excel 与代码；不写入远端）")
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
                        model.attachFilesToCollabRoom([url], roomId: room.id)
                    }
                }
            }
            return true
        }
    }

    // MARK: - Top Participant & Dispatch Strip

    private var participantStrip: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(participants) { p in
                        let active = runningSet.contains(p.id)
                        let accent = MacTheme.accentColor(hex: p.accentColorHex)
                        Button {
                            insertMention(p.mentionHandle)
                        } label: {
                            HStack(spacing: 5) {
                                if active {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 10, height: 10)
                                } else {
                                    Circle()
                                        .fill(accent)
                                        .frame(width: 7, height: 7)
                                }
                                Text("@\(p.mentionHandle)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(MacTheme.textPrimary)
                                Text(p.protocolKind.shortBadge)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(accent.opacity(0.12), in: Capsule())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(MacTheme.subtleFill, in: Capsule())
                            .overlay(Capsule().stroke(active ? accent.opacity(0.55) : MacTheme.hairline, lineWidth: 0.75))
                            .pointingHandCursor()
                        }
                        .buttonStyle(.plain)
                        .help("点按在输入框插入 @\(p.mentionHandle)\(p.roleHint.isEmpty ? "" : "\n角色：\(p.roleHint)")")
                    }

                    Menu {
                        Text("管理协作室成员")
                        Divider()
                        ForEach(model.profiles(host: room.host)) { p in
                            let included = room.participantIds.contains(p.id)
                            Button {
                                model.toggleCollabParticipant(p.id, in: room.id)
                            } label: {
                                if included {
                                    Label("\(p.name) (@\(p.mentionHandle))", systemImage: "checkmark")
                                } else {
                                    Text("\(p.name) (@\(p.mentionHandle)) · \(p.protocolKind.shortBadge)")
                                }
                            }
                            .disabled(included && room.participantIds.count <= 1)
                        }
                        Divider()
                        Button("在设置中接入新智能体接口…") {
                            openSettings()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("成员")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(MacTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MacTheme.subtleFill, in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            Spacer(minLength: 8)

            Picker("多智能体发言方式", selection: Binding(
                get: { room.dispatchMode },
                set: { mode in model.updateCollabRoom(room.id) { $0.dispatchMode = mode } }
            )) {
                ForEach(CollabDispatchMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 146)
            .help("顺序接力：前一位回复完自动交给下一位；并行发言：多位同时独立回复")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(MacTheme.windowBackground.opacity(0.65))
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                Image(systemName: "person.2.wave.2")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text("多智能体同窗口协作")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(MacTheme.textPrimary)
                Text("用 @点名 让指定智能体发言，或同时点名多位按顺序接力 / 并行对比；共享上下文与右侧项目文件检查器。")
                    .font(.system(size: 13))
                    .foregroundStyle(MacTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            VStack(spacing: 8) {
                quickStarterButton(
                    icon: "arrow.triangle.2.circlepath",
                    title: "架构分析 → 工程核验（接力）",
                    prompt: "@Antigravity 先分析当前项目的核心架构与潜在瓶颈，@Codex 接着补充代码级定位与重构建议"
                )
                quickStarterButton(
                    icon: "square.split.2x1",
                    title: "同一问题让所有成员独立作答",
                    prompt: "@All 请各自评估当前项目最值得优先优化的 3 个点，给出理由"
                )
            }
            .padding(.top, 4)
        }
    }

    private func quickStarterButton(icon: String, title: String, prompt: String) -> some View {
        Button {
            model.collabDrafts[room.id] = prompt
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                    Text(prompt)
                        .font(.system(size: 11.5))
                        .foregroundStyle(MacTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.left")
                    .font(.system(size: 10))
                    .foregroundStyle(MacTheme.textTertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: 520)
            .background(MacTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(MacTheme.hairline, lineWidth: 0.75))
            .macHover(cornerRadius: 10)
            .pointingHandCursor()
        }
        .buttonStyle(.plain)
    }

    // MARK: - Composer with @Mention Quick Pills & Autocomplete

    private var composerPanel: some View {
        VStack(spacing: 6) {
            // Live @ autocomplete bar when typing @...
            if !activeMentionSuggestions.isEmpty {
                HStack(spacing: 6) {
                    Text("点名：")
                        .font(.system(size: 11))
                        .foregroundStyle(MacTheme.textTertiary)
                    ForEach(activeMentionSuggestions) { p in
                        let accent = MacTheme.accentColor(hex: p.accentColorHex)
                        Button {
                            completeMention(with: p.mentionHandle)
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(accent).frame(width: 6, height: 6)
                                Text("@\(p.mentionHandle)")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.12), in: Capsule())
                            .pointingHandCursor()
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        completeMention(with: "All")
                    } label: {
                        Text("@All（并行）")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(MacTheme.subtleFill, in: Capsule())
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(MacTheme.hairline, lineWidth: 0.6))
            }

            VStack(spacing: 8) {
                if !pendingAttachments.isEmpty {
                    PendingAttachmentsStrip(
                        attachments: pendingAttachments,
                        onRemove: { id in model.removeAttachmentFromCollabRoom(id, roomId: room.id) }
                    )
                }

                MacGrowingTextView(
                    text: draftBinding,
                    calculatedHeight: $editorHeight,
                    isFocused: $isFocused,
                    placeholder: "输入消息，用 @Codex / @Antigravity / @All 点名协作（支持拖入文件或 ⌘V 粘贴截图）",
                    isDisabled: isBusy,
                    onSubmit: {
                        model.sendCollabMessage(in: room.id)
                    },
                    onDropFileURLs: { urls in
                        model.attachFilesToCollabRoom(urls, roomId: room.id)
                    },
                    onPasteImage: { image in
                        model.attachImageToCollabRoom(image, roomId: room.id)
                    }
                )
                .id(room.id)
                .frame(height: min(max(editorHeight, 52), 200))

                HStack(spacing: 8) {
                    // Add inline attachment button (zero remote disk writes)
                    Button {
                        model.chooseAttachmentsForCollabRoom(room.id)
                    } label: {
                        Image(systemName: "paperclip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacTheme.textSecondary)
                            .frame(width: 24, height: 24)
                            .background(MacTheme.subtleFill, in: Circle())
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("添加附件（图片、PDF、PPTX、Word、Excel、代码或文本；直接内联发给本轮智能体，不写入远端）")

                    // Quick-insert @ pills
                    Button {
                        insertMention("All")
                    } label: {
                        Text("@All")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(Color.accentColor.opacity(0.10), in: Capsule())
                            .pointingHandCursor()
                    }
                    .buttonStyle(.plain)
                    .help("点名协作室所有成员同时发言")

                    // Project folder & SSH host selector
                    Menu {
                        if room.isRemote, model.connections[room.host] != nil {
                            Button("浏览远端目录（\(room.host)）…") {
                                model.collabRemoteFolderHost = room.host
                            }
                            Divider()
                        }

                        Button("选取本机项目目录…") {
                            model.chooseCollabProject(for: room.id)
                        }

                        if !model.connections.isEmpty {
                            Divider()
                            Text("选取已连接 SSH 主机的远端目录")
                            ForEach(Array(model.connections.values).sorted(by: { $0.host < $1.host })) { info in
                                Button("SSH · \(info.host)（浏览远端目录…）") {
                                    model.collabRemoteFolderHost = info.host
                                }
                            }
                        }

                        Divider()
                        Button(model.connections.isEmpty ? "连接远程 SSH 主机…" : "管理远程 SSH 连接…") {
                            model.refreshConfiguredHosts()
                            model.showRemoteSheet = true
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: room.isRemote ? "server.rack" : "folder")
                                .font(.system(size: 11))
                            Text(room.isRemote ? "\(room.host): \(room.folderName)" : room.folderName)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(MacTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(MacTheme.subtleFill, in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(room.cwd)

                    Spacer(minLength: 8)

                    // 4-Tier Permission Popover (single @ uses chosen mode; multi-agent auto-downgrades to readOnly)
                    PermissionPopoverButton(
                        selection: Binding(
                            get: { room.permissionMode },
                            set: { mode in model.updateCollabRoom(room.id) { $0.permissionMode = mode } }
                        ),
                        headerTitle: "协作室权限（多人并发自动只读）",
                        disabled: isBusy
                    )

                    // Send / Stop Button
                    Button {
                        if isBusy {
                            model.stopCollabRoom(room.id)
                        } else {
                            model.sendCollabMessage(in: room.id)
                        }
                    } label: {
                        Image(systemName: isBusy ? "stop.fill" : "arrow.up")
                            .font(.system(size: isBusy ? 11 : 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(
                                Circle()
                                    .fill(isBusy ? MacTheme.dangerRed : (canSend ? Color.accentColor : MacTheme.textTertiary.opacity(0.45)))
                            )
                            .pointingHandCursor(isBusy || canSend)
                    }
                    .buttonStyle(.plain)
                    .disabled(!isBusy && !canSend)
                    .help(isBusy ? "停止全部进行中的智能体" : "发送协作消息 (Return)")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MacTheme.controlSurface))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isFocused ? Color.accentColor.opacity(0.55) : MacTheme.hairline, lineWidth: isFocused ? 1.2 : 0.8)
            )
            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)

            Text("不写 @ 时默认按「\(room.dispatchMode.label)」发给本室全部成员 · 多人同时发言自动锁定只读防文件冲突")
                .font(.system(size: 10.5))
                .foregroundStyle(MacTheme.textTertiary)
        }
    }

    private func insertMention(_ handle: String) {
        let current = model.collabDrafts[room.id] ?? ""
        let spacer = (current.isEmpty || current.hasSuffix(" ") || current.hasSuffix("\n")) ? "" : " "
        model.collabDrafts[room.id] = current + spacer + "@\(handle) "
    }

    private func completeMention(with handle: String) {
        let current = model.collabDrafts[room.id] ?? ""
        guard let atIdx = current.lastIndex(of: "@") else {
            insertMention(handle)
            return
        }
        let prefix = String(current[..<atIdx])
        model.collabDrafts[room.id] = prefix + "@\(handle) "
    }
}

// MARK: - Group Timeline Message Cards

private struct CollabMessageRow: View {
    let message: CollabMessage
    let room: CollabRoom
    let participants: [AgentProfile]
    let isRoomBusy: Bool
    var isHighlighted: Bool = false
    let onOpenFile: (String) -> Void
    let onHandoff: (AgentProfile) -> Void
    var onReusePrompt: ((String) -> Void)? = nil

    @State private var copied = false
    @State private var hovered = false

    private var peerTargets: [AgentProfile] {
        participants.filter { $0.id != message.agentProfileId }
    }

    private func segment(_ index: Int) -> String? {
        guard message.toolOffsets.count == message.tools.count else {
            return index == message.tools.count && !message.text.isEmpty ? message.text : nil
        }
        let bytes = message.text.utf8
        let start = index == 0 ? 0 : message.toolOffsets[index - 1]
        let end = index == message.tools.count ? bytes.count : message.toolOffsets[index]
        guard start >= 0, start < end, end <= bytes.count else { return nil }
        return String(decoding: bytes.dropFirst(start).prefix(end - start), as: UTF8.self)
    }

    var body: some View {
        switch message.senderType {
        case .user:
            HStack {
                Spacer(minLength: 68)
                VStack(alignment: .trailing, spacing: 5) {
                    if !message.mentionedProfileIds.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.mentionedProfileIds, id: \.self) { pid in
                                if let p = participants.first(where: { $0.id == pid }) {
                                    let accent = MacTheme.accentColor(hex: p.accentColorHex)
                                    Text("@\(p.mentionHandle)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(accent.opacity(0.12), in: Capsule())
                                }
                            }
                        }
                    }

                    if !message.attachments.isEmpty {
                        SentAttachmentPills(attachments: message.attachments)
                    }

                    if !message.text.isEmpty {
                        SelectableBubbleText(text: message.text)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.accentColor.opacity(isHighlighted ? 0.22 : 0.11)))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Color.accentColor.opacity(isHighlighted ? 0.65 : 0), lineWidth: isHighlighted ? 1.4 : 0.75))
                            .animation(.easeOut(duration: 0.25), value: isHighlighted)

                        HStack(spacing: 10) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(message.text, forType: .string)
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
                                    onReusePrompt(message.text)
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
            .padding(.top, 4)

        case .system:
            HStack(spacing: 7) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(MacTheme.editAmber)
                Text(message.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacTheme.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(MacTheme.editAmber.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(MacTheme.editAmber.opacity(0.22), lineWidth: 0.6))

        case .agent:
            let accent = MacTheme.accentColor(hex: message.accentColorHex)
            VStack(alignment: .leading, spacing: 8) {
                // Agent identity header
                HStack(spacing: 7) {
                    Circle()
                        .fill(accent)
                        .frame(width: 8, height: 8)
                    Text(message.senderName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(MacTheme.textPrimary)
                    if let pid = message.agentProfileId,
                       let profile = participants.first(where: { $0.id == pid }) {
                        Text("@\(profile.mentionHandle)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(accent)
                    }
                    if message.isStreaming {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini).scaleEffect(0.75)
                            Text(message.status)
                                .font(.system(size: 11))
                                .foregroundStyle(accent)
                        }
                    }
                    Spacer()
                    Text(MacTheme.relativeDate(message.createdAt.timeIntervalSince1970 * 1000))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MacTheme.textTertiary)
                }

                let project = room.host.isEmpty ? room.cwd : nil
                ForEach(message.tools.indices, id: \.self) { index in
                    if let text = segment(index) {
                        RichMarkdownView(markdown: text, transcriptProject: project, onOpenFile: onOpenFile)
                    }
                    ToolActivityView(activity: message.activities.indices.contains(index) ? message.activities[index] :
                                        ToolActivity(title: message.tools[index]),
                                     project: project, onOpen: onOpenFile, live: message.isStreaming,
                                     preview: index == message.tools.indices.last)
                }

                if !message.files.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(message.files, id: \.self) { file in
                            FileChangeChip(path: file, onOpen: { onOpenFile(file) })
                        }
                    }
                }

                if let text = segment(message.tools.count) {
                    RichMarkdownView(markdown: text, transcriptProject: project, onOpenFile: onOpenFile)
                }

                if let err = message.error, !err.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(MacTheme.dangerRed)
                            .padding(.top, 1)
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(MacTheme.dangerRed)
                            .textSelection(.enabled)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MacTheme.dangerRed.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                // Footer: copy + one-click handoff to peer agents
                if let usage = message.usage { ReplyUsageLine(usage: usage) }
                if !message.isStreaming && !message.text.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        } label: {
                            Label(copied ? "已拷贝" : "拷贝", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundStyle(copied ? MacTheme.connectedGreen : MacTheme.textTertiary)
                                .pointingHandCursor()
                        }
                        .buttonStyle(.plain)

                        ForEach(peerTargets) { peer in
                            let peerColor = MacTheme.accentColor(hex: peer.accentColorHex)
                            Button {
                                onHandoff(peer)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.turn.down.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("交给 @\(peer.mentionHandle) 接力")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .foregroundStyle(peerColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(peerColor.opacity(0.10), in: Capsule())
                                .pointingHandCursor(!isRoomBusy)
                            }
                            .buttonStyle(.plain)
                            .disabled(isRoomBusy)
                        }
                    }
                    .opacity(hovered || copied ? 1 : 0.72)
                    .padding(.top, 2)
                }
            }
            .padding(13)
            .background(MacTheme.controlSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(accent.opacity(message.isStreaming ? 0.45 : 0.20), lineWidth: message.isStreaming ? 1.1 : 0.75)
            )
            .onHover { hovered = $0 }
        }
    }
}

private struct OutlineInput: Equatable {
    let roomID: UUID
    let messages: [CollabMessage]
}
