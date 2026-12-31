import Foundation

public enum AgentKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case codex
    case agy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .agy: "Antigravity"
        }
    }

    public var safeModeLabel: String {
        switch self {
        case .codex: "只读沙箱"
        case .agy: "计划模式"
        }
    }

    public var cliName: String { rawValue }
}

public enum AgyDataDir: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case desktop = "antigravity"
    case cli = "antigravity-cli"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .desktop: "桌面端 (antigravity)"
        case .cli: "命令行 (antigravity-cli)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .desktop: "桌面端"
        case .cli: "CLI"
        }
    }
}

public enum AgyDataSource: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case all
    case desktop
    case cli

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: "全部"
        case .desktop: "桌面端"
        case .cli: "CLI"
        }
    }

    public var dataDirs: [AgyDataDir] {
        switch self {
        case .all: [.desktop, .cli]
        case .desktop: [.desktop]
        case .cli: [.cli]
        }
    }
}

public struct AgentTarget: Hashable, Codable, Sendable, Identifiable {
    public var agent: AgentKind
    public var host: String // "" means local Mac

    public init(agent: AgentKind, host: String = "") {
        self.agent = agent
        self.host = host
    }

    public var id: String { "\(agent.rawValue):\(host)" }
    public var isRemote: Bool { !host.isEmpty }
}

public struct ThreadSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var cwd: String
    public var updatedMs: Double
    public var parent: String?
    public var model: String?
    public var sourceDataDir: AgyDataDir?
    public var projectName: String?
    public var projectRoot: String?

    public init(
        id: String,
        title: String,
        cwd: String,
        updatedMs: Double,
        parent: String? = nil,
        model: String? = nil,
        sourceDataDir: AgyDataDir? = nil,
        projectName: String? = nil,
        projectRoot: String? = nil
    ) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.updatedMs = updatedMs
        self.parent = parent
        self.model = model
        self.sourceDataDir = sourceDataDir
        self.projectName = projectName
        self.projectRoot = projectRoot
    }

    public var folderName: String {
        if let projectName, !projectName.isEmpty { return projectName }
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return cwd.isEmpty ? "未指定项目" : "/" }
        return (cwd as NSString).lastPathComponent
    }
}

public struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
        case notice
        case tool
        case file
    }

    public var id: UUID
    public var role: Role
    public var text: String
    public var usage: ReplyUsage?
    public var activity: ToolActivity?
    public var turn: String?
    public var attachments: [AttachmentSummary]

    public init(id: UUID = UUID(), role: Role, text: String, turn: String? = nil, attachments: [AttachmentSummary] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.turn = turn
        self.attachments = attachments
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, turn, attachments, activity, usage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.role = try c.decode(Role.self, forKey: .role)
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.usage = try c.decodeIfPresent(ReplyUsage.self, forKey: .usage)
        self.activity = try c.decodeIfPresent(ToolActivity.self, forKey: .activity)
        self.turn = try c.decodeIfPresent(String.self, forKey: .turn)
        self.attachments = try c.decodeIfPresent([AttachmentSummary].self, forKey: .attachments) ?? []
    }
}

public enum ChatEventKind: String, Sendable {
    case chunk
    case status
    case tool
    case file
    case session
}

public struct ChatEvent: Sendable {
    public var activity: ToolActivity?
    public var key: String
    public var kind: ChatEventKind
    public var text: String

    public init(key: String, kind: ChatEventKind, text: String) {
        self.key = key
        self.kind = kind
        self.text = text
    }
}

public struct ModelOption: Identifiable, Hashable, Codable, Sendable {
    public var name: String
    public var displayName: String?
    public var efforts: [String]
    public var id: String { name }

    public var label: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return name
    }

    public init(name: String, displayName: String? = nil, efforts: [String]) {
        self.name = name
        self.displayName = displayName
        self.efforts = efforts
    }
}

public enum PermissionMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case readOnly
    case askApproval
    case autoApprove
    case fullAccess

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .readOnly: "只读规划"
        case .askApproval: "请求批准"
        case .autoApprove: "自动批准"
        case .fullAccess: "完全访问"
        }
    }

    public var subtitle: String {
        switch self {
        case .readOnly: "仅阅读分析与规划，不修改文件、不执行写命令。"
        case .askApproval: "在沙箱内运行；修改文件、执行敏感命令或联网前先询问。"
        case .autoApprove: "自动放行工作区编辑与常规命令，仅高风险或越界操作询问。"
        case .fullAccess: "脱离沙箱限制，可不受限制地访问文件、网络并运行所有命令。"
        }
    }

    public var iconName: String {
        switch self {
        case .readOnly: "eye"
        case .askApproval: "lock"
        case .autoApprove: "checkmark.shield"
        case .fullAccess: "exclamationmark.shield"
        }
    }

    public var isHighRisk: Bool {
        self == .fullAccess
    }

    public var allowsEditing: Bool {
        self != .readOnly
    }
}

public enum AgentAction: Sendable {
    case list(cursor: String? = nil, archived: Bool = false, includeModels: Bool = false)
    case listModels
    case readQuota
    case read(id: String, cwd: String)
    case fork(id: String, cwd: String, turn: String? = nil)
    case send(id: String?, cwd: String, message: String, permissionMode: PermissionMode, model: String? = nil, effort: String? = nil, attachments: [PromptAttachment] = [])
    case archive(id: String)
    case unarchive(id: String)
    case deleteThread(id: String)
    case batchDeleteThreads(ids: [String])
    case renameThread(id: String, name: String)
}

public struct BatchDeleteOutcome: Equatable, Sendable {
    public var deletedIds: [String]
    public var failures: [String: String]

    public init(deletedIds: [String] = [], failures: [String: String] = [:]) {
        self.deletedIds = deletedIds
        self.failures = failures
    }
}

public struct AgentRequest: Sendable {
    public var key: String
    public var target: AgentTarget
    public var action: AgentAction
    public var agyDataDir: AgyDataDir

    public init(
        key: String = UUID().uuidString,
        target: AgentTarget,
        action: AgentAction,
        agyDataDir: AgyDataDir = .cli
    ) {
        self.key = key
        self.target = target
        self.action = action
        self.agyDataDir = agyDataDir
    }
}

public struct AgentResult: Sendable {
    public var usage: ReplyUsage?
    public var quota: [QuotaGroup] = []
    public var models: [ModelOption]?
    public var threads: [ThreadSummary]?
    public var cursor: String?
    public var messages: [ChatMessage]?
    public var thread: ThreadSummary?
    public var batchDelete: BatchDeleteOutcome?

    public init(
        models: [ModelOption]? = nil,
        threads: [ThreadSummary]? = nil,
        cursor: String? = nil,
        messages: [ChatMessage]? = nil,
        thread: ThreadSummary? = nil,
        batchDelete: BatchDeleteOutcome? = nil
    ) {
        self.models = models
        self.threads = threads
        self.cursor = cursor
        self.messages = messages
        self.thread = thread
        self.batchDelete = batchDelete
    }
}

public struct RemoteInfo: Identifiable, Hashable, Codable, Sendable {
    public var host: String
    public var home: String
    public var codex: Bool
    public var agy: Bool
    public var codexPath: String?
    public var agyPath: String?
    public var agyHasDesktop: Bool

    public var id: String { host }

    public init(
        host: String,
        home: String,
        codex: Bool,
        agy: Bool,
        codexPath: String? = nil,
        agyPath: String? = nil,
        agyHasDesktop: Bool = false
    ) {
        self.host = host
        self.home = home
        self.codex = codex
        self.agy = agy
        self.codexPath = codexPath
        self.agyPath = agyPath
        self.agyHasDesktop = agyHasDesktop
    }

    public func supports(_ agent: AgentKind) -> Bool {
        switch agent {
        case .codex: codex
        case .agy: agy
        }
    }

    public func binaryPath(for agent: AgentKind) -> String? {
        switch agent {
        case .codex: codexPath
        case .agy: agyPath
        }
    }
}

public struct RemoteFolder: Hashable, Sendable {
    public var cwd: String
    public var folders: [String]

    public init(cwd: String, folders: [String]) {
        self.cwd = cwd
        self.folders = folders
    }
}

public struct FileEntry: Identifiable, Hashable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var id: String { "\(isDirectory ? "d" : "f"):\(name)" }

    public init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
    }
}

public struct FileRequest: Hashable, Sendable {
    public var host: String
    public var cwd: String
    public var file: String
    public var version: String?

    public init(host: String, cwd: String, file: String, version: String? = nil) {
        self.host = host
        self.cwd = cwd
        self.file = file
        self.version = version
    }
}

public enum FileKind: String, Sendable, Equatable {
    case text
    case markdown
    case image
    case docx
    case pdf
    case directory
    case binary
    case unchanged

    public var isEditable: Bool {
        self == .markdown || self == .docx || self == .pdf
    }
}

public struct FileResult: Sendable, Equatable {
    public var kind: FileKind
    public var version: String
    public var content: String?
    public var bytes: Data?
    public var entries: [FileEntry]?

    public init(
        kind: FileKind,
        version: String,
        content: String? = nil,
        bytes: Data? = nil,
        entries: [FileEntry]? = nil
    ) {
        self.kind = kind
        self.version = version
        self.content = content
        self.bytes = bytes
        self.entries = entries
    }
}

public struct CoreError: LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
