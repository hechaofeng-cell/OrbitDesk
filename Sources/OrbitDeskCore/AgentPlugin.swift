import Foundation

/// Supported transport/protocol adapters for built-in and user-registered external agents.
public enum AgentProtocolKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case codex
    case agy
    case openAICompatible
    case genericACP
    case commandCLI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: "Codex (app-server)"
        case .agy: "Antigravity (ACP)"
        case .openAICompatible: "OpenAI 兼容 HTTP API"
        case .genericACP: "通用 ACP 协议 CLI"
        case .commandCLI: "通用命令行 CLI"
        }
    }

    public var shortBadge: String {
        switch self {
        case .codex: "Codex"
        case .agy: "ACP"
        case .openAICompatible: "HTTP API"
        case .genericACP: "ACP CLI"
        case .commandCLI: "CLI"
        }
    }

    public var isBuiltInOnly: Bool {
        self == .codex || self == .agy
    }

    public static var customCases: [AgentProtocolKind] {
        [.openAICompatible, .genericACP, .commandCLI]
    }
}

/// Capability flags declared by each provider adapter so UI & orchestration stay protocol-agnostic.
public struct AgentCapabilities: Codable, Equatable, Hashable, Sendable {
    public var supportsHistory: Bool
    public var supportsFork: Bool
    public var supportsDelete: Bool
    public var supportsProjectEdit: Bool
    public var supportsSSH: Bool
    public var supportsStreaming: Bool

    public init(
        supportsHistory: Bool = false,
        supportsFork: Bool = false,
        supportsDelete: Bool = false,
        supportsProjectEdit: Bool = false,
        supportsSSH: Bool = false,
        supportsStreaming: Bool = true
    ) {
        self.supportsHistory = supportsHistory
        self.supportsFork = supportsFork
        self.supportsDelete = supportsDelete
        self.supportsProjectEdit = supportsProjectEdit
        self.supportsSSH = supportsSSH
        self.supportsStreaming = supportsStreaming
    }
}

/// Unified descriptor for both built-in agents (Codex / Antigravity) and user-configured external agents.
public struct AgentProfile: Identifiable, Codable, Hashable, Sendable {
    public static let builtInCodexID = "builtin.codex"
    public static let builtInAntigravityID = "builtin.agy"

    public var id: String
    public var name: String
    public var mentionHandle: String
    public var protocolKind: AgentProtocolKind
    public var roleHint: String
    public var accentColorHex: String
    public var isBuiltIn: Bool
    public var isEnabled: Bool

    // CLI / ACP config
    public var executable: String
    public var arguments: [String]

    // OpenAI-compatible HTTP config
    public var baseURL: String
    public var modelName: String
    public var apiKeyEnvVar: String
    public var apiKeyDirect: String
    public var credentialID: UUID?

    // Whether custom CLI/ACP plugins may be invoked on connected remote SSH hosts
    public var supportsRemoteSSH: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        mentionHandle: String,
        protocolKind: AgentProtocolKind,
        roleHint: String = "",
        accentColorHex: String = "#0891B2",
        isBuiltIn: Bool = false,
        isEnabled: Bool = true,
        executable: String = "",
        arguments: [String] = [],
        baseURL: String = "",
        modelName: String = "",
        apiKeyEnvVar: String = "",
        apiKeyDirect: String = "",
        supportsRemoteSSH: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.mentionHandle = Self.sanitizeHandle(mentionHandle.isEmpty ? name : mentionHandle)
        self.protocolKind = protocolKind
        self.roleHint = roleHint
        self.accentColorHex = accentColorHex
        self.isBuiltIn = isBuiltIn
        self.isEnabled = isEnabled
        self.executable = executable
        self.arguments = arguments
        self.baseURL = baseURL
        self.modelName = modelName
        self.apiKeyEnvVar = apiKeyEnvVar
        self.apiKeyDirect = apiKeyDirect
        self.supportsRemoteSSH = supportsRemoteSSH ?? (protocolKind == .codex || protocolKind == .agy || protocolKind == .openAICompatible)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, mentionHandle, protocolKind, roleHint, accentColorHex
        case isBuiltIn, isEnabled, executable, arguments
        case baseURL, modelName, apiKeyEnvVar, apiKeyDirect, credentialID, supportsRemoteSSH
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.name = try c.decode(String.self, forKey: .name)
        let rawHandle = try c.decodeIfPresent(String.self, forKey: .mentionHandle) ?? self.name
        self.mentionHandle = Self.sanitizeHandle(rawHandle)
        self.protocolKind = try c.decode(AgentProtocolKind.self, forKey: .protocolKind)
        self.roleHint = try c.decodeIfPresent(String.self, forKey: .roleHint) ?? ""
        self.accentColorHex = try c.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#0891B2"
        self.isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.executable = try c.decodeIfPresent(String.self, forKey: .executable) ?? ""
        self.arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        self.baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        self.apiKeyEnvVar = try c.decodeIfPresent(String.self, forKey: .apiKeyEnvVar) ?? ""
        self.credentialID = try c.decodeIfPresent(UUID.self, forKey: .credentialID)
        self.apiKeyDirect = try c.decodeIfPresent(String.self, forKey: .apiKeyDirect) ?? ""
        self.supportsRemoteSSH = try c.decodeIfPresent(Bool.self, forKey: .supportsRemoteSSH)
            ?? (self.protocolKind == .codex || self.protocolKind == .agy || self.protocolKind == .openAICompatible)
    }

    public static func sanitizeHandle(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        return trimmed.isEmpty ? "agent" : trimmed
    }

    public var builtInAgentKind: AgentKind? {
        switch protocolKind {
        case .codex: .codex
        case .agy: .agy
        default: nil
        }
    }

    public static let builtInCodex = AgentProfile(
        id: builtInCodexID,
        name: "Codex",
        mentionHandle: "Codex",
        protocolKind: .codex,
        roleHint: "擅长代码实现、测试验证与工程细节",
        accentColorHex: "#2563EB",
        isBuiltIn: true,
        isEnabled: true
    )

    public static let builtInAntigravity = AgentProfile(
        id: builtInAntigravityID,
        name: "Antigravity",
        mentionHandle: "Antigravity",
        protocolKind: .agy,
        roleHint: "擅长架构分析、方案规划与综合推理",
        accentColorHex: "#7C3AED",
        isBuiltIn: true,
        isEnabled: true
    )

    public static func ollamaTemplate() -> AgentProfile {
        AgentProfile(
            name: "Ollama 本地模型",
            mentionHandle: "Ollama",
            protocolKind: .openAICompatible,
            roleHint: "本地隐私模型助手",
            accentColorHex: "#059669",
            baseURL: "http://localhost:11434/v1",
            modelName: "qwen2.5-coder:14b"
        )
    }

    public static func openAIAPITemplate() -> AgentProfile {
        AgentProfile(
            name: "OpenAI 兼容接口",
            mentionHandle: "API",
            protocolKind: .openAICompatible,
            roleHint: "外部大语言模型顾问",
            accentColorHex: "#D97706",
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4.1",
            apiKeyEnvVar: "OPENAI_API_KEY"
        )
    }

    public static func genericACPTemplate() -> AgentProfile {
        AgentProfile(
            name: "自定义 ACP 智能体",
            mentionHandle: "CustomACP",
            protocolKind: .genericACP,
            roleHint: "遵循 ACP 标准协议的命令行智能体",
            accentColorHex: "#0891B2",
            executable: "/usr/local/bin/my-agent",
            arguments: ["acp", "--stdio"]
        )
    }

    public static func commandCLITemplate() -> AgentProfile {
        AgentProfile(
            name: "自定义 CLI 智能体",
            mentionHandle: "CLI",
            protocolKind: .commandCLI,
            roleHint: "通过命令行接收提示词并流式输出",
            accentColorHex: "#DB2777",
            executable: "/usr/local/bin/my-cli",
            arguments: ["-p", "{{prompt}}"]
        )
    }
}

/// Request sent into any `AgentProviderAdapter` for a single collaboration or direct turn.
public struct ProviderTurnRequest: Sendable {
    public var history: [ChatMessage] = []
    public var key: String
    public var profile: AgentProfile
    public var host: String
    public var cwd: String
    public var prompt: String
    public var attachments: [PromptAttachment]
    public var existingSessionId: String?
    public var permissionMode: PermissionMode
    public var agyDataDir: AgyDataDir
    public var socket: String?
    public var remoteBinaryPath: String?
    public var workingDirectory: String
    public var modelOverride: String?
    public var effort: String?

    public init(
        key: String = UUID().uuidString,
        profile: AgentProfile,
        host: String = "",
        cwd: String,
        prompt: String,
        attachments: [PromptAttachment] = [],
        existingSessionId: String? = nil,
        permissionMode: PermissionMode = .askApproval,
        agyDataDir: AgyDataDir = .cli,
        socket: String? = nil,
        remoteBinaryPath: String? = nil,
        workingDirectory: String = NSTemporaryDirectory(),
        modelOverride: String? = nil,
        effort: String? = nil
    ) {
        self.key = key
        self.profile = profile
        self.host = host
        self.cwd = cwd
        self.prompt = prompt
        self.attachments = attachments
        self.existingSessionId = existingSessionId
        self.permissionMode = permissionMode
        self.agyDataDir = agyDataDir
        self.socket = socket
        self.remoteBinaryPath = remoteBinaryPath
        self.workingDirectory = workingDirectory
        self.modelOverride = modelOverride
        self.effort = effort
    }
}

public enum ProviderStreamEvent: Sendable {
    case status(String)
    case session(String)
    case chunk(String)
    case tool(String)
    case activity(ToolActivity)
    case file(String)
}

public struct ProviderTurnResult: Sendable {
    public var usage: ReplyUsage?
    public var sessionId: String?
    public var fullText: String

    public init(sessionId: String? = nil, fullText: String, usage: ReplyUsage? = nil) {
        self.usage = usage
        self.sessionId = sessionId
        self.fullText = fullText
    }
}

/// Extensible adapter protocol so new agent protocols can be plugged into OrbitDeskCore without modifying UI views.
public protocol AgentProviderAdapter: Sendable {
    var protocolKind: AgentProtocolKind { get }
    func capabilities(for profile: AgentProfile) -> AgentCapabilities
    func runTurn(
        _ request: ProviderTurnRequest,
        onEvent: @escaping @Sendable (ProviderStreamEvent) -> Void,
        onConfirm: @escaping @Sendable (String) async -> Bool
    ) async throws -> ProviderTurnResult
}

/// Persistent store for user-defined external agent profiles (`plugins.json`, mode `0600`).
public final class AgentPluginStore: @unchecked Sendable {
    private struct DiskEnvelope: Codable {
        var version: Int = 1
        var customProfiles: [AgentProfile]
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var customProfiles: [AgentProfile] = []
    public private(set) var migrationError: String?

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("OrbitDesk", isDirectory: true)
                .appendingPathComponent("plugins.json")
        }
        self.customProfiles = Self.loadFromDisk(url: self.fileURL)
        if customProfiles.contains(where: { !$0.apiKeyDirect.isEmpty }) {
            do { try commit(customProfiles) }
            catch { migrationError = "旧版密钥仍在配置文件中，请检查钥匙串并重新保存插件。" }
        }
    }

    public func allProfiles() -> [AgentProfile] {
        lock.lock()
        defer { lock.unlock() }
        return [.builtInCodex, .builtInAntigravity] + customProfiles
    }

    public func customOnly() -> [AgentProfile] {
        lock.lock()
        defer { lock.unlock() }
        return customProfiles
    }

    public func profile(id: String) -> AgentProfile? {
        allProfiles().first { $0.id == id }
    }

    public func upsert(_ profile: AgentProfile) throws {
        guard !profile.isBuiltIn else {
            throw CoreError("内置智能体配置不可覆盖。")
        }
        var sanitized = profile
        sanitized.name = sanitized.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.name.isEmpty else {
            throw CoreError("智能体名称不能为空。")
        }
        sanitized.mentionHandle = AgentProfile.sanitizeHandle(sanitized.mentionHandle.isEmpty ? sanitized.name : sanitized.mentionHandle)

        lock.lock()
        defer { lock.unlock() }
        var next = customProfiles
        if let idx = next.firstIndex(where: { $0.id == sanitized.id }) {
            if next[idx].baseURL != sanitized.baseURL { sanitized.credentialID = nil }
            next[idx] = sanitized
        } else {
            next.append(sanitized)
        }
        try commit(next)
    }

    public func delete(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try commit(customProfiles.filter { $0.id != id })
    }

    private func commit(_ profiles: [AgentProfile]) throws {
        var next = profiles
        var added = [(UUID, String)]()
        do {
            for i in next.indices where !next[i].apiKeyDirect.isEmpty {
                let id = try PluginCredentials.store(next[i].apiKeyDirect, endpoint: next[i].baseURL)
                added.append((id, next[i].baseURL))
                next[i].credentialID = id
                next[i].apiKeyDirect = ""
            }
            try Self.writeToDisk(next, url: fileURL)
        } catch {
            for (id, endpoint) in added { PluginCredentials.remove(id, endpoint: endpoint) }
            throw error
        }
        for old in customProfiles {
            if let id = old.credentialID, !next.contains(where: { $0.credentialID == id }) {
                PluginCredentials.remove(id, endpoint: old.baseURL)
            }
        }
        customProfiles = next
        migrationError = nil
    }

    private static func loadFromDisk(url: URL) -> [AgentProfile] {
        guard let data = try? Data(contentsOf: url),
              let env = try? JSONDecoder().decode(DiskEnvelope.self, from: data),
              env.version == 1 else {
            return []
        }
        return env.customProfiles
    }

    private static func writeToDisk(_ profiles: [AgentProfile], url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(DiskEnvelope(customProfiles: profiles))
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tmp) }
        try data.write(to: tmp, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
        guard rename(tmp.path, url.path) == 0 else { throw CoreError("无法保存插件配置。") }
    }
}
