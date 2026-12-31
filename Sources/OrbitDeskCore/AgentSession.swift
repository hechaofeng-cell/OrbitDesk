// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import Foundation

/// Abstract bidirectional JSON-line transport for testing and real `Process` stdio.
public protocol AgentTransport: AnyObject, Sendable {
    func start(
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrText: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) throws
    func writeLine(_ line: String)
    func closeGracefully()
}

public final class ProcessAgentTransport: AgentTransport, @unchecked Sendable {
    private let command: SSHConfig.LaunchCommand
    private let workingDirectory: String
    private let lock = NSLock()
    private var process: Process?
    private var stdinPipe: Pipe?
    private var closed = false

    public init(command: SSHConfig.LaunchCommand, workingDirectory: String) {
        self.command = command
        self.workingDirectory = workingDirectory
    }

    private final class LineAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()

        func appendAndExtract(_ chunk: Data) -> [String]? {
            lock.lock()
            defer { lock.unlock() }
            guard buffer.count + chunk.count <= 64 * 1024 * 1024 else { return nil }
            // History responses may span thousands of pipe reads. Scan each byte once.
            var start = chunk.startIndex
            var lines: [String] = []
            while let newline = chunk[start...].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[start..<newline])
                if buffer.last == 0x0D { buffer.removeLast() }
                if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) {
                    lines.append(line)
                }
                buffer.removeAll(keepingCapacity: buffer.count < 65536)
                start = chunk.index(after: newline)
            }
            buffer.append(contentsOf: chunk[start...])
            return lines
        }
    }

    public func start(
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrText: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) throws {
        try FileManager.default.createDirectory(
            atPath: workingDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: command.executable)
        proc.arguments = command.arguments
        proc.environment = command.environment
        proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        lock.lock()
        self.process = proc
        self.stdinPipe = inPipe
        lock.unlock()

        try inPipe.fileHandleForWriting.protectPipeWrites()
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            try proc.run()
        }

        // FileHandle.read(upToCount:) may wait for a full buffer on Darwin.
        // A single POSIX read returns as soon as the interactive peer writes.
        @Sendable func drain(_ pipe: Pipe, consume: (Data) -> Bool) {
            var buffer = [UInt8](repeating: 0, count: 32768)
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0, consume(Data(buffer.prefix(count))) else { return }
            }
        }

        // Wait for EOF on both pipes before reporting closure. Exit can precede the final read.
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { readers.leave() }
            let accumulator = LineAccumulator()
            drain(outPipe) { chunk in
                guard let lines = accumulator.appendAndExtract(chunk) else {
                    onStderrText("单条 RPC 数据超过 64 MB，已停止。")
                    if proc.isRunning { proc.terminate() }
                    try? outPipe.fileHandleForReading.close()
                    return false
                }
                lines.forEach(onStdoutLine)
                return true
            }
            accumulator.appendAndExtract(Data([10]))?.forEach(onStdoutLine)
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readers.leave() }
            drain(errPipe) { chunk in
                onStderrText(String(decoding: chunk, as: UTF8.self))
                return true
            }
        }
        readers.notify(queue: .global(qos: .utility)) { onClose() }
    }

    public func writeLine(_ line: String) {
        lock.lock()
        let pipe = stdinPipe
        let isClosed = closed
        lock.unlock()
        guard !isClosed, let pipe, let data = (line + "\n").data(using: .utf8) else { return }
        do {
            try pipe.fileHandleForWriting.write(contentsOf: data)
        } catch {
            // Broken pipe will trigger termination
        }
    }

    public func waitForExit() async {
        let child = lock.withLock { process }
        for _ in 0..<65 {
            guard child?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func closeGracefully() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let pipe = stdinPipe
        let proc = process
        lock.unlock()

        try? pipe?.fileHandleForWriting.close()
        guard let proc else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.75) {
            if proc.isRunning { proc.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0) {
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }
}

public enum AgentProtocolParser {
    public static func threadSummary(from dict: [String: Any]) -> ThreadSummary {
        let rawName = (dict["name"] as? String)
            ?? (dict["title"] as? String)
            ?? (dict["preview"] as? String)
            ?? "未命名对话"
        let cleaned = rawName
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = String(cleaned.prefix(160))
        let id = (dict["id"] as? String) ?? (dict["sessionId"] as? String) ?? UUID().uuidString
        let cwd = (dict["cwd"] as? String) ?? ""

        var updatedMs: Double = 0
        if let num = dict["updatedAt"] as? Double {
            updatedMs = num > 1e11 ? num : num * 1000
        } else if let num = dict["updatedAt"] as? Int {
            updatedMs = num > 100_000_000_000 ? Double(num) : Double(num) * 1000
        } else if let str = dict["updatedAt"] as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: str) ?? ISO8601DateFormatter().date(from: str) {
                updatedMs = date.timeIntervalSince1970 * 1000
            }
        }

        let parent = (dict["forkedFromId"] as? String) ?? (dict["parentThreadId"] as? String)
        let model = dict["model"] as? String
        return ThreadSummary(id: id, title: title.isEmpty ? "未命名对话" : title, cwd: cwd, updatedMs: updatedMs, parent: parent, model: model)
    }

    public static func toolTitle(from item: [String: Any]) -> String? {
        guard let type = item["type"] as? String else { return nil }
        switch type {
        case "commandExecution":
            return item["command"] as? String
        case "fileChange":
            if let changes = item["changes"] as? [[String: Any]] {
                let paths = changes.compactMap { $0["path"] as? String }
                return paths.isEmpty ? nil : paths.joined(separator: ", ")
            }
            return nil
        case "mcpToolCall":
            let server = (item["server"] as? String) ?? ""
            let tool = (item["tool"] as? String) ?? ""
            return server.isEmpty && tool.isEmpty ? nil : "\(server) · \(tool)"
        default:
            return nil
        }
    }

    public static func codexMessages(from thread: [String: Any]) -> [ChatMessage] {
        var messages: [ChatMessage] = []
        guard let turns = thread["turns"] as? [[String: Any]] else { return messages }
        for turn in turns {
            let turnId = turn["id"] as? String
            guard let items = turn["items"] as? [[String: Any]] else { continue }
            for item in items {
                guard let type = item["type"] as? String else { continue }
                if type == "userMessage", let content = item["content"] as? [[String: Any]] {
                    let text = content.map { part -> String in
                        if (part["type"] as? String) == "text", let t = part["text"] as? String {
                            return t
                        }
                        return "[附件]"
                    }.joined(separator: "\n")
                    messages.append(ChatMessage(role: .user, text: text))
                } else if type == "fileChange", let changes = item["changes"] as? [[String: Any]] {
                    for change in changes {
                        if let path = change["path"] as? String, !path.isEmpty {
                            messages.append(ChatMessage(role: .file, text: path))
                        }
                    }
                } else if type == "agentMessage" || type == "plan", let text = item["text"] as? String {
                    messages.append(ChatMessage(role: .assistant, text: text, turn: turnId))
                } else if let activity = ToolActivity.codex(item) {
                    var message = ChatMessage(role: .tool, text: activity.title)
                    message.activity = activity
                    messages.append(message)
                }
            }
        }
        return messages
    }

    public static func modelOptions(from catalog: [String: Any]) -> [ModelOption] {
        guard let dataList = catalog["data"] as? [[String: Any]] else { return [] }
        return dataList.compactMap { m in
            if (m["hidden"] as? Bool) == true { return nil }
            guard let name = m["model"] as? String else { return nil }
            let efforts = (m["supportedReasoningEfforts"] as? [[String: Any]] ?? [])
                .compactMap { $0["reasoningEffort"] as? String }
            return ModelOption(name: name, efforts: efforts)
        }
    }

    /// Parses `agy models` tab-separated output (`<modelId>\t<Display Name>`) into grouped `ModelOption` entries
    /// with reasoning/thinking effort tiers (`low`, `medium`, `high`, `xhigh`, `max`).
    public static func agyModelOptions(fromCLIOutput output: String) -> [ModelOption] {
        let effortOrder = ["low", "medium", "high", "xhigh", "max"]
        let effortSuffixes: [(idSuffix: String, effort: String)] = [
            ("-xhigh", "xhigh"),
            ("-medium", "medium"),
            ("-high", "high"),
            ("-low", "low"),
            ("-max", "max")
        ]

        var order: [String] = []
        var labels: [String: String] = [:]
        var effortsMap: [String: Set<String>] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.contains("\t") else { continue }
            let parts = line.split(separator: "\t", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty else { continue }
            let rawId = parts[0]
            let rawLabel = parts[1]

            var baseId = rawId
            var matchedEffort: String?
            for item in effortSuffixes where rawId.hasSuffix(item.idSuffix) {
                baseId = String(rawId.dropLast(item.idSuffix.count))
                matchedEffort = item.effort
                break
            }

            let cleanedLabel: String
            if matchedEffort != nil,
               let parenRange = rawLabel.range(of: #"\s*\((Low|Medium|High|XHigh|Extra|Max)\)$"#, options: [.regularExpression, .caseInsensitive]) {
                cleanedLabel = String(rawLabel[..<parenRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                cleanedLabel = rawLabel
            }

            if labels[baseId] == nil {
                order.append(baseId)
                labels[baseId] = cleanedLabel.isEmpty ? baseId : cleanedLabel
            }
            if let eff = matchedEffort {
                effortsMap[baseId, default: []].insert(eff)
            }
        }

        return order.map { id in
            let available = effortsMap[id] ?? []
            let sortedEfforts = effortOrder.filter { available.contains($0) }
            return ModelOption(name: id, displayName: labels[id], efforts: sortedEfforts)
        }
    }
}

public final class AgentSession: @unchecked Sendable {
    public typealias ConfirmHandler = @Sendable (String) async -> Bool
    public typealias EventHandler = @Sendable (ChatEvent) -> Void

    private let req: AgentRequest
    private let transport: AgentTransport
    private let emit: EventHandler
    private let confirm: ConfirmHandler

    private let queue = DispatchQueue(label: "com.orbitdesk.agent-session")
    private var sequence = 0
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var turnContinuation: CheckedContinuation<Void, Error>?
    private var sessionId = ""
    private var turnId = ""
    private var meter = TurnMeter()
    private var streamedItemIds = Set<String>()
    private var history: [ChatMessage] = []
    private var prompting = false
    private var closed = false
    private var failureReason = ""
    private var stderrTail = ""
    private var timeoutItem: DispatchWorkItem?

    public init(
        request: AgentRequest,
        transport: AgentTransport,
        emit: @escaping EventHandler,
        confirm: @escaping ConfirmHandler
    ) {
        self.req = request
        self.transport = transport
        self.emit = emit
        self.confirm = confirm
    }

    public convenience init(
        request: AgentRequest,
        workingDirectory: String,
        knownHosts: [String],
        socket: String?,
        remoteBinaryPath: String? = nil,
        emit: @escaping EventHandler,
        confirm: @escaping ConfirmHandler
    ) throws {
        let permMode: PermissionMode = {
            if case let .send(_, _, _, mode, _, _, _) = request.action { return mode }
            return .askApproval
        }()
        let cmd = try SSHConfig.commandFor(
            target: request.target,
            knownHosts: knownHosts,
            socket: socket,
            agyDataDir: request.agyDataDir,
            remoteBinaryPath: remoteBinaryPath,
            permissionMode: permMode
        )
        let transport = ProcessAgentTransport(command: cmd, workingDirectory: workingDirectory)
        self.init(request: request, transport: transport, emit: emit, confirm: confirm)
    }

    public func run() async throws -> AgentResult {
        do {
            try transport.start(
                onStdoutLine: { [weak self] line in
                    self?.queue.async { [weak self] in self?.handleStdoutLine(line) }
                },
                onStderrText: { [weak self] text in
                    self?.queue.async { [weak self] in self?.handleStderr(text) }
                },
                onClose: { [weak self] in
                    self?.queue.async { [weak self] in
                        guard let self else { return }
                        let fallback: String
                        if !self.failureReason.isEmpty {
                            fallback = self.failureReason
                        } else if !self.stderrTail.isEmpty {
                            let detail = self.stderrTail
                                .split(whereSeparator: \.isNewline)
                                .last
                                .map { String($0.prefix(240)) } ?? ""
                            let prefix = self.req.target.isRemote ? "SSH/远端 CLI 异常退出" : "\(self.req.target.agent.cliName) 异常退出"
                            fallback = detail.isEmpty ? prefix : "\(prefix)：\(detail)"
                        } else if self.req.target.isRemote {
                            fallback = "SSH 连接结束。请检查主机信任、密钥和远端 CLI 安装与登录。"
                        } else {
                            fallback = "未能保持连接，请检查 \(self.req.target.agent.cliName) 的版本与登录状态。"
                        }
                        self.closeOnQueue(reason: fallback)
                    }
                }
            )
        } catch {
            throw CoreError("无法启动 \(req.target.agent.cliName)：\(error.localizedDescription)")
        }

        defer { close(reason: "已停止") }

        let timeout: Double = if case .readQuota = req.action { 20 } else { 90 }
        scheduleTimeout(seconds: timeout, reason: "连接超时，请检查网络与 CLI 登录状态。")
        emitEvent(.status, req.target.isRemote ? "正在连接 SSH" : "正在连接 \(req.target.agent.displayName)")

        let isCodex = req.target.agent == .codex
        let clientInfo: [String: Any] = ["name": "orbitdesk", "version": "2.0.0"]
        let initParams: [String: Any] = isCodex
            ? ["clientInfo": clientInfo]
            : ["clientInfo": clientInfo, "protocolVersion": 1, "clientCapabilities": [:]]

        let initResult = try await sendRequest(method: "initialize", params: initParams)
        if isCodex {
            sendNotification(method: "initialized", params: [:])
        }

        switch req.action {
        case let .list(cursor, archived, includeModels):
            if !isCodex {
                let caps = initResult["agentCapabilities"] as? [String: Any]
                let sessCaps = caps?["sessionCapabilities"] as? [String: Any]
                if sessCaps?["list"] == nil {
                    throw CoreError("请升级 agy 以读取会话列表。")
                }
            }
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let page: [String: Any]
            if isCodex {
                params["limit"] = 100
                params["modelProviders"] = []
                params["sortKey"] = "updated_at"
                params["archived"] = archived
                page = try await sendRequest(method: "thread/list", params: params)
            } else {
                page = try await sendRequest(method: "session/list", params: params)
            }

            var models: [ModelOption]?
            if isCodex && includeModels && cursor == nil && !archived {
                if let catalog = try? await sendRequest(method: "model/list", params: ["limit": 100]) {
                    models = AgentProtocolParser.modelOptions(from: catalog)
                }
            }

            let rawList = (isCodex ? page["data"] : page["sessions"]) as? [[String: Any]] ?? []
            let threads = rawList.map { dict -> ThreadSummary in
                var item = AgentProtocolParser.threadSummary(from: dict)
                if !isCodex {
                    item.sourceDataDir = req.agyDataDir
                }
                return item
            }
            let nextCursor = (page["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return AgentResult(models: models, threads: threads, cursor: nextCursor)

        case .readQuota:
            guard isCodex else { throw CoreError("仅支持 Codex 额度查询。") }
            let data = try await sendRequest(method: "account/rateLimits/read", params: [:])
            var result = AgentResult()
            result.quota = try QuotaGroup.codex(data)
            return result

        case .listModels:
            guard isCodex else { return AgentResult(models: []) }
            let catalog = try await sendRequest(method: "model/list", params: ["limit": 100])
            return AgentResult(models: AgentProtocolParser.modelOptions(from: catalog))

        case let .read(id, cwd):
            setSessionId(id)
            if isCodex {
                let res = try await sendRequest(method: "thread/read", params: ["threadId": id, "includeTurns": true])
                let thread = res["thread"] as? [String: Any] ?? [:]
                return AgentResult(
                    messages: AgentProtocolParser.codexMessages(from: thread),
                    thread: AgentProtocolParser.threadSummary(from: thread)
                )
            } else {
                guard !cwd.isEmpty else { throw CoreError("请选择项目目录或输入远端绝对路径。") }
                let caps = initResult["agentCapabilities"] as? [String: Any]
                if (caps?["loadSession"] as? Bool) != true {
                    throw CoreError("请升级 agy 以恢复会话。")
                }
                _ = try await sendRequest(method: "session/load", params: ["sessionId": id, "cwd": cwd, "mcpServers": []])
                return AgentResult(messages: snapshotHistory())
            }

        case let .fork(id, cwd, turn):
            if !isCodex {
                throw CoreError("当前仅支持 Codex 创建分支。")
            }
            var params: [String: Any] = [
                "threadId": id,
                "sandbox": "read-only",
                "approvalPolicy": "never"
            ]
            if !cwd.isEmpty { params["cwd"] = cwd }
            if let turn { params["lastTurnId"] = turn }
            let res = try await sendRequest(method: "thread/fork", params: params)
            let thread = res["thread"] as? [String: Any] ?? [:]
            return AgentResult(
                messages: AgentProtocolParser.codexMessages(from: thread),
                thread: AgentProtocolParser.threadSummary(from: thread)
            )

        case let .archive(id):
            guard isCodex else { throw CoreError("当前仅支持归档 Codex 会话。") }
            _ = try await sendRequest(method: "thread/archive", params: ["threadId": id])
            return AgentResult()

        case let .unarchive(id):
            guard isCodex else { throw CoreError("当前仅支持取消归档 Codex 会话。") }
            _ = try await sendRequest(method: "thread/unarchive", params: ["threadId": id])
            return AgentResult()

        case let .deleteThread(id):
            guard isCodex else { throw CoreError("当前仅支持通过 RPC 删除 Codex 会话。") }
            _ = try await sendRequest(method: "thread/delete", params: ["threadId": id])
            return AgentResult()

        case let .batchDeleteThreads(ids):
            guard isCodex else { throw CoreError("当前仅支持通过 RPC 批量删除 Codex 会话。") }
            var deleted: [String] = []
            var failures: [String: String] = [:]
            for id in ids {
                do {
                    _ = try await sendRequest(method: "thread/delete", params: ["threadId": id])
                    deleted.append(id)
                } catch {
                    failures[id] = error.localizedDescription
                }
            }
            return AgentResult(batchDelete: BatchDeleteOutcome(deletedIds: deleted, failures: failures))

        case let .renameThread(id, name):
            guard isCodex else { throw CoreError("当前仅支持重命名 Codex 会话。") }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CoreError("会话名称不能为空。") }
            _ = try await sendRequest(method: "thread/name/set", params: ["threadId": id, "name": trimmed])
            return AgentResult()

        case let .send(existingId, cwd, message, permissionMode, model, effort, attachments):
            guard !cwd.isEmpty else { throw CoreError("请选择项目目录或输入远端绝对路径。") }
            let resolvedSession: String

            if isCodex {
                let method = existingId != nil ? "thread/resume" : "thread/start"
                let (sandbox, approvalPolicy, reviewer, expectedType): (String, String, String?, String) = switch permissionMode {
                case .readOnly:
                    ("read-only", "never", nil, "readOnly")
                case .askApproval:
                    ("workspace-write", "on-request", "user", "workspaceWrite")
                case .autoApprove:
                    ("workspace-write", "on-request", "auto_review", "workspaceWrite")
                case .fullAccess:
                    ("danger-full-access", "never", nil, "dangerFullAccess")
                }
                var params: [String: Any] = [
                    "cwd": cwd,
                    "sandbox": sandbox,
                    "approvalPolicy": approvalPolicy
                ]
                if let reviewer {
                    params["approvalsReviewer"] = reviewer
                }
                if let existingId { params["threadId"] = existingId }
                let res = try await sendRequest(method: method, params: params)
                let sandboxObj = res["sandbox"] as? [String: Any]
                guard (sandboxObj?["type"] as? String) == expectedType else {
                    throw CoreError("未能启用指定的沙箱权限（期望 \(expectedType)）。")
                }
                let thread = res["thread"] as? [String: Any]
                resolvedSession = (thread?["id"] as? String) ?? ""
            } else {
                if let existingId {
                    let caps = initResult["agentCapabilities"] as? [String: Any]
                    if (caps?["loadSession"] as? Bool) != true {
                        throw CoreError("请升级 agy 以恢复会话。")
                    }
                    setSessionId(existingId)
                    _ = try await sendRequest(method: "session/load", params: ["sessionId": existingId, "cwd": cwd, "mcpServers": []])
                    resolvedSession = existingId
                } else {
                    let res = try await sendRequest(method: "session/new", params: ["cwd": cwd, "mcpServers": []])
                    resolvedSession = (res["sessionId"] as? String) ?? ""
                }
                let agyModeId: String = switch permissionMode {
                case .readOnly: "plan"
                case .askApproval: "default"
                case .autoApprove, .fullAccess: "auto"
                }
                _ = try await sendRequest(method: "session/set_mode", params: [
                    "sessionId": resolvedSession,
                    "modeId": agyModeId
                ])
                if let model, !model.isEmpty {
                    do {
                        _ = try await sendRequest(method: "session/set_config_option", params: [
                            "sessionId": resolvedSession,
                            "configId": "model",
                            "value": model
                        ])
                    } catch {
                        // Fallback for older ACP versions that only support `session/set_model`
                        let combinedId = (effort?.isEmpty == false) ? "\(model)-\(effort!)" : model
                        _ = try? await sendRequest(method: "session/set_model", params: [
                            "sessionId": resolvedSession,
                            "modelId": combinedId
                        ])
                    }
                }
                if let effort, !effort.isEmpty {
                    _ = try? await sendRequest(method: "session/set_config_option", params: [
                        "sessionId": resolvedSession,
                        "configId": "thought_level",
                        "value": effort
                    ])
                }
            }

            guard !resolvedSession.isEmpty else {
                throw CoreError("未获取会话 ID，请检查登录状态。")
            }
            setSessionId(resolvedSession)
            emitEvent(.session, resolvedSession)

            scheduleTimeout(seconds: 30 * 60, reason: "等待回复超时")
            setPrompting(true)
            emitEvent(.status, "正在思考")

            var result = AgentResult()
            if !isCodex {
                let promptBlocks = PromptAttachmentFormatter.acpPromptBlocks(userMessage: message, attachments: attachments)
                let response = try await sendRequest(method: "session/prompt", params: [
                    "sessionId": resolvedSession,
                    "prompt": promptBlocks
                ])
                if let fields = response["usage"] as? [String: Any] {
                    queue.sync { meter.record(["last": fields]) }
                }
                if (response["stopReason"] as? String) == "cancelled" {
                    throw CoreError("对话已中断")
                }
            } else {
                let codexInputs = PromptAttachmentFormatter.codexUserInputs(userMessage: message, attachments: attachments)
                var turnParams: [String: Any] = [
                    "threadId": resolvedSession,
                    "input": codexInputs
                ]
                if let model, !model.isEmpty { turnParams["model"] = model }
                if let effort, !effort.isEmpty { turnParams["effort"] = effort }
                let turnParamsJSON = Self.encodeJSON(turnParams)

                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    queue.async {
                        if self.closed {
                            cont.resume(throwing: CoreError("已停止"))
                            return
                        }
                        self.turnContinuation = cont
                    }
                    Task {
                        do {
                            let r = try await self.sendRequestRaw(method: "turn/start", paramsJSON: turnParamsJSON)
                            let tid = ((r["turn"] as? [String: Any])?["id"] as? String) ?? ""
                            self.queue.async { self.turnId = tid }
                        } catch {
                            self.queue.async {
                                self.turnContinuation?.resume(throwing: error)
                                self.turnContinuation = nil
                            }
                        }
                    }
                }
            }
            result.usage = queue.sync { meter.finish() }
            return result
        }
    }

    public func close(reason: String = "已停止") {
        queue.async {
            self.closeOnQueue(reason: reason)
        }
    }

    public func shutdown() async {
        close(reason: "已取消")
        await (transport as? ProcessAgentTransport)?.waitForExit()
    }

    /// Lists available Antigravity models via `agy models` (local or over SSH) without creating an empty ACP session.
    public static func listAgyModels(
        host: String,
        socket: String?,
        remoteBinaryPath: String? = nil
    ) async throws -> [ModelOption] {
        let executable: String
        let args: [String]
        if !host.isEmpty {
            guard let socket, !socket.isEmpty else {
                throw CoreError("请先连接远程 SSH 主机。")
            }
            let remoteCmd: String
            if let remoteBinaryPath, SSHConfig.isSafeRemoteBinaryPath(remoteBinaryPath) {
                let binDir = (remoteBinaryPath as NSString).deletingLastPathComponent
                let dirExport = SSHConfig.isSafeRemoteBinaryPath(binDir)
                    ? "export PATH=\(SSHConfig.shellSingleQuote(binDir)):\"$PATH\"; "
                    : ""
                remoteCmd = "\(dirExport)exec \(SSHConfig.shellSingleQuote(remoteBinaryPath)) models"
            } else {
                remoteCmd = SSHConfig.remotePathExport + "exec agy models"
            }
            executable = "/usr/bin/ssh"
            args = try SSHConfig.sshArgs(host: host, socket: socket) + [remoteCmd]
        } else {
            guard let localBin = SSHConfig.resolveLocalCLI(.agy) else {
                throw CoreError("找不到本机 agy CLI。")
            }
            executable = localBin
            args = ["models"]
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = SSHConfig.searchDirectories.joined(separator: ":")
                proc.environment = env
                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = FileHandle.nullDevice

                let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: timer)

                do {
                    try proc.run()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()
                    let text = String(data: data, encoding: .utf8) ?? ""
                    let models = AgentProtocolParser.agyModelOptions(fromCLIOutput: text)
                    continuation.resume(returning: models)
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Private queue-isolated helpers

    private func setSessionId(_ id: String) {
        queue.sync { self.sessionId = id }
    }

    private func setPrompting(_ value: Bool) {
        queue.sync { self.prompting = value; if value { meter.begin() } }
    }

    private func snapshotHistory() -> [ChatMessage] {
        queue.sync { self.history }
    }

    private func emitTool(_ activity: ToolActivity) {
        var event = ChatEvent(key: req.key, kind: .tool, text: activity.title)
        event.activity = activity
        emit(event)
    }

    private func emitEvent(_ kind: ChatEventKind, _ text: String) {
        guard !text.isEmpty else { return }
        emit(ChatEvent(key: req.key, kind: kind, text: text))
    }

    private func scheduleTimeout(seconds: Double, reason: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.timeoutItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.closeOnQueue(reason: reason)
            }
            self.timeoutItem = item
            self.queue.asyncAfter(deadline: .now() + seconds, execute: item)
        }
    }

    private func writeJSON(_ object: [String: Any]) {
        guard !closed else { return }
        var packet = object
        packet["jsonrpc"] = "2.0"
        guard let data = try? JSONSerialization.data(withJSONObject: packet),
              let line = String(data: data, encoding: .utf8) else { return }
        transport.writeLine(line)
    }

    private func sendNotification(method: String, params: [String: Any]) {
        let packet: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: packet),
              let line = String(data: data, encoding: .utf8) else { return }
        queue.async {
            if !self.closed { self.transport.writeLine(line) }
        }
    }

    private static func encodeJSON(_ params: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: params)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func sendRequest(method: String, params: [String: Any]) async throws -> [String: Any] {
        try await sendRequestRaw(method: method, paramsJSON: Self.encodeJSON(params))
    }

    private func sendRequestRaw(method: String, paramsJSON: String) async throws -> [String: Any] {
        let methodEncoded = (try? JSONSerialization.data(withJSONObject: [method]))
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { String($0.dropFirst().dropLast()) } ?? "\"\(method)\""

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if self.closed {
                    continuation.resume(throwing: CoreError("连接已关闭"))
                    return
                }
                self.sequence += 1
                let id = self.sequence
                self.pending[id] = continuation
                let line = "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\(methodEncoded),\"params\":\(paramsJSON)}"
                self.transport.writeLine(line)
            }
        }
    }

    private func handleStderr(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            stderrTail = (stderrTail.isEmpty ? trimmed : stderrTail + "\n" + trimmed)
            if stderrTail.count > 1600 {
                stderrTail = String(stderrTail.suffix(1600))
            }
        }
        let lower = text.lowercased()
        if req.target.isRemote {
            if lower.contains("permission denied") {
                failureReason = "SSH 认证失败，请检查密钥与 ssh-agent。"
            } else if lower.contains("host key") {
                failureReason = "SSH 主机密钥未验证或已变化，请在「终端」核对指纹。"
            } else if lower.contains("not found") && lower.contains(req.target.agent.cliName) {
                failureReason = "远端未找到 \(req.target.agent.cliName)，请检查远端 PATH。"
            }
        } else if lower.contains("authentication required") || lower.contains("not authenticated") {
            failureReason = "\(req.target.agent.displayName) 尚未登录，请先在终端登录 \(req.target.agent.cliName)。"
        }
    }

    public static func formatRPCError(
        agent: AgentKind,
        isRemote: Bool,
        code: Int?,
        message: String,
        data: Any?,
        agyDataDir: AgyDataDir = .cli
    ) -> String {
        let lower = message.lowercased()
        if agent == .agy && (lower.contains("authentication required") || lower.contains("unauthenticated") || lower.contains("not logged in")) {
            let loginCmd = agyDataDir == .desktop
                ? "agy acp --app-data-dir antigravity --login"
                : "agy acp --login"
            if isRemote {
                return "远端 Antigravity（\(agyDataDir.shortLabel)目录 ~/.gemini/\(agyDataDir.rawValue)）尚未终端授权，请在远端运行：\(loginCmd)"
            }
            return "本机 Antigravity（\(agyDataDir.shortLabel)）尚未登录授权，请在终端运行：\(loginCmd)"
        }
        if agent == .codex && lower.contains("already has an active writer") {
            return "该会话正被其他 Codex 客户端（如 ChatGPT / Codex 桌面端或终端）占用，无法删除。请先退出对应客户端或在其内关闭/删除该会话后再重试。"
        }
        if code == -32601 || lower.contains("method not found") {
            return "当前 \(agent.cliName) 版本不支持此接口（\(message)\(code.map { ", code=\($0)" } ?? "")），请尝试升级 CLI。"
        }
        var parts = [message]
        if let code {
            parts.append("[code=\(code)]")
        }
        if let dataStr = data as? String, !dataStr.isEmpty {
            parts.append(String(dataStr.prefix(160)))
        } else if let dataDict = data as? [String: Any],
                  let detail = (dataDict["detail"] as? String) ?? (dataDict["reason"] as? String) ?? (dataDict["message"] as? String),
                  !detail.isEmpty {
            parts.append(String(detail.prefix(160)))
        }
        return parts.joined(separator: " ")
    }

    private func handleStdoutLine(_ line: String) {
        guard !closed,
              let data = line.data(using: .utf8),
              let packet = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }

        let id = packet["id"]
        let method = packet["method"] as? String
        let params = packet["params"] as? [String: Any] ?? [:]

        // Incoming permission/approval request from agent CLI
        if let id, let method {
            handleIncomingRequest(id: id, method: method, params: params)
            return
        }

        // Response to an outgoing request
        if let intId = id as? Int {
            guard let continuation = pending.removeValue(forKey: intId) else { return }
            if let errorObj = packet["error"] as? [String: Any] {
                let rawMsg = (errorObj["message"] as? String) ?? "请求失败"
                let code = errorObj["code"] as? Int
                let formatted = Self.formatRPCError(
                    agent: req.target.agent,
                    isRemote: req.target.isRemote,
                    code: code,
                    message: rawMsg,
                    data: errorObj["data"],
                    agyDataDir: req.agyDataDir
                )
                continuation.resume(throwing: CoreError(formatted))
            } else {
                let result = packet["result"] as? [String: Any] ?? [:]
                continuation.resume(returning: result)
            }
            return
        }

        // Notification
        guard let method else { return }
        if req.target.agent == .agy {
            guard method == "session/update",
                  (params["sessionId"] as? String) == sessionId,
                  let update = params["update"] as? [String: Any],
                  let kind = update["sessionUpdate"] as? String else { return }

            if kind == "tool_call" || kind == "tool_call_update" {
                let activity = ToolActivity.acp(update)
                if prompting {
                    if let key = activity.key {
                        if kind == "tool_call" { meter.tool(key, started: true) }
                        if [.completed, .failed, .cancelled].contains(activity.state) { meter.tool(key, started: false) }
                    }
                    emitTool(activity)
                } else { history.recordTool(activity) }
                return
            }
            guard let content = update["content"] as? [String: Any],
                  (content["type"] as? String) == "text",
                  let text = content["text"] as? String else { return }
            let role: ChatMessage.Role? = kind == "agent_message_chunk" ? .assistant
                : kind == "user_message_chunk" ? .user : nil
            guard let role else { return }

            if prompting {
                if role == .assistant { emitEvent(.chunk, text) }
            } else if case .read = req.action {
                if var last = history.last, last.role == role {
                    last.text += text
                    history[history.count - 1] = last
                } else {
                    history.append(ChatMessage(role: role, text: text))
                }
            }
            return
        }

        // Codex notifications
        guard (params["threadId"] as? String) == sessionId, turnContinuation != nil else { return }
        switch method {
        case "thread/tokenUsage/updated":
            guard let fields = params["tokenUsage"] as? [String: Any],
                  turnId.isEmpty || params["turnId"] as? String == turnId else { return }
            meter.record(fields)
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String, !delta.isEmpty {
                if let itemId = params["itemId"] as? String {
                    streamedItemIds.insert(itemId)
                }
                emitEvent(.chunk, delta)
            }
        case "item/completed":
            guard let item = params["item"] as? [String: Any],
                  let type = item["type"] as? String else { return }
            if let key = item["id"] as? String { meter.tool(key, started: false) }
            if type == "agentMessage" {
                let itemId = (item["id"] as? String) ?? ""
                if !streamedItemIds.contains(itemId), let text = item["text"] as? String {
                    emitEvent(.chunk, text)
                }
            } else if type == "fileChange", let changes = item["changes"] as? [[String: Any]] {
                for change in changes {
                    if let path = change["path"] as? String, !path.isEmpty {
                        emitEvent(.file, path)
                    }
                }
            } else if let activity = ToolActivity.codex(item) {
                emitTool(activity)
            }
        case "item/started":
            if let item = params["item"] as? [String: Any],
               let activity = ToolActivity.codex(item, started: true) {
                if let key = activity.key { meter.tool(key, started: true) }
                emitTool(activity)
            }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any]
            let status = turn?["status"] as? String
            let cont = turnContinuation
            turnContinuation = nil
            if status == "completed" {
                cont?.resume(returning: ())
            } else {
                let errMsg = ((turn?["error"] as? [String: Any])?["message"] as? String) ?? "本轮对话已中断"
                cont?.resume(throwing: CoreError(errMsg))
            }
        default:
            break
        }
    }

    private func handleIncomingRequest(id: Any, method: String, params: [String: Any]) {
        let activeMode: PermissionMode? = {
            if case let .send(_, _, _, mode, _, _, _) = req.action, prompting {
                return mode
            }
            return nil
        }()

        // Capture JSON-safe id value (Int or String)
        let safeId: AnySendableID = (id as? Int).map(AnySendableID.int)
            ?? (id as? String).map(AnySendableID.string)
            ?? .int(0)

        if method == "session/request_permission" {
            let options = params["options"] as? [[String: Any]] ?? []
            let allowOnce = options.first { ($0["kind"] as? String) == "allow_once" }
                ?? options.first { ($0["kind"] as? String) == "allow_always" }
            let optionId = allowOnce?["optionId"] as? String
            let title = (params["toolCall"] as? [String: Any])?["title"] as? String
            guard let activeMode, activeMode.allowsEditing, let optionId else {
                writeJSON(["id": safeId.rawValue, "result": ["outcome": ["outcome": "cancelled"]]])
                return
            }
            if activeMode == .fullAccess {
                writeJSON(["id": safeId.rawValue, "result": ["outcome": ["outcome": "selected", "optionId": optionId]]])
                return
            }
            guard let title, !title.isEmpty else {
                writeJSON(["id": safeId.rawValue, "result": ["outcome": ["outcome": "cancelled"]]])
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let approved = await self.confirm(title)
                self.queue.async {
                    let outcome: [String: Any] = approved
                        ? ["outcome": "selected", "optionId": optionId]
                        : ["outcome": "cancelled"]
                    self.writeJSON(["id": safeId.rawValue, "result": ["outcome": outcome]])
                }
            }
        } else if method == "item/commandExecution/requestApproval" || method == "item/fileChange/requestApproval" {
            let parts = [params["cwd"] as? String, params["command"] as? String, params["reason"] as? String]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            let detail = parts.joined(separator: "\n")
            guard let activeMode, activeMode.allowsEditing else {
                writeJSON(["id": safeId.rawValue, "result": ["decision": "decline"]])
                return
            }
            if activeMode == .fullAccess {
                writeJSON(["id": safeId.rawValue, "result": ["decision": "accept"]])
                return
            }
            guard !detail.isEmpty else {
                writeJSON(["id": safeId.rawValue, "result": ["decision": "decline"]])
                return
            }
            Task { [weak self] in
                guard let self else { return }
                let approved = await self.confirm(detail)
                self.queue.async {
                    self.writeJSON(["id": safeId.rawValue, "result": ["decision": approved ? "accept" : "decline"]])
                }
            }
        } else {
            writeJSON(["id": safeId.rawValue, "error": ["code": -32601, "message": "Unsupported client request"]])
        }
    }

    private func closeOnQueue(reason: String) {
        if closed { return }
        if prompting && reason == "已取消" {
            if req.target.agent == .agy {
                writeJSON(["method": "session/cancel", "params": ["sessionId": sessionId]])
            } else if !turnId.isEmpty {
                sequence += 1
                writeJSON([
                    "id": sequence,
                    "method": "turn/interrupt",
                    "params": ["threadId": sessionId, "turnId": turnId]
                ])
            }
        }
        closed = true
        timeoutItem?.cancel()
        timeoutItem = nil
        let err = CoreError(reason)
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        pending.removeAll()
        turnContinuation?.resume(throwing: err)
        turnContinuation = nil
        transport.closeGracefully()
    }
}

private enum AnySendableID: Sendable {
    case int(Int)
    case string(String)

    var rawValue: Any {
        switch self {
        case .int(let v): v
        case .string(let v): v
        }
    }
}
