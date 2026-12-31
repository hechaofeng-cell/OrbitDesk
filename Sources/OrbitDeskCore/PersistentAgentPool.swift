import Foundation

/// Warm, long-lived JSON-RPC client pool for fast metadata/control requests (`list`, `listModels`, `read`,
/// `fork`, `archive`, `unarchive`, `deleteThread`, `batchDeleteThreads`, `renameThread`) across local and SSH targets.
/// Streaming `.send` turns remain on dedicated `AgentSession` instances so cancellation never tears down the shared pool.
public actor PersistentAgentPool {
    public struct PoolKey: Hashable, Sendable {
        public let target: AgentTarget
        public let agyDataDir: AgyDataDir

        public init(target: AgentTarget, agyDataDir: AgyDataDir = .cli) {
            self.target = target
            self.agyDataDir = target.agent == .agy ? agyDataDir : .cli
        }
    }

    public typealias TransportFactory = @Sendable (
        _ key: PoolKey,
        _ workingDirectory: String,
        _ knownHosts: [String],
        _ socket: String?,
        _ remoteBinaryPath: String?
    ) throws -> AgentTransport

    private final class PooledConnection: @unchecked Sendable {
        let key: PoolKey
        private let transport: AgentTransport
        private let queue = DispatchQueue(label: "com.orbitdesk.pooled-rpc")

        private var sequence = 0
        private var pending: [Int: (continuation: CheckedContinuation<[String: Any], Error>, timeout: DispatchWorkItem)] = [:]
        private var initialized = false
        private var agentCapabilities: [String: Any] = [:]
        private var replaySessionId: String?
        private var replayHistory: [ChatMessage] = []
        private var closed = false
        private var failureReason = ""
        private var stderrTail = ""
        private var lastUsedAt = Date()

        init(key: PoolKey, transport: AgentTransport) {
            self.key = key
            self.transport = transport
        }

        var isClosed: Bool {
            queue.sync { closed }
        }

        var idleDuration: TimeInterval {
            queue.sync { Date().timeIntervalSince(lastUsedAt) }
        }

        func touch() {
            queue.sync { lastUsedAt = Date() }
        }

        func startAndInitialize() async throws {
            let alreadyInit = queue.sync { initialized && !closed }
            if alreadyInit { return }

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
                        let msg = self.closeReasonFallback()
                        self.closeOnQueue(reason: msg)
                    }
                }
            )

            let isCodex = key.target.agent == .codex
            let clientInfo: [String: Any] = ["name": "orbitdesk", "version": "2.0.0"]
            let initParams: [String: Any] = isCodex
                ? ["clientInfo": clientInfo]
                : ["clientInfo": clientInfo, "protocolVersion": 1, "clientCapabilities": [:]]

            let initResult = try await sendRequest(method: "initialize", params: initParams, timeoutSeconds: 45, closeOnCancel: true)
            if isCodex {
                sendNotification(method: "initialized", params: [:])
            }
            let caps = (initResult["agentCapabilities"] as? [String: Any]) ?? [:]
            let capsJSON = Self.encodeJSON(caps)
            queue.sync {
                self.initialized = true
                self.lastUsedAt = Date()
                if let d = capsJSON.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    self.agentCapabilities = parsed
                }
            }
        }

        func execute(action: AgentAction) async throws -> AgentResult {
            touch()
            defer { touch() }

            let isCodex = key.target.agent == .codex
            switch action {
            case let .list(cursor, archived, includeModels):
                if !isCodex {
                    let hasList = queue.sync {
                        let sessCaps = self.agentCapabilities["sessionCapabilities"] as? [String: Any]
                        return sessCaps?["list"] != nil
                    }
                    if !hasList {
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
                    page = try await sendRequest(method: "thread/list", params: params, timeoutSeconds: 45)
                } else {
                    page = try await sendRequest(method: "session/list", params: params, timeoutSeconds: 60)
                }

                var models: [ModelOption]?
                if isCodex && includeModels && cursor == nil && !archived {
                    if let catalog = try? await sendRequest(method: "model/list", params: ["limit": 100], timeoutSeconds: 20) {
                        models = AgentProtocolParser.modelOptions(from: catalog)
                    }
                }

                let rawList = (isCodex ? page["data"] : page["sessions"]) as? [[String: Any]] ?? []
                let dataDir = key.agyDataDir
                let threads = rawList.map { dict -> ThreadSummary in
                    var item = AgentProtocolParser.threadSummary(from: dict)
                    if !isCodex {
                        item.sourceDataDir = dataDir
                    }
                    return item
                }
                let nextCursor = (page["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return AgentResult(models: models, threads: threads, cursor: nextCursor)

            case .readQuota:
                guard isCodex else { throw CoreError("仅支持 Codex 额度查询。") }
                let data = try await sendRequest(method: "account/rateLimits/read", params: [:], timeoutSeconds: 20)
                var result = AgentResult()
                result.quota = try QuotaGroup.codex(data)
                return result

            case .listModels:
                guard isCodex else { return AgentResult(models: []) }
                let catalog = try await sendRequest(method: "model/list", params: ["limit": 100], timeoutSeconds: 25)
                return AgentResult(models: AgentProtocolParser.modelOptions(from: catalog))

            case let .read(id, cwd):
                if isCodex {
                    let res = try await sendRequest(method: "thread/read", params: ["threadId": id, "includeTurns": true], timeoutSeconds: 45)
                    let thread = res["thread"] as? [String: Any] ?? [:]
                    return AgentResult(
                        messages: AgentProtocolParser.codexMessages(from: thread),
                        thread: AgentProtocolParser.threadSummary(from: thread)
                    )
                } else {
                    guard !cwd.isEmpty else { throw CoreError("请选择项目目录或输入远端绝对路径。") }
                    let canLoad = queue.sync { (self.agentCapabilities["loadSession"] as? Bool) == true }
                    guard canLoad else { throw CoreError("请升级 agy 以恢复会话。") }
                    queue.sync {
                        self.replaySessionId = id
                        self.replayHistory = []
                    }
                    defer {
                        queue.sync {
                            self.replaySessionId = nil
                            self.replayHistory = []
                        }
                    }
                    _ = try await sendRequest(method: "session/load", params: ["sessionId": id, "cwd": cwd, "mcpServers": []], timeoutSeconds: 60, closeOnCancel: true)
                    let msgs = queue.sync { self.replayHistory }
                    return AgentResult(messages: msgs)
                }

            case let .fork(id, cwd, turn):
                guard isCodex else { throw CoreError("当前仅支持 Codex 创建分支。") }
                var params: [String: Any] = [
                    "threadId": id,
                    "sandbox": "read-only",
                    "approvalPolicy": "never"
                ]
                if !cwd.isEmpty { params["cwd"] = cwd }
                if let turn { params["lastTurnId"] = turn }
                let res = try await sendRequest(method: "thread/fork", params: params, timeoutSeconds: 45)
                let thread = res["thread"] as? [String: Any] ?? [:]
                return AgentResult(
                    messages: AgentProtocolParser.codexMessages(from: thread),
                    thread: AgentProtocolParser.threadSummary(from: thread)
                )

            case let .archive(id):
                guard isCodex else { throw CoreError("当前仅支持归档 Codex 会话。") }
                _ = try await sendRequest(method: "thread/archive", params: ["threadId": id], timeoutSeconds: 30)
                return AgentResult()

            case let .unarchive(id):
                guard isCodex else { throw CoreError("当前仅支持取消归档 Codex 会话。") }
                _ = try await sendRequest(method: "thread/unarchive", params: ["threadId": id], timeoutSeconds: 30)
                return AgentResult()

            case let .deleteThread(id):
                guard isCodex else { throw CoreError("当前仅支持通过 RPC 删除 Codex 会话。") }
                _ = try await sendRequest(method: "thread/delete", params: ["threadId": id], timeoutSeconds: 30)
                return AgentResult()

            case let .batchDeleteThreads(ids):
                guard isCodex else { throw CoreError("当前仅支持通过 RPC 批量删除 Codex 会话。") }
                var deleted: [String] = []
                var failures: [String: String] = [:]
                for id in ids {
                    do {
                        _ = try await sendRequest(method: "thread/delete", params: ["threadId": id], timeoutSeconds: 30)
                        deleted.append(id)
                    } catch {
                        failures[id] = error.localizedDescription
                        if isClosed {
                            // Transport died mid-batch; abort remaining so caller can retry or report clearly
                            for rem in ids where !deleted.contains(rem) && failures[rem] == nil {
                                failures[rem] = error.localizedDescription
                            }
                            break
                        }
                    }
                }
                return AgentResult(batchDelete: BatchDeleteOutcome(deletedIds: deleted, failures: failures))

            case let .renameThread(id, name):
                guard isCodex else { throw CoreError("当前仅支持重命名 Codex 会话。") }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CoreError("会话名称不能为空。") }
                _ = try await sendRequest(method: "thread/name/set", params: ["threadId": id, "name": trimmed], timeoutSeconds: 30)
                return AgentResult()

            case .send:
                throw CoreError("流式对话请求请使用独立 AgentSession。")
            }
        }

        func shutdown() async {
            close(reason: "应用退出")
            await (transport as? ProcessAgentTransport)?.waitForExit()
        }

        func close(reason: String = "连接已关闭") {
            queue.async {
                self.closeOnQueue(reason: reason)
            }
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

        private final class CancelState: @unchecked Sendable {
            private let lock = NSLock()
            private var requestId: Int?
            private var cancelled = false

            func register(_ id: Int) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if cancelled { return false }
                requestId = id
                return true
            }

            func cancel() -> Int? {
                lock.lock()
                defer { lock.unlock() }
                cancelled = true
                return requestId
            }
        }

        private func cancelPendingRequest(id: Int, closeConnection: Bool) {
            guard let entry = pending.removeValue(forKey: id) else { return }
            entry.timeout.cancel()
            entry.continuation.resume(throwing: CancellationError())
            if closeConnection {
                closeOnQueue(reason: "已取消")
            }
        }

        private func sendRequest(
            method: String,
            params: [String: Any],
            timeoutSeconds: Double,
            closeOnCancel: Bool = false
        ) async throws -> [String: Any] {
            let paramsJSON = Self.encodeJSON(params)
            let methodEncoded = (try? JSONSerialization.data(withJSONObject: [method]))
                .flatMap { String(data: $0, encoding: .utf8) }
                .map { String($0.dropFirst().dropLast()) } ?? "\"\(method)\""
            let cancelState = CancelState()

            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async { [weak self] in
                        guard let self else {
                            continuation.resume(throwing: TransportClosedError("连接已释放"))
                            return
                        }
                        if self.closed {
                            continuation.resume(throwing: TransportClosedError(self.closeReasonFallback()))
                            return
                        }
                        self.sequence += 1
                        let id = self.sequence
                        guard cancelState.register(id) else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        let timeoutWork = DispatchWorkItem { [weak self] in
                            guard let self, let entry = self.pending.removeValue(forKey: id) else { return }
                            entry.continuation.resume(throwing: CoreError("请求 \(method) 超时（\(Int(timeoutSeconds))s），请检查网络或 CLI 状态。"))
                            self.closeOnQueue(reason: "请求超时")
                        }
                        self.pending[id] = (continuation: continuation, timeout: timeoutWork)
                        let line = "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\(methodEncoded),\"params\":\(paramsJSON)}"
                        self.transport.writeLine(line)
                        self.queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)
                    }
                }
            } onCancel: { [weak self] in
                guard let id = cancelState.cancel() else { return }
                self?.queue.async { [weak self] in
                    self?.cancelPendingRequest(id: id, closeConnection: closeOnCancel)
                }
            }
        }

        private func handleStderr(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                stderrTail = stderrTail.isEmpty ? trimmed : (stderrTail + "\n" + trimmed)
                if stderrTail.count > 1600 {
                    stderrTail = String(stderrTail.suffix(1600))
                }
            }
            let lower = text.lowercased()
            if key.target.isRemote {
                if lower.contains("permission denied") {
                    failureReason = "SSH 认证失败，请检查密钥与 ssh-agent。"
                } else if lower.contains("host key") {
                    failureReason = "SSH 主机密钥未验证或已变化，请在「终端」核对指纹。"
                } else if lower.contains("not found") && lower.contains(key.target.agent.cliName) {
                    failureReason = "远端未找到 \(key.target.agent.cliName)，请检查远端 PATH。"
                }
            } else if lower.contains("authentication required") || lower.contains("not authenticated") {
                failureReason = "\(key.target.agent.displayName) 尚未登录，请先在终端登录 \(key.target.agent.cliName)。"
            }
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

            // Decline any unexpected server-initiated requests on metadata pool connections
            if let id, method != nil {
                var resp: [String: Any] = ["jsonrpc": "2.0", "id": id]
                resp["error"] = ["code": -32601, "message": "Unsupported on pooled metadata connection"]
                if let d = try? JSONSerialization.data(withJSONObject: resp),
                   let s = String(data: d, encoding: .utf8) {
                    transport.writeLine(s)
                }
                return
            }

            if let intId = id as? Int {
                guard let entry = pending.removeValue(forKey: intId) else { return }
                entry.timeout.cancel()
                if let errorObj = packet["error"] as? [String: Any] {
                    let rawMsg = (errorObj["message"] as? String) ?? "请求失败"
                    let code = errorObj["code"] as? Int
                    let formatted = AgentSession.formatRPCError(
                        agent: key.target.agent,
                        isRemote: key.target.isRemote,
                        code: code,
                        message: rawMsg,
                        data: errorObj["data"],
                        agyDataDir: key.agyDataDir
                    )
                    entry.continuation.resume(throwing: CoreError(formatted))
                } else {
                    let result = packet["result"] as? [String: Any] ?? [:]
                    entry.continuation.resume(returning: result)
                }
                return
            }

            // Capture Antigravity session/load replay updates
            if key.target.agent == .agy,
               method == "session/update",
               let activeReplay = replaySessionId,
               (params["sessionId"] as? String) == activeReplay,
               let update = params["update"] as? [String: Any],
               let kind = update["sessionUpdate"] as? String {
                if kind == "tool_call" || kind == "tool_call_update" {
                    replayHistory.recordTool(ToolActivity.acp(update))
                    return
                }
                guard let content = update["content"] as? [String: Any],
                      (content["type"] as? String) == "text",
                      let text = content["text"] as? String else { return }
                let role: ChatMessage.Role? = kind == "agent_message_chunk" ? .assistant
                    : kind == "user_message_chunk" ? .user : nil
                guard let role else { return }
                if var last = replayHistory.last, last.role == role {
                    last.text += text
                    replayHistory[replayHistory.count - 1] = last
                } else {
                    replayHistory.append(ChatMessage(role: role, text: text))
                }
            }
        }

        private func closeReasonFallback() -> String {
            if !failureReason.isEmpty { return failureReason }
            if !stderrTail.isEmpty {
                let detail = stderrTail.split(whereSeparator: \.isNewline).last.map { String($0.prefix(240)) } ?? ""
                let prefix = key.target.isRemote ? "SSH/远端 CLI 异常退出" : "\(key.target.agent.cliName) 异常退出"
                return detail.isEmpty ? prefix : "\(prefix)：\(detail)"
            }
            return key.target.isRemote
                ? "SSH 连接已断开，请检查网络与远端 CLI 状态。"
                : "连接已关闭，请检查 \(key.target.agent.cliName) 的安装与登录状态。"
        }

        private func closeOnQueue(reason: String) {
            if closed { return }
            closed = true
            let err = TransportClosedError(reason)
            for (_, entry) in pending {
                entry.timeout.cancel()
                entry.continuation.resume(throwing: err)
            }
            pending.removeAll()
            transport.closeGracefully()
        }
    }

    private struct TransportClosedError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private let idleTimeout: TimeInterval
    private let transportFactory: TransportFactory
    private var connections: [PoolKey: PooledConnection] = [:]
    private var lockedKeys: Set<PoolKey> = []
    private var waiters: [PoolKey: [(id: UUID, continuation: CheckedContinuation<Void, Error>)]] = [:]
    private var reaperTask: Task<Void, Never>?

    public init(
        idleTimeout: TimeInterval = 240,
        transportFactory: TransportFactory? = nil
    ) {
        self.idleTimeout = idleTimeout
        self.transportFactory = transportFactory ?? { key, workDir, knownHosts, socket, remoteBin in
            let cmd = try SSHConfig.commandFor(
                target: key.target,
                knownHosts: knownHosts,
                socket: socket,
                agyDataDir: key.agyDataDir,
                remoteBinaryPath: remoteBin
            )
            return ProcessAgentTransport(command: cmd, workingDirectory: workDir)
        }
    }

    /// Executes a metadata/control `AgentAction` on a warm pooled client, serializing per `(target, agyDataDir)`
    /// and transparently reconnecting once if a previously idle client had closed.
    public func execute(
        request: AgentRequest,
        workingDirectory: String,
        knownHosts: [String],
        socket: String?,
        remoteBinaryPath: String? = nil
    ) async throws -> AgentResult {
        let key = PoolKey(target: request.target, agyDataDir: request.agyDataDir)
        scheduleReaperIfNeeded()

        try await acquireLock(for: key)
        defer { releaseLock(for: key) }

        do {
            return try await runOnce(
                key: key,
                action: request.action,
                workingDirectory: workingDirectory,
                knownHosts: knownHosts,
                socket: socket,
                remoteBinaryPath: remoteBinaryPath
            )
        } catch is TransportClosedError {
            try Task.checkCancellation()
            // Reconnect once transparently if a warm connection went stale
            evict(key: key, reason: "重连刷新")
            do {
                return try await runOnce(
                    key: key,
                    action: request.action,
                    workingDirectory: workingDirectory,
                    knownHosts: knownHosts,
                    socket: socket,
                    remoteBinaryPath: remoteBinaryPath
                )
            } catch let closedErr as TransportClosedError {
                throw CoreError(closedErr.message)
            }
        }
    }

    private func runOnce(
        key: PoolKey,
        action: AgentAction,
        workingDirectory: String,
        knownHosts: [String],
        socket: String?,
        remoteBinaryPath: String?
    ) async throws -> AgentResult {
        let conn: PooledConnection
        if let existing = connections[key], !existing.isClosed {
            conn = existing
        } else {
            let transport = try transportFactory(key, workingDirectory, knownHosts, socket, remoteBinaryPath)
            let created = PooledConnection(key: key, transport: transport)
            connections[key] = created
            conn = created
        }

        do {
            do {
                try await conn.startAndInitialize()
            } catch {
                if connections[key] === conn { connections.removeValue(forKey: key) }
                conn.close(reason: "初始化失败")
                throw error
            }
            return try await conn.execute(action: action)
        } catch {
            if conn.isClosed || error is TransportClosedError {
                if connections[key] === conn {
                    connections.removeValue(forKey: key)
                }
            }
            throw error
        }
    }

    public func evict(key: PoolKey, reason: String = "已释放") {
        if let existing = connections.removeValue(forKey: key) {
            existing.close(reason: reason)
        }
    }

    public func invalidate(host: String) {
        let matching = connections.keys.filter { $0.target.host == host }
        for key in matching {
            evict(key: key, reason: "SSH 主机已断开")
        }
    }

    public func closeAll() async {
        reaperTask?.cancel()
        reaperTask = nil
        let all = Array(connections.values)
        connections.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for conn in all { group.addTask { await conn.shutdown() } }
        }
    }

    public func activeConnectionCount() -> Int {
        connections.values.filter { !$0.isClosed }.count
    }

    private func acquireLock(for key: PoolKey) async throws {
        try Task.checkCancellation()
        if !lockedKeys.contains(key) {
            lockedKeys.insert(key)
            return
        }
        let waiterId = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !self.lockedKeys.contains(key) {
                    self.lockedKeys.insert(key)
                    cont.resume()
                    return
                }
                self.waiters[key, default: []].append((id: waiterId, continuation: cont))
            }
        } onCancel: {
            Task { await self.cancelWaiter(for: key, id: waiterId) }
        }
    }

    private func cancelWaiter(for key: PoolKey, id: UUID) {
        guard var queue = waiters[key],
              let idx = queue.firstIndex(where: { $0.id == id }) else { return }
        let entry = queue.remove(at: idx)
        if queue.isEmpty {
            waiters.removeValue(forKey: key)
        } else {
            waiters[key] = queue
        }
        entry.continuation.resume(throwing: CancellationError())
    }

    private func releaseLock(for key: PoolKey) {
        if var queue = waiters[key], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                waiters.removeValue(forKey: key)
            } else {
                waiters[key] = queue
            }
            next.continuation.resume()
        } else {
            lockedKeys.remove(key)
        }
    }

    private func scheduleReaperIfNeeded() {
        guard reaperTask == nil else { return }
        let timeout = idleTimeout
        reaperTask = Task { [weak self] in
            let intervalNs = UInt64(max(10, min(60, timeout / 2)) * 1_000_000_000)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                guard let self, !Task.isCancelled else { break }
                await self.reapIdleConnections()
            }
        }
    }

    private func reapIdleConnections() {
        let staleKeys = connections.compactMap { key, conn -> PoolKey? in
            guard !lockedKeys.contains(key) else { return nil }
            return (conn.isClosed || conn.idleDuration >= idleTimeout) ? key : nil
        }
        for key in staleKeys {
            evict(key: key, reason: "空闲超时自动回收")
        }
        if connections.isEmpty {
            reaperTask?.cancel()
            reaperTask = nil
        }
    }
}
