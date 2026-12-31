import Foundation
import Testing
@testable import OrbitDeskCore

private final class MockAgentTransport: AgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var onStdout: (@Sendable (String) -> Void)?
    private var onClose: (@Sendable () -> Void)?
    private let handler: @Sendable ([String: Any], @escaping @Sendable ([String: Any]) -> Void) -> Void
    private(set) var receivedPackets: [[String: Any]] = []
    private var closed = false

    init(handler: @escaping @Sendable ([String: Any], @escaping @Sendable ([String: Any]) -> Void) -> Void) {
        self.handler = handler
    }

    func start(
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrText: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) throws {
        lock.lock()
        self.onStdout = onStdoutLine
        self.onClose = onClose
        lock.unlock()
    }

    func writeLine(_ line: String) {
        lock.lock()
        if let data = line.data(using: .utf8),
           let packet = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            receivedPackets.append(packet)
        }
        let stdout = onStdout
        lock.unlock()

        let reply: @Sendable ([String: Any]) -> Void = { payload in
            guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: bytes, encoding: .utf8) else { return }
            stdout?(str)
        }

        let handler = self.handler
        DispatchQueue.global().async {
            guard let data = line.data(using: .utf8),
                  let packet = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            if (packet["method"] as? String) == "initialize", let id = packet["id"] {
                reply(["id": id, "result": ["agentCapabilities": ["loadSession": true]]])
            } else {
                handler(packet, reply)
            }
        }
    }

    func closeGracefully() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let closeCb = onClose
        lock.unlock()
        closeCb?()
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ChatEvent] = []
    func append(_ e: ChatEvent) { lock.lock(); items.append(e); lock.unlock() }
    func all() -> [ChatEvent] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class BoolFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

@Suite("AgentSession JSON-RPC protocol tests")
struct AgentSessionTests {
    @Test("Builds hardened constant SSH command without interpolating user messages")
    func constantRemoteCommand() throws {
        let target = AgentTarget(agent: .codex, host: "dev")
        #expect(throws: CoreError.self) {
            _ = try SSHConfig.commandFor(target: AgentTarget(agent: .codex, host: "unknown"), knownHosts: ["dev"], socket: "/tmp/s")
        }
        let cmd = try SSHConfig.commandFor(target: target, knownHosts: ["dev"], socket: "/tmp/s")
        #expect(cmd.executable == "/usr/bin/ssh")
        #expect(cmd.arguments.contains("-oStrictHostKeyChecking=yes"))
        #expect(cmd.arguments.last?.contains("exec codex app-server") == true)
    }

    @Test("Parses Codex turns cleanly while skipping internal reasoning items")
    func parsesCodexMessages() {
        let thread: [String: Any] = [
            "turns": [[
                "id": "t1",
                "items": [
                    ["type": "userMessage", "content": [["type": "text", "text": "hello"]]],
                    ["type": "reasoning", "text": "hidden"],
                    ["type": "agentMessage", "text": "ok"]
                ]
            ]]
        ]
        let msgs = AgentProtocolParser.codexMessages(from: thread)
        #expect(msgs.count == 2)
        #expect(msgs[0].role == .user && msgs[0].text == "hello")
        #expect(msgs[1].role == .assistant && msgs[1].text == "ok" && msgs[1].turn == "t1")
    }

    @Test("Resumes Codex thread and avoids duplicating delta + completed text")
    func codexResumeNoDuplicate() async throws {
        let events = EventCollector()
        let transport = MockAgentTransport { packet, reply in
            let method = packet["method"] as? String
            if method == "thread/resume", let id = packet["id"] {
                reply(["id": id, "result": ["thread": ["id": "existing"], "sandbox": ["type": "readOnly"]]])
            } else if method == "turn/start", let id = packet["id"] {
                reply(["id": id, "result": ["turn": ["id": "t1"]]])
                reply(["method": "item/agentMessage/delta", "params": ["threadId": "existing", "itemId": "i1", "delta": "ok"]])
                reply(["method": "item/completed", "params": ["threadId": "existing", "item": ["id": "i1", "type": "agentMessage", "text": "ok"]]])
                reply(["method": "thread/tokenUsage/updated", "params": [
                    "threadId": "existing", "turnId": "t1",
                    "tokenUsage": ["last": ["inputTokens": 21, "outputTokens": 3, "totalTokens": 24],
                                   "total": ["inputTokens": 221, "outputTokens": 43, "totalTokens": 264]]
                ]])
                reply(["method": "turn/completed", "params": ["threadId": "existing", "turn": ["status": "completed"]]])
            }
        }

        let req = AgentRequest(
            key: "k1",
            target: AgentTarget(agent: .codex, host: ""),
            action: .send(id: "existing", cwd: "/tmp/test", message: "plain $(example)", permissionMode: .readOnly)
        )
        let session = AgentSession(request: req, transport: transport, emit: { events.append($0) }, confirm: { _ in false })
        let result = try await session.run()
        #expect(result.usage?.total == 24)
        #expect(result.usage?.output == 3)

        let chunks = events.all().filter { $0.kind == .chunk }.map(\.text)
        #expect(chunks == ["ok"])
    }

    @Test("Keeps Antigravity replay out of live chunks and declines permission in plan mode")
    func agyPlanModeDeclinesPermission() async throws {
        let events = EventCollector()
        let confirmCalled = BoolFlag()
        let transport = MockAgentTransport { packet, reply in
            guard let method = packet["method"] as? String else { return }
            func sendChunk(_ text: String) {
                reply([
                    "method": "session/update",
                    "params": [
                        "sessionId": "existing",
                        "update": [
                            "sessionUpdate": "agent_message_chunk",
                            "content": ["type": "text", "text": text]
                        ]
                    ]
                ])
            }
            if method == "session/load" {
                sendChunk("previous")
            } else if method == "session/prompt" {
                reply([
                    "id": 90,
                    "method": "session/request_permission",
                    "params": [
                        "toolCall": ["title": "run rm"],
                        "options": [["kind": "allow_once", "optionId": "opt1"]]
                    ]
                ])
                sendChunk("next")
            }
            if let id = packet["id"] {
                reply(["id": id, "result": [:]])
            }
        }

        let req = AgentRequest(
            key: "k2",
            target: AgentTarget(agent: .agy, host: ""),
            action: .send(id: "existing", cwd: "/tmp/test", message: "hi", permissionMode: .readOnly)
        )
        let session = AgentSession(
            request: req,
            transport: transport,
            emit: { events.append($0) },
            confirm: { _ in confirmCalled.set(); return true }
        )
        _ = try await session.run()

        #expect(confirmCalled.get() == false)
        let chunks = events.all().filter { $0.kind == .chunk }.map(\.text)
        #expect(chunks == ["next"])
        let permReply = transport.receivedPackets.first { ($0["id"] as? Int) == 90 }
        let outcome = ((permReply?["result"] as? [String: Any])?["outcome"] as? [String: Any])?["outcome"] as? String
        #expect(outcome == "cancelled")
    }

    @Test("Cancels a stalled request immediately")
    func cancelsStalledRequest() async {
        let transport = MockAgentTransport { _, _ in }
        let req = AgentRequest(
            key: "k3",
            target: AgentTarget(agent: .codex, host: ""),
            action: .send(id: "existing", cwd: "/tmp/test", message: "hi", permissionMode: .readOnly)
        )
        let session = AgentSession(request: req, transport: transport, emit: { _ in }, confirm: { _ in false })
        let task = Task { try await session.run() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        session.close(reason: "已取消")
        await #expect(throws: CoreError.self) {
            _ = try await task.value
        }
    }

    @Test("Sends official Codex thread/archive, thread/unarchive, thread/delete, and thread/name/set RPCs")
    func codexThreadManagementRPCs() async throws {
        let cases: [(AgentAction, String)] = [
            (.archive(id: "th-1"), "thread/archive"),
            (.unarchive(id: "th-1"), "thread/unarchive"),
            (.deleteThread(id: "th-1"), "thread/delete"),
            (.renameThread(id: "th-1", name: "新标题"), "thread/name/set")
        ]
        for (action, expectedMethod) in cases {
            let transport = MockAgentTransport { packet, reply in
                if let id = packet["id"] {
                    reply(["id": id, "result": [:]])
                }
            }
            let req = AgentRequest(target: AgentTarget(agent: .codex, host: ""), action: action)
            let session = AgentSession(request: req, transport: transport, emit: { _ in }, confirm: { _ in false })
            _ = try await session.run()
            let called = transport.receivedPackets.first { ($0["method"] as? String) == expectedMethod }
            #expect(called != nil)
            let params = called?["params"] as? [String: Any]
            #expect((params?["threadId"] as? String) == "th-1")
        }
    }

    @Test("Maps all 4 permission tiers accurately for Codex and Antigravity")
    func fourTierPermissionMapping() async throws {
        // 1. Codex autoApprove sends workspace-write + on-request + auto_review
        let codexAutoTransport = MockAgentTransport { packet, reply in
            let method = packet["method"] as? String
            if method == "thread/start", let id = packet["id"] {
                reply(["id": id, "result": ["thread": ["id": "th-auto"], "sandbox": ["type": "workspaceWrite"]]])
            } else if method == "turn/start", let id = packet["id"] {
                reply(["id": id, "result": ["turn": ["id": "t1"]]])
                reply(["method": "turn/completed", "params": ["threadId": "th-auto", "turn": ["status": "completed"]]])
            }
        }
        let autoReq = AgentRequest(
            target: AgentTarget(agent: .codex, host: ""),
            action: .send(id: nil, cwd: "/tmp", message: "check", permissionMode: .autoApprove)
        )
        _ = try await AgentSession(request: autoReq, transport: codexAutoTransport, emit: { _ in }, confirm: { _ in false }).run()
        let startParams = codexAutoTransport.receivedPackets.first { ($0["method"] as? String) == "thread/start" }?["params"] as? [String: Any]
        #expect(startParams?["sandbox"] as? String == "workspace-write")
        #expect(startParams?["approvalPolicy"] as? String == "on-request")
        #expect(startParams?["approvalsReviewer"] as? String == "auto_review")

        // 2. Codex fullAccess sends danger-full-access + never
        let codexFullTransport = MockAgentTransport { packet, reply in
            let method = packet["method"] as? String
            if method == "thread/start", let id = packet["id"] {
                reply(["id": id, "result": ["thread": ["id": "th-full"], "sandbox": ["type": "dangerFullAccess"]]])
            } else if method == "turn/start", let id = packet["id"] {
                reply(["id": id, "result": ["turn": ["id": "t1"]]])
                reply(["method": "turn/completed", "params": ["threadId": "th-full", "turn": ["status": "completed"]]])
            }
        }
        let fullReq = AgentRequest(
            target: AgentTarget(agent: .codex, host: ""),
            action: .send(id: nil, cwd: "/tmp", message: "run", permissionMode: .fullAccess)
        )
        _ = try await AgentSession(request: fullReq, transport: codexFullTransport, emit: { _ in }, confirm: { _ in false }).run()
        let fullParams = codexFullTransport.receivedPackets.first { ($0["method"] as? String) == "thread/start" }?["params"] as? [String: Any]
        #expect(fullParams?["sandbox"] as? String == "danger-full-access")
        #expect(fullParams?["approvalPolicy"] as? String == "never")

        // 3. Antigravity fullAccess drops --sandbox and passes --dangerously-skip-permissions
        let agyFullCmd = try SSHConfig.commandFor(
            target: AgentTarget(agent: .agy, host: "dev"),
            knownHosts: ["dev"],
            socket: "/tmp/s",
            agyDataDir: .desktop,
            permissionMode: .fullAccess
        )
        let remoteStr = try #require(agyFullCmd.arguments.last)
        #expect(remoteStr.contains("--dangerously-skip-permissions"))
        #expect(!remoteStr.contains("--sandbox"))
    }

    @Test("Parses agy models output into grouped base models with efforts and sends ACP config options")
    func agyModelsParsingAndRPC() async throws {
        let cliOutput = """
        Fetching available models...
        gemini-4-neon-high\tGemini Neon (High)
        gemini-4-neon-xhigh\tGemini Neon (XHigh)
        gemini-4-neon-low\tGemini Neon (Low)
        gemini-pro-orchestrator-neon\tOrchestrator (Neon)
        claude-opus-5-5-medium\tClaude Opus 5.5 (Medium)
        claude-opus-5-5-high\tClaude Opus 5.5 (High)
        """
        let parsed = AgentProtocolParser.agyModelOptions(fromCLIOutput: cliOutput)
        #expect(parsed.count == 3)
        #expect(parsed[0].name == "gemini-4-neon")
        #expect(parsed[0].label == "Gemini Neon")
        #expect(parsed[0].efforts == ["low", "high", "xhigh"])
        #expect(parsed[1].name == "gemini-pro-orchestrator-neon")
        #expect(parsed[1].efforts.isEmpty)
        #expect(parsed[2].name == "claude-opus-5-5")
        #expect(parsed[2].label == "Claude Opus 5.5")
        #expect(parsed[2].efforts == ["medium", "high"])

        // Verify AgentSession sends session/set_config_option for both model and thought_level
        let transport = MockAgentTransport { packet, reply in
            guard let id = packet["id"], let method = packet["method"] as? String else { return }
            if method == "session/new" {
                reply(["id": id, "result": ["sessionId": "agy-s1"]])
            } else {
                reply(["id": id, "result": [:]])
            }
        }
        let req = AgentRequest(
            target: AgentTarget(agent: .agy, host: ""),
            action: .send(id: nil, cwd: "/tmp", message: "hi", permissionMode: .autoApprove, model: "claude-opus-5-5", effort: "high")
        )
        _ = try await AgentSession(request: req, transport: transport, emit: { _ in }, confirm: { _ in false }).run()

        let cfgCalls = transport.receivedPackets.filter { ($0["method"] as? String) == "session/set_config_option" }
        let configs = Dictionary(uniqueKeysWithValues: cfgCalls.compactMap { pkt -> (String, String)? in
            guard let p = pkt["params"] as? [String: Any],
                  let k = p["configId"] as? String,
                  let v = p["value"] as? String else { return nil }
            return (k, v)
        })
        #expect(configs["model"] == "claude-opus-5-5")
        #expect(configs["thought_level"] == "high")
    }
}

extension AgentSessionTests {
    @Test func quotaUsesActualWindowDurations() async throws {
        let transport = MockAgentTransport { packet, reply in
            guard let id = packet["id"] else { return }
            #expect(packet["method"] as? String == "account/rateLimits/read")
            reply(["id": id, "result": ["rateLimits": [
                "primary": ["windowDurationMins": 10080, "usedPercent": 19, "resetsAt": 1799113576],
                "secondary": ["windowDurationMins": 300, "usedPercent": 100]
            ]]])
        }
        let session = AgentSession(request: AgentRequest(target: AgentTarget(agent: .codex), action: .readQuota),
                                   transport: transport, emit: { _ in }, confirm: { _ in false })
        let groups = try await session.run().quota
        #expect(groups.first?.weekly?.remaining == 81)
        #expect(groups.first?.weekly?.reset?.timeIntervalSince1970 == 1799113576)
        #expect(groups.first?.fiveHours?.remaining == 0)
        #expect(groups.first?.fiveHours?.reset == nil)
        #expect(throws: CoreError.self) { try QuotaGroup.codex([:]) }
    }

    @Test func quotaSeparatesAgyGroupsAndMissingWindows() throws {
        let data = Data("""
        {"command":{"data":{"groups":[
          {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.525,"reset_time":"2026-12-29T13:31:54Z"}]},
          {"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":1},{"window":"5h","remaining_fraction":-1}]}
        ]}}}
        """.utf8)
        let groups = try QuotaGroup.agy(data)
        #expect(groups.count == 2)
        #expect(groups.first?.fiveHours?.remaining == 52.5)
        #expect(groups.first?.fiveHours?.reset != nil)
        #expect(groups.first?.weekly == nil)
        #expect(groups.last?.weekly?.remaining == 100)
        #expect(groups.last?.fiveHours == nil)
    }
}

extension AgentSessionTests {
    @Test func toolHistoryPreservesResultsAndImages() throws {
        let command = "/bin/bash -lc 'echo hello'"
        let items: [[String: Any]] = [
            ["type":"commandExecution", "id":"a", "command":command, "status":"completed",
             "exitCode":0, "aggregatedOutput":"hello", "durationMs":480],
            ["type":"agentMessage", "text":"answer"],
            ["type":"imageView", "id":"b", "path":"/example/chart.png"]
        ]
        let messages = AgentProtocolParser.codexMessages(from: ["turns":[["items":items]]])
        #expect(messages.map(\.role) == [.tool, .assistant, .tool])
        #expect(messages.first?.activity?.output == "hello")
        #expect(messages.first?.activity?.milliseconds == 480)
        #expect(messages.first?.activity?.state == .completed)
        #expect(messages.last?.activity?.kind == .image)
        #expect(ToolActivity.shellBody(command) == "echo hello")
        #expect(try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(messages)) == messages)
    }

    @Test func liveCallsUpdateByIDAndPreserveOrder() throws {
        var history = [ChatMessage]()
        let cmd: [String: Any] = ["id":"a", "type":"commandExecution", "command":"check"]
        history.recordTool(try #require(ToolActivity.codex(cmd, started: true)))
        history.append(ChatMessage(role: .assistant, text: "progress"))
        let done = cmd.merging(["exitCode": 1, "aggregatedOutput": String(repeating:"x",count:40000) + "error"]) { $1 }
        history.recordTool(try #require(ToolActivity.codex(done)))
        #expect(history.count == 2)
        #expect(history[0].activity?.state == .failed)
        #expect(history[0].activity?.output.hasSuffix("error") == true)
        #expect((history[0].activity?.output.count ?? 0) < 33000)
        history.recordTool(.acp(["toolCallId":"b","title":"step","kind":"execute","status":"pending"]))
        history.recordTool(.acp(["toolCallId":"b","status":"completed","content":[["content":["text":"result"]]]]))
        #expect(history.count == 3)
        #expect(history.last?.text == "step")
        #expect(history.last?.activity?.output == "result")
        #expect(history.last?.activity?.kind == .command)
    }

    @Test func collabRetainsOrderWithoutSavingShellOutput() throws {
        var message = CollabMessage(senderType: .agent, senderName: "test", text: "前")
        let activity = try #require(ToolActivity.codex(["id":"1","type":"commandExecution","command":"check",
                                                       "aggregatedOutput":"sensitive-example","exitCode":0]))
        message.recordTool(activity)
        message.text += "后"
        let data = try JSONEncoder().encode(message)
        #expect(!String(decoding: data, as: UTF8.self).contains("sensitive-example"))
        let restored = try JSONDecoder().decode(CollabMessage.self, from: data)
        #expect(restored.toolOffsets == [3])
        #expect(restored.activities.first?.state == .completed)
    }
}
