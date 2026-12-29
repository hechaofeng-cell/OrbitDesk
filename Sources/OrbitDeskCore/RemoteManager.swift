import Foundation

public actor RemoteManager {
    private final class MasterConnection: @unchecked Sendable {
        let host: String
        let socket: String
        let directory: String
        let process: Process
        let stdinPipe: Pipe
        var info: RemoteInfo?
        var readyTask: Task<RemoteInfo, Error>?

        init(host: String, socket: String, directory: String, process: Process, stdinPipe: Pipe) {
            self.host = host
            self.socket = socket
            self.directory = directory
            self.process = process
            self.stdinPipe = stdinPipe
        }
    }

    private final class HandshakeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var resolved = false
        private var stderrReason = ""
        private var stdoutBuffer = Data()
        private var timeoutTask: Task<Void, Never>?
        private let continuation: CheckedContinuation<RemoteInfo, Error>
        private let conn: MasterConnection

        init(continuation: CheckedContinuation<RemoteInfo, Error>, conn: MasterConnection) {
            self.continuation = continuation
            self.conn = conn
        }

        func setTimeout(_ task: Task<Void, Never>) {
            lock.lock()
            timeoutTask = task
            lock.unlock()
        }

        func setReason(_ reason: String) {
            lock.lock()
            stderrReason = reason
            lock.unlock()
        }

        func appendStdoutAndExtractLines(_ chunk: Data) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            stdoutBuffer.append(chunk)
            var lines: [String] = []
            while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
                let lineData = stdoutBuffer.subdata(in: 0..<nl)
                stdoutBuffer.removeSubrange(0...nl)
                if let line = String(data: lineData, encoding: .utf8) {
                    lines.append(line)
                }
            }
            return lines
        }

        func snapshotTermination() -> (reason: String, wasConnected: Bool) {
            lock.lock()
            defer { lock.unlock() }
            timeoutTask?.cancel()
            let r = stderrReason.isEmpty ? SSHConfig.describeSSHError("") : stderrReason
            return (r, conn.info != nil)
        }

        func finishSuccess(_ info: RemoteInfo) {
            lock.lock()
            guard !resolved else { lock.unlock(); return }
            resolved = true
            conn.info = info
            timeoutTask?.cancel()
            lock.unlock()
            continuation.resume(returning: info)
        }

        func finishFailure(_ error: Error) {
            lock.lock()
            guard !resolved else { lock.unlock(); return }
            resolved = true
            timeoutTask?.cancel()
            lock.unlock()
            continuation.resume(throwing: error)
        }
    }

    private var connections: [String: MasterConnection] = [:]
    private let onLost: @Sendable (String, String) -> Void

    public init(onLost: @escaping @Sendable (String, String) -> Void) {
        self.onLost = onLost
    }

    public func connect(host: String) async throws -> RemoteInfo {
        try await connectInternal(host: host, allowLanRetry: true)
    }

    private func connectInternal(host: String, allowLanRetry: Bool) async throws -> RemoteInfo {
        _ = try SSHConfig.destination(host)
        if let existing = connections[host], let task = existing.readyTask {
            return try await task.value
        }
        if connections.count >= 8 {
            throw CoreError("请先断开闲置的 SSH 连接。")
        }

        let dirTemplate = "/tmp/orbitdesk-ssh-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(
            atPath: dirTemplate,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let socketPath = (dirTemplate as NSString).appendingPathComponent("master")
        let args = try SSHConfig.sshArgs(host: host, socket: socketPath, master: true) + [SSHConfig.probeCommand]

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = args
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let conn = MasterConnection(
            host: host,
            socket: socketPath,
            directory: dirTemplate,
            process: proc,
            stdinPipe: stdinPipe
        )
        connections[host] = conn

        let manager = self
        let readyTask = Task<RemoteInfo, Error> {
            try await withCheckedThrowingContinuation { continuation in
                let box = HandshakeBox(continuation: continuation, conn: conn)

                let timeoutTask = Task {
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    guard !Task.isCancelled else { return }
                    box.setReason("连接超时，请检查网络与主机。")
                    if proc.isRunning { proc.terminate() }
                }
                box.setTimeout(timeoutTask)

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    if let text = String(data: chunk, encoding: .utf8) {
                        let last = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            .split(whereSeparator: \.isNewline)
                            .last
                            .map { String($0.prefix(260)) } ?? ""
                        if !last.isEmpty {
                            box.setReason("\(SSHConfig.describeSSHError(last)) (\(last))")
                        }
                    }
                }

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    let lines = box.appendStdoutAndExtractLines(chunk)
                    for line in lines where line.hasPrefix("ORBITDESK_READY\t") {
                        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                        guard parts.count >= 4 else { continue }
                        let home = parts[1]
                        let rawCodex = parts[2].trimmingCharacters(in: .whitespacesAndNewlines)
                        let rawAgy = parts[3].trimmingCharacters(in: .whitespacesAndNewlines)
                        let codexPath = SSHConfig.isSafeRemoteBinaryPath(rawCodex) ? rawCodex : nil
                        let agyPath = SSHConfig.isSafeRemoteBinaryPath(rawAgy) ? rawAgy : nil
                        let codex = codexPath != nil || rawCodex == "yes"
                        let agy = agyPath != nil || rawAgy == "yes"
                        let agyHasDesktop = parts.count >= 5 && parts[4].trimmingCharacters(in: .whitespacesAndNewlines) == "yes"
                        if !home.hasPrefix("/") || !FileManager.default.fileExists(atPath: socketPath) {
                            box.setReason("SSH 已登录，但无法建立复用通道。")
                            if proc.isRunning { proc.terminate() }
                            return
                        }
                        box.finishSuccess(RemoteInfo(
                            host: host,
                            home: home,
                            codex: codex,
                            agy: agy,
                            codexPath: codexPath,
                            agyPath: agyPath,
                            agyHasDesktop: agyHasDesktop
                        ))
                        return
                    }
                }

                proc.terminationHandler = { _ in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    let snap = box.snapshotTermination()

                    try? FileManager.default.removeItem(atPath: socketPath)
                    try? FileManager.default.removeItem(atPath: dirTemplate)

                    Task {
                        await manager.handleTermination(host: host, conn: conn, wasConnected: snap.wasConnected, reason: snap.reason)
                    }
                    box.finishFailure(CoreError(snap.reason))
                }

                do {
                    try proc.run()
                } catch {
                    try? FileManager.default.removeItem(atPath: dirTemplate)
                    Task {
                        await manager.removeConnection(host: host, conn: conn)
                    }
                    box.finishFailure(CoreError("无法启动系统 SSH。"))
                }
            }
        }
        conn.readyTask = readyTask

        do {
            return try await readyTask.value
        } catch {
            let msg = error.localizedDescription
            if allowLanRetry && (msg.contains("网络不可达") || msg.contains("网络连接超时")) {
                if await SSHConfig.requestLocalNetworkAccess(host: host) {
                    return try await connectInternal(host: host, allowLanRetry: false)
                }
            }
            throw error
        }
    }

    private func removeConnection(host: String, conn: MasterConnection) {
        if connections[host] === conn {
            connections.removeValue(forKey: host)
        }
    }

    private func handleTermination(host: String, conn: MasterConnection, wasConnected: Bool, reason: String) {
        if connections[host] === conn {
            connections.removeValue(forKey: host)
            if wasConnected {
                onLost(host, reason)
            }
        }
    }

    public func socket(for host: String) throws -> String {
        guard let conn = connections[host], conn.info != nil else {
            throw CoreError("请先连接远程 SSH 主机。")
        }
        return conn.socket
    }

    public func remoteInfo(for host: String) -> RemoteInfo? {
        connections[host]?.info
    }

    public func activeHosts() -> [String] {
        connections.compactMap { $0.value.info != nil ? $0.key : nil }
    }

    public func folders(host: String, cwd: String) async throws -> RemoteFolder {
        let sock = try socket(for: host)
        guard cwd.hasPrefix("/"),
              !cwd.contains("\r"), !cwd.contains("\n"), !cwd.contains("\0"),
              cwd.count <= 4096 else {
            throw CoreError("请输入有效的远端绝对路径。")
        }
        let args = try SSHConfig.sshArgs(host: host, socket: sock) + [SSHConfig.folderCommand]

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                proc.arguments = args
                let inPipe = Pipe()
                let outPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = Pipe()

                let timer = Task {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    if !Task.isCancelled, proc.isRunning { proc.terminate() }
                }

                do {
                    try proc.run()
                    if let payload = (cwd + "\n").data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(payload)
                    }
                    try? inPipe.fileHandleForWriting.close()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    timer.cancel()
                    if proc.terminationStatus != 0 {
                        let msg = proc.terminationStatus == 3 ? "目录不存在或无访问权限。" : "未能读取目录，请检查连接。"
                        continuation.resume(throwing: CoreError(msg))
                        return
                    }
                    let text = String(data: data, encoding: .utf8) ?? ""
                    let parsed = try SSHConfig.parseFolders(text)
                    continuation.resume(returning: parsed)
                } catch {
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func disconnect(host: String) {
        guard let conn = connections.removeValue(forKey: host) else { return }
        try? conn.stdinPipe.fileHandleForWriting.close()
        if conn.process.isRunning {
            conn.process.terminate()
        }
    }

    public func closeAll() {
        for host in Array(connections.keys) {
            disconnect(host: host)
        }
    }
}
