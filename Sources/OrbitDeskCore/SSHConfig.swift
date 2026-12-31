import Foundation
import Network

public struct SSHDestination: Equatable, Sendable {
    public let address: String
    public let port: String?

    public init(address: String, port: String?) {
        self.address = address
        self.port = port
    }
}

public enum SSHConfig {
    public static let remotePathExport =
        #"if [ -n "${ZSH_VERSION:-}" ]; then setopt NONOMATCH; fi; "# +
        #"export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$HOME/.volta/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"; "# +
        #"if ! command -v node >/dev/null 2>&1; then for bin in "$HOME"/.nvm/versions/node/*/bin; do if [ -x "$bin/node" ]; then export PATH="$bin:$PATH"; fi; done; fi; "#

    public static let probeCommand =
        remotePathExport +
        #"printf "\nORBITDESK_READY\t%s\t%s\t%s\t%s\n" "$HOME" "$(command -v codex 2>/dev/null || true)" "$(command -v agy 2>/dev/null || true)" "$([ -d "$HOME/.gemini/antigravity/conversations" ] && echo yes || true)"; exec cat >/dev/null"#

    public static let folderCommand =
        #"if [ -n "${ZSH_VERSION:-}" ]; then setopt NONOMATCH; fi; IFS= read -r dir || exit 2; cd -P "$dir" 2>/dev/null || exit 3; "# +
        #"printf "ORBITDESK_DIR\000%s\000" "$PWD"; for item in ./*/; do [ -d "$item" ] || continue; printf "%s\000" "$item"; done"#

    private static let destinationRegex = try! NSRegularExpression(
        pattern: #"^(?:([a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63})@)?([a-zA-Z0-9_][a-zA-Z0-9_.-]{0,252})(?::([0-9]{1,5}))?$"#
    )

    private static let hostLineRegex = try! NSRegularExpression(
        pattern: #"^\s*Host(?:\s*=\s*|\s+)([^#]+)"#,
        options: [.caseInsensitive]
    )

    private static let aliasRegex = try! NSRegularExpression(
        pattern: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,200}$"#
    )

    public static func destination(_ input: String) throws -> SSHDestination {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = destinationRegex.firstMatch(in: input, options: [], range: range) else {
            throw CoreError("请输入 SSH 别名、主机地址或 user@host:端口。")
        }
        let user: String? = Range(match.range(at: 1), in: input).map { String(input[$0]) }
        let host = String(input[Range(match.range(at: 2), in: input)!])
        let port: String? = Range(match.range(at: 3), in: input).map { String(input[$0]) }
        if let port {
            guard let num = Int(port), num >= 1, num <= 65535 else {
                throw CoreError("请输入 SSH 别名、主机地址或 user@host:端口。")
            }
        }
        let address = user.map { "\($0)@\(host)" } ?? host
        return SSHDestination(address: address, port: port)
    }

    public static func hostAliases(from config: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in config.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = hostLineRegex.firstMatch(in: line, options: [], range: range),
                  let bodyRange = Range(match.range(at: 1), in: line) else {
                continue
            }
            for token in line[bodyRange].split(whereSeparator: \.isWhitespace) {
                let name = String(token)
                let tokenRange = NSRange(name.startIndex..<name.endIndex, in: name)
                if aliasRegex.firstMatch(in: name, options: [], range: tokenRange) != nil,
                   !seen.contains(name) {
                    seen.insert(name)
                    result.append(name)
                }
            }
        }
        return result
    }

    public static func configuredHosts() -> [String] {
        let configURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return [] }
        return hostAliases(from: text)
    }

    public static func describeSSHError(_ line: String) -> String {
        let lower = line.lowercased()
        if lower.contains("permission denied") || lower.contains("too many authentication failures") {
            return "SSH 认证失败，请检查用户名、密钥和 ssh-agent。"
        }
        if lower.contains("host key") || lower.contains("identification has changed") {
            return "主机密钥未验证或已变化，请先在「终端」核实 SSH 指纹。"
        }
        if lower.contains("no route") || lower.contains("unreachable") || lower.contains("operation not permitted") {
            return "网络不可达，请检查「系统设置」>「隐私与安全性」>「本地网络」中 OrbitDesk 的权限，以及当前网络。"
        }
        if lower.contains("timed out") {
            return "网络连接超时，请检查主机地址、端口和本地网络权限。"
        }
        if lower.contains("connection refused") {
            return "主机拒绝连接，请检查 SSH 端口和服务。"
        }
        if lower.contains("could not resolve") {
            return "无法解析主机名，请检查地址或 SSH 配置。"
        }
        return "SSH 连接已关闭，请检查主机、网络及 SSH 配置。"
    }

    public static func sshArgs(host: String, socket: String, master: Bool = false) throws -> [String] {
        let dest = try destination(host)
        var args = ["-T", "-S", socket]
        if master {
            args.append("-M")
        } else {
            args.append(contentsOf: ["-oControlMaster=no", "-oProxyCommand=false"])
        }
        args.append(contentsOf: [
            "-oControlPersist=no",
            "-oBatchMode=yes",
            "-oGSSAPIAuthentication=no",
            "-oConnectTimeout=8",
            "-oStrictHostKeyChecking=yes",
            "-oUpdateHostKeys=no",
            "-oForwardAgent=no",
            "-oClearAllForwardings=yes",
            "-oServerAliveInterval=20",
            "-oServerAliveCountMax=2"
        ])
        if let port = dest.port {
            args.append(contentsOf: ["-p", port])
        }
        args.append(contentsOf: ["--", dest.address])
        return args
    }

    public static func parseFolders(_ data: String) throws -> RemoteFolder {
        let marker = "ORBITDESK_DIR\0"
        guard let markerRange = data.range(of: marker) else {
            throw CoreError("远端未返回目录信息。")
        }
        let body = data[markerRange.upperBound...]
        let parts = body.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard let cwd = parts.first, cwd.hasPrefix("/") else {
            throw CoreError("未能解析远端绝对路径。")
        }
        let folders = parts.dropFirst().compactMap { entry -> String? in
            guard entry.hasPrefix("./"), entry.hasSuffix("/"), entry.count > 3 else { return nil }
            let inner = String(entry.dropFirst(2).dropLast(1))
            if inner.contains("/") || inner.contains("\r") || inner.contains("\n") { return nil }
            return inner
        }
        return RemoteFolder(cwd: cwd, folders: folders)
    }

    public static var searchDirectories: [String] {
        var dirs = [
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin"
        ]
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for part in envPath.split(separator: ":").map(String.init) where part.hasPrefix("/") {
                if !dirs.contains(part) { dirs.append(part) }
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        dirs += [".npm-global/bin", ".volta/bin"].map { home.appendingPathComponent($0).path }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? []
        for version in versions.sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending }) where version.range(of: #"^v[0-9]+(?:\.[0-9]+){0,2}$"#, options: .regularExpression) != nil {
            dirs.append(nvm.appendingPathComponent(version + "/bin").path)
        }
        return dirs
    }

    public static func resolveLocalCLI(_ agent: AgentKind) -> String? {
        let fm = FileManager.default
        for dir in searchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(agent.cliName)
            var isDir: ObjCBool = false
            if fm.isExecutableFile(atPath: candidate),
               fm.fileExists(atPath: candidate, isDirectory: &isDir),
               !isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    public struct LaunchCommand: Equatable, Sendable {
        public let executable: String
        public let arguments: [String]
        public let environment: [String: String]
    }

    public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func isSafeRemoteBinaryPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"),
              path.count <= 1024,
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return false
        }
        return true
    }

    /// Builds a safely POSIX single-quoted remote shell command for user-configured CLI/ACP plugins over SSH.
    public static func buildRemoteCustomCommand(
        executable: String,
        arguments: [String],
        cwd: String? = nil,
        useExec: Bool = false
    ) throws -> String {
        let trimmedExec = executable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExec.isEmpty,
              trimmedExec.count <= 1024,
              !trimmedExec.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw CoreError("远端可执行命令无效：\(executable)")
        }
        var parts: [String] = [remotePathExport]
        if let cwd, !cwd.isEmpty {
            guard cwd.hasPrefix("/"),
                  !cwd.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                throw CoreError("远端工作目录无效。")
            }
            parts.append("cd -P \(shellSingleQuote(cwd)) 2>/dev/null || true; ")
        }
        let quotedExec = shellSingleQuote(trimmedExec)
        let quotedArgs = arguments.map(shellSingleQuote).joined(separator: " ")
        let prefix = useExec ? "exec " : ""
        let invocation = quotedArgs.isEmpty ? "\(prefix)\(quotedExec)" : "\(prefix)\(quotedExec) \(quotedArgs)"
        parts.append(invocation)
        return parts.joined()
    }

    public static func commandFor(
        target: AgentTarget,
        knownHosts: [String],
        socket: String?,
        agyDataDir: AgyDataDir = .cli,
        remoteBinaryPath: String? = nil,
        permissionMode: PermissionMode = .askApproval
    ) throws -> LaunchCommand {
        let agentArgs: [String]
        switch target.agent {
        case .codex:
            agentArgs = ["app-server", "--listen", "stdio://"]
        case .agy:
            if permissionMode == .fullAccess {
                agentArgs = ["acp", "--stdio", "--dangerously-skip-permissions", "--disable-telemetry", "--app-data-dir", agyDataDir.rawValue]
            } else {
                agentArgs = ["acp", "--stdio", "--sandbox", "--disable-telemetry", "--app-data-dir", agyDataDir.rawValue]
            }
        }

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchDirectories.joined(separator: ":")

        if target.isRemote {
            guard knownHosts.contains(target.host) else {
                throw CoreError("请选择已配置的 SSH 主机。")
            }
            guard let socket, !socket.isEmpty else {
                throw CoreError("请先连接 SSH 主机。")
            }
            let joinedArgs = agentArgs.joined(separator: " ")
            let remoteCmd: String
            if let remoteBinaryPath, isSafeRemoteBinaryPath(remoteBinaryPath) {
                let binDir = (remoteBinaryPath as NSString).deletingLastPathComponent
                let dirExport = isSafeRemoteBinaryPath(binDir)
                    ? "export PATH=\(shellSingleQuote(binDir)):\"$PATH\"; "
                    : ""
                remoteCmd = "\(dirExport)exec \(shellSingleQuote(remoteBinaryPath)) \(joinedArgs)"
            } else {
                remoteCmd = remotePathExport + "exec " + target.agent.cliName + " " + joinedArgs
            }
            let args = try sshArgs(host: target.host, socket: socket) + [remoteCmd]
            return LaunchCommand(executable: "/usr/bin/ssh", arguments: args, environment: env)
        }

        guard let binary = resolveLocalCLI(target.agent) else {
            throw CoreError("找不到 \(target.agent.cliName)，请检查本机安装。")
        }
        return LaunchCommand(executable: binary, arguments: agentArgs, environment: env)
    }

    /// Triggers macOS native Local Network privacy prompt from the foreground app when OpenSSH child fails on a LAN host.
    public static func requestLocalNetworkAccess(host: String) async -> Bool {
        guard let dest = try? destination(host) else { return false }
        var args = ["-G"]
        if let port = dest.port { args.append(contentsOf: ["-p", port]) }
        args.append(contentsOf: ["--", dest.address])
        let probeArgs = args

        let output: String = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                proc.arguments = probeArgs
                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }

        var resolvedHost: String?
        var resolvedPort: UInt16?
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            if (key == "proxycommand" || key == "proxyjump"), val.lowercased() != "none" {
                return false
            }
            if key == "hostname" { resolvedHost = val }
            if key == "port", let p = UInt16(val) { resolvedPort = p }
        }

        guard let server = resolvedHost, let port = resolvedPort,
              isPrivateLANAddress(server),
              let nwPort = NWEndpoint.Port(rawValue: port) else {
            return false
        }

        final class ProbeBox: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false
            private let connection: NWConnection
            private let continuation: CheckedContinuation<Bool, Never>

            init(connection: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
                self.connection = connection
                self.continuation = continuation
            }

            func finish(_ ok: Bool) {
                lock.lock()
                guard !finished else { lock.unlock(); return }
                finished = true
                lock.unlock()
                connection.cancel()
                continuation.resume(returning: ok)
            }
        }

        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(server), port: nwPort, using: .tcp)
            let queue = DispatchQueue(label: "com.orbitdesk.lan-probe")
            let box = ProbeBox(connection: connection, continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.finish(true)
                case .failed, .cancelled:
                    box.finish(false)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 4.5) {
                box.finish(false)
            }
        }
    }

    private static func isPrivateLANAddress(_ ip: String) -> Bool {
        if ip.hasPrefix("10.") || ip.hasPrefix("192.168.") || ip.hasPrefix("169.254.") {
            return true
        }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }
}
