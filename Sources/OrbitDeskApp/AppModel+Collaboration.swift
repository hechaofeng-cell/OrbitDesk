import AppKit
import OrbitDeskCore
import Foundation

extension AppModel {
    // MARK: - Agent Profile & Plugin Management

    var enabledAgentProfiles: [AgentProfile] {
        profiles(host: "")
    }

    func agentProfile(for id: String) -> AgentProfile? {
        agentProfiles.first { $0.id == id }
    }

    func reloadAgentProfiles() {
        agentProfiles = pluginStore.allProfiles()
        sidebarFilter = nil
        reconcileDesktop()
    }

    func saveAgentProfile(_ profile: AgentProfile) {
        do {
            try pluginStore.upsert(profile)
            reloadAgentProfiles()
            statusBanner = "已保存智能体「\(profile.name)」"
        } catch {
            globalError = "保存智能体失败：\(error.localizedDescription)"
        }
    }

    func deleteAgentProfile(_ id: String) {
        do {
            try pluginStore.delete(id: id)
            reloadAgentProfiles()
            // Never assign old room transcripts to an unrelated provider.
            var changed = false
            for idx in collabRooms.indices {
                if collabRooms[idx].participantIds.contains(id) {
                    collabRooms[idx].participantIds.removeAll { $0 == id }
                    changed = true
                }
            }
            if changed {
                persistCollabRooms()
            }
        } catch {
            globalError = "删除智能体失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Collaboration Room Lifecycle

    var selectedCollabRoom: CollabRoom? {
        guard let id = selectedCollabRoomId else { return collabRooms.first }
        return collabRooms.first { $0.id == id } ?? collabRooms.first
    }

    func collabInspectorChat(for room: CollabRoom) -> ChatState {
        if let existing = collabInspectorStates[room.id] {
            if existing.cwd != room.cwd && !existing.hasUnsaved {
                existing.cwd = room.cwd
            }
            return existing
        }
        let chat = ChatState(id: "collab-\(room.id.uuidString)", cwd: room.cwd, title: room.title)
        collabInspectorStates[room.id] = chat
        return chat
    }

    func loadCollaborationRooms() {
        let loaded = collabStore.loadAll()
        collabRoomsLoaded = true
        if loaded.isEmpty {
            let initial = CollabRoom(
                title: "默认协作室",
                host: "",
                cwd: defaultLocalProject,
                participantIds: defaultParticipants(host: "")
            )
            collabRooms = [initial]
            selectedCollabRoomId = initial.id
            grantRoot(host: "", cwd: defaultLocalProject)
            persistCollabRooms()
        } else {
            collabRooms = loaded.sorted { $0.updatedAt > $1.updatedAt }
            selectedCollabRoomId = collabRooms.first?.id
            for r in collabRooms where !r.cwd.isEmpty {
                grantRoot(host: r.host, cwd: r.cwd)
            }
        }
    }

    func persistCollabRooms() {
        guard collabRoomsLoaded else { return }
        collabStore.saveAsync(collabRooms)
    }

    @discardableResult
    func createCollabRoom(
        title: String? = nil,
        cwd: String? = nil,
        host: String = "",
        participantIds: [String]? = nil
    ) -> CollabRoom {
        let resolvedCwd = cwd ?? (currentWorkspace.currentChat.cwd.isEmpty ? defaultLocalProject : currentWorkspace.currentChat.cwd)
        let folderLabel = resolvedCwd.isEmpty ? "新建协作室" : ((resolvedCwd as NSString).lastPathComponent + " 协作")
        let room = CollabRoom(
            title: title ?? folderLabel,
            host: host,
            cwd: resolvedCwd,
            participantIds: participantIds ?? defaultParticipants(host: host)
        )
        if !resolvedCwd.isEmpty {
            grantRoot(host: host, cwd: resolvedCwd)
        }
        showRoomHome = false
        collabRooms.insert(room, at: 0)
        selectedCollabRoomId = room.id
        activeMode = .collab
        persistCollabRooms()
        return room
    }

    func deleteCollabRoom(_ id: UUID) {
        guard collabInspectorStates[id]?.hasUnsaved != true else {
            globalError = "请先保存或关闭协作室中的文档。"
            return
        }
        stopCollabRoom(id)
        collabRooms.removeAll { $0.id == id }
        collabInspectorStates.removeValue(forKey: id)
        collabDrafts.removeValue(forKey: id)
        if selectedCollabRoomId == id {
            selectedCollabRoomId = collabRooms.first?.id
        }
        if collabRooms.isEmpty {
            _ = createCollabRoom(title: "默认协作室", cwd: defaultLocalProject)
        } else {
            persistCollabRooms()
        }
    }

    func renameCollabRoom(_ id: UUID) {
        guard let idx = collabRooms.firstIndex(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "重命名协作室"
        alert.informativeText = "输入新的协作室名称："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = collabRooms[idx].title
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let next = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return }
        collabRooms[idx].title = next
        collabRooms[idx].updatedAt = Date()
        persistCollabRooms()
    }

    func chooseCollabProject(for roomId: UUID) {
        guard let idx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        guard collabInspectorStates[roomId]?.hasUnsaved != true else {
            globalError = "请先保存检查器中的编辑，再切换项目。"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "为协作室选取本机项目目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            let changed = collabRooms[idx].host != "" || collabRooms[idx].cwd != path
            grantRoot(host: "", cwd: path)
            collabRooms[idx].host = ""
            collabRooms[idx].cwd = path
            if changed {
                collabRooms[idx].agentSessionIds = [:]
                collabRooms[idx].agentSessionDataDirs = [:]
                collabRooms[idx].lastSeenMessageIndex = [:]
            }
            if collabRooms[idx].title == "默认协作室" || collabRooms[idx].title == "多智能体协作室" {
                collabRooms[idx].title = (path as NSString).lastPathComponent + " 协作"
            }
            collabRooms[idx].updatedAt = Date()
            if let inspector = collabInspectorStates[roomId] {
                inspector.cwd = path
                inspector.openTabs = []
                inspector.activeTab = nil
                inspector.dirtyTabs = []
            }
            persistCollabRooms()
        }
    }

    func setCollabHost(_ host: String, cwd: String, for roomId: UUID) {
        guard let idx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        guard collabInspectorStates[roomId]?.hasUnsaved != true else {
            globalError = "请先保存检查器中的编辑，再切换项目。"
            return
        }
        let hostChanged = collabRooms[idx].host != host
        let cwdChanged = collabRooms[idx].cwd != cwd
        collabRooms[idx].host = host
        collabRooms[idx].cwd = cwd
        if hostChanged || cwdChanged {
            // Reset per-agent session IDs when switching machine/project so threads never cross-bind
            collabRooms[idx].agentSessionIds = [:]
            collabRooms[idx].agentSessionDataDirs = [:]
            collabRooms[idx].lastSeenMessageIndex = [:]
            if let inspector = collabInspectorStates[roomId] {
                inspector.cwd = cwd
                inspector.openTabs = []
                inspector.activeTab = nil
                inspector.dirtyTabs = []
            }
        }
        if !cwd.isEmpty {
            grantRoot(host: host, cwd: cwd)
            if collabRooms[idx].title == "默认协作室" || collabRooms[idx].title == "多智能体协作室" {
                collabRooms[idx].title = (cwd as NSString).lastPathComponent + " 协作"
            }
        }
        collabRooms[idx].updatedAt = Date()
        persistCollabRooms()
    }

    func toggleCollabParticipant(_ profileId: String, in roomId: UUID) {
        guard let idx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        if collabRooms[idx].participantIds.contains(profileId) {
            guard collabRooms[idx].participantIds.count > 1 else { return }
            collabRooms[idx].participantIds.removeAll { $0 == profileId }
        } else {
            collabRooms[idx].participantIds.append(profileId)
        }
        collabRooms[idx].updatedAt = Date()
        persistCollabRooms()
    }

    func updateCollabRoom(_ roomId: UUID, _ mutate: (inout CollabRoom) -> Void) {
        guard let idx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        mutate(&collabRooms[idx])
        collabRooms[idx].updatedAt = Date()
        persistCollabRooms()
    }

    func defaultParticipants(host: String) -> [String] {
        let profiles = profiles(host: host)
        let native = profiles.filter(\.isBuiltIn).map(\.id).reversed()
        return native.isEmpty ? Array(profiles.prefix(1)).map(\.id) : Array(native)
    }

    func roomParticipants(for room: CollabRoom) -> [AgentProfile] {
        room.participantIds.compactMap { id in
            profiles(host: room.host).first(where: { $0.id == id })
        }
    }

    func isCollabRoomBusy(_ roomId: UUID) -> Bool {
        roomRuns[roomId] != nil || !(collabRunningAgents[roomId]?.isEmpty ?? true)
    }

    func stopCollabRoom(_ roomId: UUID) {
        roomRuns[roomId] = nil
        collabRunningTasks[roomId]?.cancel()
        collabRunningTasks.removeValue(forKey: roomId)
        collabRunningAgents.removeValue(forKey: roomId)
        if let idx = collabRooms.firstIndex(where: { $0.id == roomId }) {
            for i in collabRooms[idx].messages.indices where collabRooms[idx].messages[i].isStreaming {
                collabRooms[idx].messages[i].status = ""
                if collabRooms[idx].messages[i].text.isEmpty {
                    collabRooms[idx].messages[i].error = "已停止"
                }
            }
            persistCollabRooms()
        }
    }

    // MARK: - Multi-Agent @Mention Dispatch & Handoff

    func sendCollabMessage(
        in roomId: UUID,
        overrideText: String? = nil,
        explicitTargets: [AgentProfile]? = nil
    ) {
        guard let roomIdx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        guard !isCollabRoomBusy(roomId) else { return }

        guard overrideText != nil || (collabAttachmentLoads[roomId] ?? 0) == 0 else { statusBanner = "正在读取附件，请稍后发送"; return }
        let rawText = (overrideText ?? collabDrafts[roomId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = overrideText == nil ? (collabPendingAttachments[roomId] ?? []) : []
        guard !rawText.isEmpty || !attachments.isEmpty else { return }

        let participants = roomParticipants(for: collabRooms[roomIdx])
        guard !participants.isEmpty else {
            globalError = "协作室里没有已启用的智能体，请先添加成员。"
            return
        }

        let parsed = MentionParser.parse(text: rawText, participants: participants)
        let targets: [AgentProfile]
        if let explicitTargets, !explicitTargets.isEmpty {
            targets = explicitTargets
        } else if !parsed.targets.isEmpty {
            targets = parsed.targets
        } else {
            // Default when user omits @mention: follow room dispatch mode across all participants
            targets = participants
        }

        let external = targets.filter { $0.protocolKind == .commandCLI || $0.protocolKind == .genericACP }
        if !external.isEmpty && (targets.count > 1 || collabRooms[roomIdx].permissionMode != .fullAccess) {
            globalError = "自定义命令和 ACP 插件无法强制隔离。请仅对可信插件单独使用完全访问。"
            return
        }
        let receivers = targets.filter { $0.protocolKind == .openAICompatible }
        if !receivers.isEmpty {
            let alert = NSAlert()
            alert.messageText = "允许向以下服务发送协作内容？"
            alert.informativeText = receivers.map { "\($0.name) · \(URL(string: $0.baseURL)?.host ?? "未知地址")" }.joined(separator: "\n")
                + "\n将包含协作室历史上下文、本次指令和本次附件内容。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "发送")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        if overrideText == nil {
            collabDrafts[roomId] = ""
            collabPendingAttachments[roomId] = []
        }

        // Auto-title brand new room on first user message
        if collabRooms[roomIdx].messages.isEmpty && (collabRooms[roomIdx].title == "默认协作室" || collabRooms[roomIdx].title == "多智能体协作室") {
            let titleSeed = !rawText.isEmpty ? rawText : (attachments.first?.name ?? "附件协作")
            collabRooms[roomIdx].title = String(titleSeed.prefix(24))
        }

        let userMsg = CollabMessage(
            senderType: .user,
            senderName: "你",
            text: rawText,
            attachments: attachments.map(\.summary),
            mentionedProfileIds: targets.map(\.id)
        )
        collabRooms[roomIdx].messages.append(userMsg)
        collabRooms[roomIdx].updatedAt = Date()

        // Safety guard: never grant concurrent file-edit permissions to multiple agents at once
        let requestedMode = collabRooms[roomIdx].permissionMode
        let effectiveModePerAgent: PermissionMode = (requestedMode.allowsEditing && targets.count > 1) ? .readOnly : requestedMode
        if requestedMode.allowsEditing && targets.count > 1 {
            collabRooms[roomIdx].messages.append(CollabMessage(
                senderType: .system,
                senderName: "协作保护",
                text: "本轮同时调用了 \(targets.count) 位智能体，为避免并发修改同一文件产生冲突，已自动切换为「只读规划」模式。如需某位智能体改代码，请单独 @该智能体。"
            ))
        }
        persistCollabRooms()

        let dispatchMode: CollabDispatchMode = parsed.isAllMentioned ? .parallel : collabRooms[roomIdx].dispatchMode
        let effectivePrompt = parsed.cleanedPrompt.isEmpty && !attachments.isEmpty
            ? "请查看并分析附带的文件内容，给出你的观点和建议。"
            : parsed.cleanedPrompt

        let run = UUID()
        roomRuns[roomId] = run
        let task = Task { @MainActor [weak self] in
            guard let self, self.roomRuns[roomId] == run else { return }
            defer {
                if self.roomRuns[roomId] == run {
                    self.roomRuns[roomId] = nil
                    self.collabRunningTasks.removeValue(forKey: roomId)
                    self.collabRunningAgents.removeValue(forKey: roomId)
                    self.persistCollabRooms()
                }
            }

            if dispatchMode == .parallel && targets.count > 1 {
                let childTasks = targets.map { profile in
                    Task { @MainActor [weak self] in
                        await self?.runSingleCollabAgent(
                            profile: profile,
                            roomId: roomId,
                            instruction: effectivePrompt,
                            attachments: attachments,
                            permissionMode: .readOnly
                        )
                    }
                }
                await withTaskCancellationHandler {
                    for child in childTasks {
                        await child.value
                    }
                } onCancel: {
                    for child in childTasks {
                        child.cancel()
                    }
                }
            } else {
                for (stepIndex, profile) in targets.enumerated() {
                    if Task.isCancelled { break }
                    let stepInstruction: String
                    if stepIndex == 0 {
                        stepInstruction = effectivePrompt
                    } else {
                        let prevName = targets[stepIndex - 1].name
                        stepInstruction = "\(effectivePrompt)\n\n（请结合前面 \(prevName) 的回复进行补充、核验或推进下一步。）"
                    }
                    await self.runSingleCollabAgent(
                        profile: profile,
                        roomId: roomId,
                        instruction: stepInstruction,
                        attachments: attachments,
                        permissionMode: effectiveModePerAgent
                    )
                }
            }
        }
        collabRunningTasks[roomId] = task
    }

    /// One-click handoff: pass a peer agent's reply directly to another participant in the same room.
    func handoffCollabMessage(_ sourceMessage: CollabMessage, to targetProfile: AgentProfile, in roomId: UUID) {
        let prompt = "@\(targetProfile.mentionHandle) 请基于刚才 \(sourceMessage.senderName) 的观点进行评审、补充遗漏点，或给出下一步可执行方案。"
        sendCollabMessage(in: roomId, overrideText: prompt, explicitTargets: [targetProfile])
    }

    private func runSingleCollabAgent(
        profile: AgentProfile,
        roomId: UUID,
        instruction: String,
        attachments: [PromptAttachment] = [],
        permissionMode: PermissionMode
    ) async {
        guard let roomIdx = collabRooms.firstIndex(where: { $0.id == roomId }) else { return }
        guard !Task.isCancelled, let run = roomRuns[roomId] else { return }
        let roomSnapshot = collabRooms[roomIdx]
        let participants = roomParticipants(for: roomSnapshot)

        let existingSessionId = roomSnapshot.agentSessionIds[profile.id]
        let resolvedDataDir = roomSnapshot.agentSessionDataDirs[profile.id] ?? defaultAgyWriteDir(for: roomSnapshot.host)
        let lastSeen = roomSnapshot.lastSeenMessageIndex[profile.id] ?? 0
        let initialPrompt = CollabPromptBuilder.buildPrompt(
            for: profile,
            in: roomSnapshot,
            participants: participants,
            currentInstruction: instruction,
            hasExistingSession: existingSessionId != nil,
            lastSeenIndex: lastSeen
        )

        // Append placeholder streaming card for this agent
        let replyMsgId = UUID()
        let placeholder = CollabMessage(
            id: replyMsgId,
            senderType: .agent,
            agentProfileId: profile.id,
            senderName: profile.name,
            accentColorHex: profile.accentColorHex,
            text: "",
            status: "正在连接"
        )
        collabRooms[roomIdx].messages.append(placeholder)
        collabRunningAgents[roomId, default: []].insert(profile.id)

        defer {
            if roomRuns[roomId] == run {
                collabRunningAgents[roomId]?.remove(profile.id)
                if let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
                   let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                    collabRooms[rIdx].messages[mIdx].status = ""
                    collabRooms[rIdx].updatedAt = Date()
                }
                persistCollabRooms()
            }
        }

        do {
            var socket: String?
            var remoteBin: String?
            if roomSnapshot.isRemote {
                switch profile.protocolKind {
                case .codex, .agy:
                    if let builtIn = profile.builtInAgentKind {
                        if connections[roomSnapshot.host] == nil,
                           let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
                           let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                            collabRooms[rIdx].messages[mIdx].status = "正在连接 SSH"
                        }
                        let info = try await ensureRemoteConnected(host: roomSnapshot.host, persistHost: true)
                        socket = try await remoteManager.socket(for: roomSnapshot.host)
                        remoteBin = info.binaryPath(for: builtIn)
                    }
                case .openAICompatible:
                    // OpenAI-compatible HTTP API (Ollama / DeepSeek / OpenRouter / etc.) runs via local HTTP
                    // and collaborates seamlessly over the shared SSH room transcript without needing remote CLI!
                    break
                case .genericACP, .commandCLI:
                    guard profile.supportsRemoteSSH else {
                        throw CoreError("\(profile.name) 未开启远端 SSH 执行，请在「设置 → 智能体与插件」勾选「允许在远端 SSH 主机执行」。")
                    }
                    if connections[roomSnapshot.host] == nil,
                       let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
                       let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                        collabRooms[rIdx].messages[mIdx].status = "正在连接 SSH"
                    }
                    _ = try await ensureRemoteConnected(host: roomSnapshot.host, persistHost: true)
                    socket = try await remoteManager.socket(for: roomSnapshot.host)
                }
            }

            let workDir: String
            if let builtIn = profile.builtInAgentKind {
                workDir = AppPreferences.agentWorkingDirectory(for: builtIn)
            } else {
                workDir = roomSnapshot.cwd.isEmpty ? defaultLocalProject : roomSnapshot.cwd
            }

            func executeAttempt(sessionId: String?, dataDir: AgyDataDir, promptText: String) async throws -> ProviderTurnResult {
                try Task.checkCancellation()
                let turnReq = ProviderTurnRequest(
                    profile: profile,
                    host: roomSnapshot.host,
                    cwd: roomSnapshot.cwd.isEmpty ? defaultLocalProject : roomSnapshot.cwd,
                    prompt: promptText,
                    attachments: attachments,
                    existingSessionId: sessionId,
                    permissionMode: permissionMode,
                    agyDataDir: dataDir,
                    socket: socket,
                    remoteBinaryPath: remoteBin,
                    workingDirectory: workDir
                )
                let events = AsyncStream.makeStream(of: ProviderStreamEvent.self)
                let consumer = Task { @MainActor [weak self] in
                    for await event in events.stream {
                        guard self?.roomRuns[roomId] == run else { return }
                        self?.applyCollabStreamEvent(event, roomId: roomId, messageId: replyMsgId, profileId: profile.id, agyDataDir: dataDir)
                    }
                }
                do {
                    let response = try await AgentProviderRegistry.shared.runTurn(
                        turnReq,
                        onEvent: { event in events.continuation.yield(event) },
                        onConfirm: { [weak self] detail in
                            await MainActor.run {
                                self?.confirmCollabPermission(agentName: profile.name, host: roomSnapshot.host, cwd: roomSnapshot.cwd, detail: detail) ?? false
                            }
                        }
                    )
                    events.continuation.finish()
                    await consumer.value
                    return response
                } catch {
                    events.continuation.finish()
                    await consumer.value
                    throw error
                }
            }

            var finalDataDir = resolvedDataDir
            let result: ProviderTurnResult
            do {
                result = try await executeAttempt(sessionId: existingSessionId, dataDir: resolvedDataDir, promptText: initialPrompt)
            } catch {
                guard roomRuns[roomId] == run else { return }
                // Self-heal stale or cross-dataDir session IDs (e.g. `Session not found [code=-32002]`
                // after switching Antigravity data source or deleting a session file) by starting a fresh
                // session preloaded with the room's shared transcript window.
                let lowerErr = error.localizedDescription.lowercased()
                let isMissingSession = existingSessionId != nil && (
                    lowerErr.contains("session not found") ||
                    lowerErr.contains("-32002") ||
                    lowerErr.contains("no rollout found") ||
                    lowerErr.contains("thread not found")
                )
                guard isMissingSession else { throw error }

                if let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }) {
                    collabRooms[rIdx].agentSessionIds.removeValue(forKey: profile.id)
                    collabRooms[rIdx].agentSessionDataDirs.removeValue(forKey: profile.id)
                    if let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                        collabRooms[rIdx].messages[mIdx].text = ""
                        collabRooms[rIdx].messages[mIdx].tools = []
                        collabRooms[rIdx].messages[mIdx].toolOffsets = []
                        collabRooms[rIdx].messages[mIdx].activities = []
                        collabRooms[rIdx].messages[mIdx].status = "正在重建会话"
                    }
                }
                let freshDir = defaultAgyWriteDir(for: roomSnapshot.host)
                let freshPrompt = CollabPromptBuilder.buildPrompt(
                    for: profile,
                    in: roomSnapshot,
                    participants: participants,
                    currentInstruction: instruction,
                    hasExistingSession: false,
                    lastSeenIndex: 0
                )
                finalDataDir = freshDir
                result = try await executeAttempt(sessionId: nil, dataDir: freshDir, promptText: freshPrompt)
            }

            guard roomRuns[roomId] == run else { return }
            if let index = collabRooms.firstIndex(where: { $0.id == roomId }) {
                // Only advance past the stable prefix visible when the prompt was built.
                collabRooms[index].lastSeenMessageIndex[profile.id] = roomSnapshot.messages.prefix { !$0.isStreaming }.count
            }
            if let usage = result.usage,
               let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
               let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                collabRooms[rIdx].messages[mIdx].usage = usage
            }
            if let sid = result.sessionId, !sid.isEmpty,
               let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }) {
                collabRooms[rIdx].agentSessionIds[profile.id] = sid
                if profile.protocolKind == .agy {
                    collabRooms[rIdx].agentSessionDataDirs[profile.id] = finalDataDir
                }
            }
        } catch {
            guard roomRuns[roomId] == run else { return }
            if let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
               let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == replyMsgId }) {
                collabRooms[rIdx].messages[mIdx].error = error.localizedDescription
                collabRooms[rIdx].messages[mIdx].status = ""
            }
        }
    }

    private func applyCollabStreamEvent(_ event: ProviderStreamEvent, roomId: UUID, messageId: UUID, profileId: String, agyDataDir: AgyDataDir) {
        guard let rIdx = collabRooms.firstIndex(where: { $0.id == roomId }),
              let mIdx = collabRooms[rIdx].messages.firstIndex(where: { $0.id == messageId }) else {
            return
        }
        switch event {
        case .status(let text):
            collabRooms[rIdx].messages[mIdx].status = text
        case .session(let sid):
            if !sid.isEmpty {
                collabRooms[rIdx].agentSessionIds[profileId] = sid
                if agentProfile(for: profileId)?.protocolKind == .agy {
                    collabRooms[rIdx].agentSessionDataDirs[profileId] = agyDataDir
                }
            }
        case .chunk(let delta):
            collabRooms[rIdx].messages[mIdx].text += delta
            collabRooms[rIdx].messages[mIdx].status = "正在回复"
        case .activity(let value):
            collabRooms[rIdx].messages[mIdx].recordTool(value)
            collabRooms[rIdx].messages[mIdx].status = "正在执行"
        case .tool(let title):
            collabRooms[rIdx].messages[mIdx].recordTool(ToolActivity(title: title))
            collabRooms[rIdx].messages[mIdx].status = "正在执行"
        case .file(let path):
            if !collabRooms[rIdx].messages[mIdx].files.contains(path) {
                collabRooms[rIdx].messages[mIdx].files.append(path)
            }
        }
    }

    private func confirmCollabPermission(agentName: String, host: String, cwd: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        let hostLabel = host.isEmpty ? "本机" : host
        alert.messageText = "协作室 · \(agentName) 申请执行操作（\(hostLabel)）"
        alert.informativeText = (cwd.isEmpty ? "" : "\(cwd)\n\n") + detail
        alert.addButton(withTitle: "拒绝")
        alert.addButton(withTitle: "仅本次允许")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
