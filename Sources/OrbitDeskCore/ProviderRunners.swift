import Foundation

/// Central provider registry dispatching any `AgentProfile` to its concrete `AgentProviderAdapter`.
public final class AgentProviderRegistry: @unchecked Sendable {
    public static let shared = AgentProviderRegistry()

    private let lock = NSLock()
    private var adapters: [AgentProtocolKind: AgentProviderAdapter]

    public init() {
        self.adapters = [
            .codex: BuiltInAgentAdapter(kind: .codex),
            .agy: BuiltInAgentAdapter(kind: .agy),
            .openAICompatible: OpenAICompatibleAdapter(),
            .genericACP: GenericACPAdapter(),
            .commandCLI: CommandCLIAdapter()
        ]
    }

    public func register(_ adapter: AgentProviderAdapter) {
        lock.lock()
        adapters[adapter.protocolKind] = adapter
        lock.unlock()
    }

    public func adapter(for kind: AgentProtocolKind) -> AgentProviderAdapter? {
        lock.lock()
        defer { lock.unlock() }
        return adapters[kind]
    }

    public func capabilities(for profile: AgentProfile) -> AgentCapabilities {
        adapter(for: profile.protocolKind)?.capabilities(for: profile) ?? AgentCapabilities()
    }

    public func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult {
        guard let adapter = adapter(for: request.profile.protocolKind) else {
            throw CoreError("未注册协议适配器：\(request.profile.protocolKind.displayName)")
        }
        return try await adapter.runTurn(request, onEvent: onEvent, onConfirm: onConfirm)
    }
}

// MARK: - Built-in Codex & Antigravity Adapter

public struct BuiltInAgentAdapter: AgentProviderAdapter {
    private let kind: AgentKind

    public init(kind: AgentKind) {
        self.kind = kind
    }

    public var protocolKind: AgentProtocolKind {
        kind == .codex ? .codex : .agy
    }

    public func capabilities(for profile: AgentProfile) -> AgentCapabilities {
        switch kind {
        case .codex:
            AgentCapabilities(
                supportsHistory: true,
                supportsFork: true,
                supportsDelete: true,
                supportsProjectEdit: true,
                supportsSSH: true,
                supportsStreaming: true
            )
        case .agy:
            AgentCapabilities(
                supportsHistory: true,
                supportsFork: false,
                supportsDelete: true,
                supportsProjectEdit: true,
                supportsSSH: true,
                supportsStreaming: true
            )
        }
    }

    public func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult {
        let target = AgentTarget(agent: kind, host: request.host)
        let req = AgentRequest(
            key: request.key,
            target: target,
            action: .send(
                id: request.existingSessionId,
                cwd: request.cwd,
                message: request.prompt,
                permissionMode: request.permissionMode,
                model: request.modelOverride,
                effort: request.effort,
                attachments: request.attachments
            ),
            agyDataDir: request.agyDataDir
        )

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var sessionId: String?
            var buffer = ""
            func setSession(_ id: String) { lock.lock(); sessionId = id; lock.unlock() }
            func append(_ chunk: String) { lock.lock(); buffer += chunk; lock.unlock() }
            func snapshot() -> (String?, String) { lock.lock(); defer { lock.unlock() }; return (sessionId, buffer) }
        }
        let collector = Collector()
        collector.setSession(request.existingSessionId ?? "")

        let knownHosts = request.host.isEmpty ? [] : [request.host]
        let session = try AgentSession(
            request: req,
            workingDirectory: request.workingDirectory,
            knownHosts: knownHosts,
            socket: request.socket,
            remoteBinaryPath: request.remoteBinaryPath,
            emit: { event in
                switch event.kind {
                case .status:
                    onEvent(.status(event.text))
                case .session:
                    collector.setSession(event.text)
                    onEvent(.session(event.text))
                case .chunk:
                    collector.append(event.text)
                    onEvent(.chunk(event.text))
                case .tool:
                    onEvent(.tool(event.text))
                case .file:
                    onEvent(.file(event.text))
                }
            },
            confirm: onConfirm
        )

        return try await withTaskCancellationHandler {
            _ = try await session.run()
            let (sid, fullText) = collector.snapshot()
            let resolvedSid = (sid?.isEmpty == false) ? sid : request.existingSessionId
            return ProviderTurnResult(sessionId: resolvedSid, fullText: fullText)
        } onCancel: {
            session.close(reason: "已取消")
        }
    }
}

// MARK: - OpenAI-Compatible HTTP API Adapter (Ollama, DeepSeek, OpenRouter, vLLM, etc.)

public struct OpenAICompatibleAdapter: AgentProviderAdapter {
    public init() {}

    public var protocolKind: AgentProtocolKind { .openAICompatible }

    public func capabilities(for profile: AgentProfile) -> AgentCapabilities {
        AgentCapabilities(
            supportsHistory: false,
            supportsFork: false,
            supportsDelete: false,
            supportsProjectEdit: false,
            supportsSSH: true,
            supportsStreaming: true
        )
    }

    public func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult {
        let rawBase = request.profile.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty else {
            throw CoreError("请先在「设置 → 智能体与插件」配置 \(request.profile.name) 的 Base URL。")
        }
        let endpointStr = rawBase.hasSuffix("/chat/completions")
            ? rawBase
            : (rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions")
        guard let url = URL(string: endpointStr),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw CoreError("无效的 API 地址：\(endpointStr)")
        }

        let model = (request.modelOverride?.isEmpty == false ? request.modelOverride : nil)
            ?? request.profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw CoreError("请先为 \(request.profile.name) 指定模型名称（如 qwen2.5-coder:14b）。")
        }

        var urlReq = URLRequest(url: url)
        urlReq.httpMethod = "POST"
        urlReq.timeoutInterval = 180
        urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let directKey = request.profile.apiKeyDirect.trimmingCharacters(in: .whitespacesAndNewlines)
        let envKeyName = request.profile.apiKeyEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        let envKey = envKeyName.isEmpty ? "" : (ProcessInfo.processInfo.environment[envKeyName] ?? "")
        let resolvedKey = !directKey.isEmpty ? directKey : envKey
        if !resolvedKey.isEmpty {
            urlReq.setValue("Bearer \(resolvedKey)", forHTTPHeaderField: "Authorization")
        }

        var messages: [[String: Any]] = []
        if !request.profile.roleHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.append(["role": "system", "content": request.profile.roleHint])
        }
        messages.append([
            "role": "user",
            "content": PromptAttachmentFormatter.openAIUserContent(userMessage: request.prompt, attachments: request.attachments)
        ])

        let body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages
        ]
        urlReq.httpBody = try JSONSerialization.data(withJSONObject: body)

        onEvent(.status("正在请求 \(model)"))
        let (bytes, response) = try await URLSession.shared.bytes(for: urlReq)
        guard let http = response as? HTTPURLResponse else {
            throw CoreError("API 响应异常。")
        }
        guard (200..<300).contains(http.statusCode) else {
            var errText = ""
            for try await line in bytes.lines {
                errText += line + "\n"
                if errText.count > 400 { break }
            }
            let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CoreError("API 返回 HTTP \(http.statusCode)\(detail.isEmpty ? "" : "：\(detail.prefix(240))")")
        }

        onEvent(.status("正在回复"))
        var fullText = ""
        var nonSSELines: [String] = []

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("data:") {
                let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                if let delta = Self.extractDeltaText(fromJSONLine: payload), !delta.isEmpty {
                    fullText += delta
                    onEvent(.chunk(delta))
                }
            } else {
                nonSSELines.append(trimmed)
            }
        }

        // Fallback if server ignored `stream: true` and returned a single JSON payload
        if fullText.isEmpty && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            if let fallback = Self.extractNonStreamText(fromJSON: joined), !fallback.isEmpty {
                fullText = fallback
                onEvent(.chunk(fallback))
            }
        }

        return ProviderTurnResult(sessionId: nil, fullText: fullText)
    }

    public static func extractDeltaText(fromJSONLine jsonString: String) -> String? {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            return nil
        }
        if let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String {
            return content
        }
        if let msg = first["message"] as? [String: Any], let content = msg["content"] as? String {
            return content
        }
        return nil
    }

    public static func extractNonStreamText(fromJSON jsonString: String) -> String? {
        guard let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let choices = obj["choices"] as? [[String: Any]],
           let first = choices.first,
           let msg = first["message"] as? [String: Any],
           let content = msg["content"] as? String {
            return content
        }
        if let msg = obj["message"] as? [String: Any], let content = msg["content"] as? String {
            return content
        }
        return nil
    }
}

// MARK: - Generic ACP CLI Adapter

public struct GenericACPAdapter: AgentProviderAdapter {
    public init() {}

    public var protocolKind: AgentProtocolKind { .genericACP }

    public func capabilities(for profile: AgentProfile) -> AgentCapabilities {
        AgentCapabilities(
            supportsHistory: false,
            supportsFork: false,
            supportsDelete: false,
            supportsProjectEdit: true,
            supportsSSH: profile.supportsRemoteSSH,
            supportsStreaming: true
        )
    }

    public func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = SSHConfig.searchDirectories.joined(separator: ":")

        let cmd: SSHConfig.LaunchCommand
        if !request.host.isEmpty {
            guard request.profile.supportsRemoteSSH else {
                throw CoreError("\(request.profile.name) 未开启远端 SSH 执行，请在「设置 → 智能体与插件」勾选「允许在远端 SSH 主机执行」。")
            }
            guard let socket = request.socket, !socket.isEmpty else {
                throw CoreError("请先连接远程 SSH 主机（\(request.host)）。")
            }
            let remoteCmd = try SSHConfig.buildRemoteCustomCommand(
                executable: request.profile.executable,
                arguments: request.profile.arguments,
                cwd: request.cwd,
                useExec: true
            )
            let sshArgs = try SSHConfig.sshArgs(host: request.host, socket: socket) + [remoteCmd]
            cmd = SSHConfig.LaunchCommand(executable: "/usr/bin/ssh", arguments: sshArgs, environment: env)
        } else {
            guard let execPath = resolveExecutable(request.profile.executable) else {
                throw CoreError("找不到可执行文件：\(request.profile.executable)")
            }
            cmd = SSHConfig.LaunchCommand(executable: execPath, arguments: request.profile.arguments, environment: env)
        }

        let transport = ProcessAgentTransport(command: cmd, workingDirectory: request.workingDirectory)
        let fakeTarget = AgentTarget(agent: .agy, host: request.host)
        let agentReq = AgentRequest(
            key: request.key,
            target: fakeTarget,
            action: .send(
                id: request.existingSessionId,
                cwd: request.cwd,
                message: request.prompt,
                permissionMode: request.permissionMode,
                attachments: request.attachments
            )
        )

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var sid: String?
            var text = ""
            func setSid(_ s: String) { lock.lock(); sid = s; lock.unlock() }
            func append(_ c: String) { lock.lock(); text += c; lock.unlock() }
            func snapshot() -> (String?, String) { lock.lock(); defer { lock.unlock() }; return (sid, text) }
        }
        let collector = Collector()
        let session = AgentSession(
            request: agentReq,
            transport: transport,
            emit: { ev in
                switch ev.kind {
                case .status: onEvent(.status(ev.text))
                case .session:
                    collector.setSid(ev.text)
                    onEvent(.session(ev.text))
                case .chunk:
                    collector.append(ev.text)
                    onEvent(.chunk(ev.text))
                case .tool: onEvent(.tool(ev.text))
                case .file: onEvent(.file(ev.text))
                }
            },
            confirm: onConfirm
        )

        return try await withTaskCancellationHandler {
            _ = try await session.run()
            let (sid, fullText) = collector.snapshot()
            return ProviderTurnResult(sessionId: sid ?? request.existingSessionId, fullText: fullText)
        } onCancel: {
            session.close(reason: "已取消")
        }
    }
}

// MARK: - Generic Command-Line Prompt Runner Adapter

public struct CommandCLIAdapter: AgentProviderAdapter {
    public init() {}

    public var protocolKind: AgentProtocolKind { .commandCLI }

    public func capabilities(for profile: AgentProfile) -> AgentCapabilities {
        AgentCapabilities(
            supportsHistory: false,
            supportsFork: false,
            supportsDelete: false,
            supportsProjectEdit: false,
            supportsSSH: profile.supportsRemoteSSH,
            supportsStreaming: true
        )
    }

    public func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult {
        let composedPrompt = PromptAttachmentFormatter.composeTextPrompt(userMessage: request.prompt, attachments: request.attachments)
        var usedPromptPlaceholder = false
        let resolvedArgs = request.profile.arguments.map { arg -> String in
            var next = arg.replacingOccurrences(of: "{{cwd}}", with: request.cwd)
            if next.contains("{{prompt}}") {
                usedPromptPlaceholder = true
                next = next.replacingOccurrences(of: "{{prompt}}", with: composedPrompt)
            }
            return next
        }
        let shouldWritePromptToStdin = !usedPromptPlaceholder

        let launchExecutable: String
        let launchArgs: [String]
        let isRemote = !request.host.isEmpty

        if isRemote {
            guard request.profile.supportsRemoteSSH else {
                throw CoreError("\(request.profile.name) 未开启远端 SSH 执行，请在「设置 → 智能体与插件」勾选「允许在远端 SSH 主机执行」。")
            }
            guard let socket = request.socket, !socket.isEmpty else {
                throw CoreError("请先连接远程 SSH 主机（\(request.host)）。")
            }
            let remoteCmd = try SSHConfig.buildRemoteCustomCommand(
                executable: request.profile.executable,
                arguments: resolvedArgs,
                cwd: request.cwd,
                useExec: false
            )
            launchExecutable = "/usr/bin/ssh"
            launchArgs = try SSHConfig.sshArgs(host: request.host, socket: socket) + [remoteCmd]
        } else {
            guard let execPath = resolveExecutable(request.profile.executable) else {
                throw CoreError("找不到可执行文件：\(request.profile.executable)")
            }
            launchExecutable = execPath
            launchArgs = resolvedArgs
        }

        onEvent(.status(isRemote ? "正在通过 SSH 运行 \(request.profile.name)" : "正在运行 \(request.profile.name)"))

        final class ProcBox: @unchecked Sendable {
            let lock = NSLock()
            var process: Process?
            var stdoutText = ""
            var stderrText = ""
            func setProcess(_ p: Process) { lock.lock(); process = p; lock.unlock() }
            func terminate() { lock.lock(); let p = process; lock.unlock(); if p?.isRunning == true { p?.terminate() } }
            func appendOut(_ s: String) { lock.lock(); stdoutText += s; lock.unlock() }
            func appendErr(_ s: String) { lock.lock(); stderrText += s; lock.unlock() }
            func snapshot() -> (String, String) { lock.lock(); defer { lock.unlock() }; return (stdoutText, stderrText) }
        }
        let box = ProcBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: launchExecutable)
                    proc.arguments = launchArgs
                    if !isRemote && !request.cwd.isEmpty && FileManager.default.fileExists(atPath: request.cwd) {
                        proc.currentDirectoryURL = URL(fileURLWithPath: request.cwd)
                    }
                    var env = ProcessInfo.processInfo.environment
                    env["PATH"] = SSHConfig.searchDirectories.joined(separator: ":")
                    proc.environment = env

                    let inPipe = Pipe()
                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    proc.standardInput = inPipe
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe

                    outPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty {
                            handle.readabilityHandler = nil
                            return
                        }
                        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            box.appendOut(text)
                            onEvent(.chunk(text))
                        }
                    }

                    errPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if data.isEmpty {
                            handle.readabilityHandler = nil
                            return
                        }
                        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                            box.appendErr(text)
                        }
                    }

                    proc.terminationHandler = { finished in
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        let trailingOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                        if let s = String(data: trailingOut, encoding: .utf8), !s.isEmpty {
                            box.appendOut(s)
                            onEvent(.chunk(s))
                        }
                        let trailingErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                        if let s = String(data: trailingErr, encoding: .utf8), !s.isEmpty {
                            box.appendErr(s)
                        }
                        let (outText, errText) = box.snapshot()
                        if finished.terminationStatus != 0 {
                            let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
                            let msg = detail.isEmpty
                                ? "\(request.profile.name) 退出异常（code=\(finished.terminationStatus)）"
                                : "\(request.profile.name) 执行失败：\(String(detail.prefix(260)))"
                            continuation.resume(throwing: CoreError(msg))
                        } else {
                            continuation.resume(returning: ProviderTurnResult(sessionId: nil, fullText: outText))
                        }
                    }

                    box.setProcess(proc)
                    do {
                        try proc.run()
                        if shouldWritePromptToStdin, let payload = (composedPrompt + "\n").data(using: .utf8) {
                            inPipe.fileHandleForWriting.write(payload)
                        }
                        try? inPipe.fileHandleForWriting.close()
                    } catch {
                        continuation.resume(throwing: CoreError("无法启动 \(request.profile.name)：\(error.localizedDescription)"))
                    }
                }
            }
        } onCancel: {
            box.terminate()
        }
    }
}

private func resolveExecutable(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let fm = FileManager.default
    if trimmed.hasPrefix("/") {
        var isDir: ObjCBool = false
        return (fm.isExecutableFile(atPath: trimmed) && fm.fileExists(atPath: trimmed, isDirectory: &isDir) && !isDir.boolValue) ? trimmed : nil
    }
    for dir in SSHConfig.searchDirectories {
        let candidate = (dir as NSString).appendingPathComponent(trimmed)
        var isDir: ObjCBool = false
        if fm.isExecutableFile(atPath: candidate) && fm.fileExists(atPath: candidate, isDirectory: &isDir) && !isDir.boolValue {
            return candidate
        }
    }
    return nil
}
