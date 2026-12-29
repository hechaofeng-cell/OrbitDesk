import Foundation
import Testing
@testable import OrbitDeskCore

@Suite("Pluggable agent profiles and multi-agent collaboration tests")
struct CollaborationAndPluginTests {
    @Test("AgentPluginStore persists custom profiles with 0600 permissions and protects built-ins")
    func pluginStorePersistenceAndSecurity() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-plugins-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("plugins.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AgentPluginStore(fileURL: file)
        #expect(store.allProfiles().map(\.id) == [AgentProfile.builtInCodexID, AgentProfile.builtInAntigravityID])

        #expect(throws: CoreError.self) {
            try store.upsert(.builtInCodex)
        }

        let ollama = AgentProfile.ollamaTemplate()
        try store.upsert(ollama)

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((perms & 0o777) == 0o600)

        let reloaded = AgentPluginStore(fileURL: file)
        #expect(reloaded.allProfiles().count == 3)
        #expect(reloaded.profile(id: ollama.id)?.mentionHandle == "Ollama")

        try reloaded.delete(id: ollama.id)
        #expect(reloaded.allProfiles().count == 2)
    }

    @Test("MentionParser resolves ordered handles, aliases, and @All cleanly")
    func mentionParsingAndOrdering() {
        let custom = AgentProfile(
            name: "本地 Qwen",
            mentionHandle: "Qwen",
            protocolKind: .openAICompatible,
            baseURL: "http://localhost:11434/v1",
            modelName: "qwen2.5-coder"
        )
        let participants = [AgentProfile.builtInAntigravity, AgentProfile.builtInCodex, custom]

        let r1 = MentionParser.parse(text: "@Codex 先检查一下，然后 @agy 补充，再问 @Qwen", participants: participants)
        #expect(r1.isAllMentioned == false)
        #expect(r1.targets.map(\.mentionHandle) == ["Codex", "Antigravity", "Qwen"])

        let r2 = MentionParser.parse(text: "@全部 来对比这个方案", participants: participants)
        #expect(r2.isAllMentioned == true)
        #expect(r2.targets.count == 3)

        let r3 = MentionParser.parse(text: "email test@codex.com 不应误触发", participants: participants)
        #expect(r3.targets.isEmpty)
    }

    @Test("CollabPromptBuilder builds full window for new agents and delta-only for stateful sessions")
    func handoffPromptDeltaAndWindow() {
        let participants = [AgentProfile.builtInAntigravity, AgentProfile.builtInCodex]
        var room = CollabRoom(title: "测试室", cwd: "/tmp/proj", participantIds: participants.map(\.id))
        room.messages = [
            CollabMessage(senderType: .user, senderName: "你", text: "第一轮需求"),
            CollabMessage(senderType: .agent, agentProfileId: AgentProfile.builtInAntigravityID, senderName: "Antigravity", text: "架构方案 A"),
            CollabMessage(senderType: .agent, agentProfileId: AgentProfile.builtInCodexID, senderName: "Codex", text: "实现方案 B"),
            CollabMessage(senderType: .user, senderName: "你", text: "第二轮追问")
        ]

        let fullPrompt = CollabPromptBuilder.buildPrompt(
            for: .builtInCodex,
            in: room,
            participants: participants,
            currentInstruction: "请核对边界条件",
            hasExistingSession: false,
            lastSeenIndex: 0
        )
        #expect(fullPrompt.contains("第一轮需求"))
        #expect(fullPrompt.contains("架构方案 A"))
        #expect(fullPrompt.contains("第二轮追问"))

        let deltaPrompt = CollabPromptBuilder.buildPrompt(
            for: .builtInCodex,
            in: room,
            participants: participants,
            currentInstruction: "请核对边界条件",
            hasExistingSession: true,
            lastSeenIndex: 3
        )
        #expect(!deltaPrompt.contains("第一轮需求"))
        #expect(!deltaPrompt.contains("架构方案 A"))
        #expect(deltaPrompt.contains("第二轮追问"))
    }

    @Test("CommandCLIAdapter runs both placeholder and stdin CLI templates and OpenAI parser extracts SSE deltas")
    func customAdaptersExecutionAndParsing() async throws {
        let echoProfile = AgentProfile(
            name: "Echo CLI",
            mentionHandle: "Echo",
            protocolKind: .commandCLI,
            executable: "/bin/echo",
            arguments: ["RES:", "{{prompt}}"]
        )
        let req1 = ProviderTurnRequest(profile: echoProfile, cwd: "/tmp", prompt: "hello-collab", permissionMode: .fullAccess)
        let res1 = try await AgentProviderRegistry.shared.runTurn(req1, onEvent: { _ in }, onConfirm: { _ in false })
        #expect(res1.fullText.trimmingCharacters(in: .whitespacesAndNewlines) == "RES: hello-collab")

        let catProfile = AgentProfile(
            name: "Stdin CLI",
            mentionHandle: "Cat",
            protocolKind: .commandCLI,
            executable: "/bin/cat",
            arguments: []
        )
        let req2 = ProviderTurnRequest(profile: catProfile, cwd: "/tmp", prompt: "from-stdin", permissionMode: .fullAccess)
        let res2 = try await AgentProviderRegistry.shared.runTurn(req2, onEvent: { _ in }, onConfirm: { _ in false })
        #expect(res2.fullText.trimmingCharacters(in: .whitespacesAndNewlines) == "from-stdin")

        let sseDelta = OpenAICompatibleAdapter.extractDeltaText(
            fromJSONLine: #"{"choices":[{"delta":{"content":"你好协作"}}]}"#
        )
        #expect(sseDelta == "你好协作")
    }

    @Test("CollabRoomStore persists rooms and clears transient streaming statuses on reload")
    func collabRoomStoreRoundTrip() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-rooms-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("collab-rooms-v1.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CollabRoomStore(fileURL: file)
        var room = CollabRoom(title: "联调室", cwd: "/tmp/app")
        room.messages.append(CollabMessage(senderType: .agent, agentProfileId: AgentProfile.builtInCodexID, senderName: "Codex", text: "输出中", status: "正在回复"))
        store.saveSync([room])

        let loaded = store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded[0].title == "联调室")
        #expect(loaded[0].messages.first?.status == "")

        var roomWithDataDir = CollabRoom(title: "跨数据源室", cwd: "/tmp/app")
        roomWithDataDir.agentSessionIds[AgentProfile.builtInAntigravityID] = "sess-cli-123"
        roomWithDataDir.agentSessionDataDirs[AgentProfile.builtInAntigravityID] = .cli
        store.saveSync([roomWithDataDir])
        let reloadedDataDir = store.loadAll()
        #expect(reloadedDataDir.count == 1)
        #expect(reloadedDataDir[0].agentSessionIds[AgentProfile.builtInAntigravityID] == "sess-cli-123")
        #expect(reloadedDataDir[0].agentSessionDataDirs[AgentProfile.builtInAntigravityID] == .cli)

        // Backwards compatibility: legacy JSON without `agentSessionDataDirs`
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "title": "旧版协作室",
          "host": "",
          "cwd": "/tmp/app",
          "participantIds": ["builtin.agy", "builtin.codex"],
          "agentSessionIds": {"builtin.agy": "legacy-sess-id"},
          "lastSeenMessageIndex": {"builtin.agy": 2},
          "allowEdit": false,
          "dispatchMode": "sequential",
          "messages": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(CollabRoom.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.agentSessionIds[AgentProfile.builtInAntigravityID] == "legacy-sess-id")
        #expect(decodedLegacy.agentSessionDataDirs.isEmpty)
        #expect(decodedLegacy.permissionMode == .readOnly)

        let lockErr = AgentSession.formatRPCError(
            agent: .codex,
            isRemote: false,
            code: -32600,
            message: "thread 01a06002 already has an active writer",
            data: nil
        )
        #expect(lockErr.contains("ChatGPT / Codex 桌面端"))
    }

    @Test("Builds safe single-quoted remote SSH commands for custom CLI/ACP plugins and allows HTTP API in SSH rooms")
    func remoteSSHPluginSupportAndQuoting() throws {
        let httpProfile = AgentProfile.ollamaTemplate()
        #expect(httpProfile.supportsRemoteSSH == true)
        #expect(AgentProviderRegistry.shared.capabilities(for: httpProfile).supportsSSH == true)

        var cliProfile = AgentProfile.commandCLITemplate()
        #expect(cliProfile.supportsRemoteSSH == false)
        #expect(AgentProviderRegistry.shared.capabilities(for: cliProfile).supportsSSH == false)
        cliProfile.supportsRemoteSSH = true
        #expect(AgentProviderRegistry.shared.capabilities(for: cliProfile).supportsSSH == true)

        let remoteCmd = try SSHConfig.buildRemoteCustomCommand(
            executable: "claude",
            arguments: ["-p", "hello $(whoami) 'quoted'"],
            cwd: "/home/dev/my project",
            useExec: false
        )
        #expect(remoteCmd.contains("cd -P '/home/dev/my project'"))
        #expect(remoteCmd.contains("'claude'"))
        #expect(remoteCmd.contains("'hello $(whoami) '\"'\"'quoted'\"'\"''"))

        let acpCmd = try SSHConfig.buildRemoteCustomCommand(
            executable: "/usr/local/bin/custom-acp",
            arguments: ["acp", "--stdio"],
            cwd: "/srv/app",
            useExec: true
        )
        #expect(acpCmd.contains("exec '/usr/local/bin/custom-acp' 'acp' '--stdio'"))

        let remoteRoom = CollabRoom(title: "远端协作", host: "192.168.1.50", cwd: "/home/dev/proj")
        let prompt = CollabPromptBuilder.buildPrompt(
            for: httpProfile,
            in: remoteRoom,
            participants: [.builtInCodex, httpProfile],
            currentInstruction: "请评估",
            hasExistingSession: false,
            lastSeenIndex: 0
        )
        #expect(prompt.contains("SSH (192.168.1.50): /home/dev/proj"))
    }

    @Test("CollabRoomStore ignores empty-array clobber and falls back to sidecar backup on corruption")
    func collabRoomStoreDataLossProtection() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-rooms-guard-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("collab-rooms-v1.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CollabRoomStore(fileURL: file)
        var room = CollabRoom(title: "重要三智能体协作", cwd: "/tmp/qe")
        room.messages.append(CollabMessage(senderType: .user, senderName: "你", text: "不要丢失这条记录"))
        store.saveSync([room])

        // Empty array save must NOT overwrite an existing room file.
        store.saveSync([])
        let afterEmpty = store.loadAll()
        #expect(afterEmpty.count == 1)
        #expect(afterEmpty[0].messages.count == 1)
        #expect(afterEmpty[0].messages[0].text == "不要丢失这条记录")

        // Saving a subsequent update writes the previous non-empty history to `.bak`.
        let replacement = CollabRoom(title: "新空房", cwd: "/tmp/empty")
        store.saveSync([replacement])
        let bakFile = file.appendingPathExtension("bak")
        #expect(FileManager.default.fileExists(atPath: bakFile.path))

        // If primary file becomes corrupted, loadAll() recovers from `.bak`.
        try Data("corrupted-json".utf8).write(to: file)
        let recovered = store.loadAll()
        #expect(recovered.count == 1)
        #expect(recovered[0].title == "重要三智能体协作")
        #expect(recovered[0].messages.first?.text == "不要丢失这条记录")

        // One-shot `.pending-restore` replaces an empty default room and preserves any non-empty room.
        store.saveSync([CollabRoom(title: "默认协作室", cwd: "/tmp/empty")])
        let pendingURL = file.appendingPathExtension("pending-restore")
        let pendingStore = CollabRoomStore(fileURL: pendingURL)
        pendingStore.saveSync([room])
        let merged = store.loadAll()
        #expect(merged.count == 1)
        #expect(merged[0].title == "重要三智能体协作")
        #expect(!FileManager.default.fileExists(atPath: pendingURL.path))
    }
}
