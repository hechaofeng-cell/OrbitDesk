// SPDX-FileCopyrightText: 2026 hechaofeng-cell
// SPDX-License-Identifier: Zlib

import Foundation

public struct CollabMessage: Identifiable, Codable, Hashable, Sendable {
    public enum SenderType: String, Codable, Sendable {
        case user
        case agent
        case system
    }

    public var id: UUID
    public var senderType: SenderType
    public var agentProfileId: String?
    public var senderName: String
    public var accentColorHex: String?
    public var text: String
    public var usage: ReplyUsage?
    public var tools: [String]
    // Tool output may contain sensitive values. Keep it in memory only.
    public var activities: [ToolActivity] = []
    public var toolOffsets: [Int] = []
    private var savedActivities: [ToolActivity] {
        activities.map { item in
            var metadata = item
            metadata.output = ""
            return metadata
        }
    }

    public mutating func recordTool(_ value: ToolActivity) {
        if activities.count != tools.count {
            activities = tools.map { ToolActivity(title: $0) }
            toolOffsets = Array(repeating: 0, count: tools.count)
        }
        if let key = value.key, !key.isEmpty, let i = activities.lastIndex(where: { $0.key == key }) {
            activities[i] = activities[i].merging(value)
            tools[i] = activities[i].title
        } else {
            toolOffsets.append(text.utf8.count)
            activities.append(value)
            tools.append(value.title)
        }
    }
    public var files: [String]
    public var attachments: [AttachmentSummary]
    public var mentionedProfileIds: [String]
    public var status: String
    public var error: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        senderType: SenderType,
        agentProfileId: String? = nil,
        senderName: String,
        accentColorHex: String? = nil,
        text: String = "",
        tools: [String] = [],
        files: [String] = [],
        attachments: [AttachmentSummary] = [],
        mentionedProfileIds: [String] = [],
        status: String = "",
        error: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.senderType = senderType
        self.agentProfileId = agentProfileId
        self.senderName = senderName
        self.accentColorHex = accentColorHex
        self.text = text
        self.tools = tools
        self.files = files
        self.attachments = attachments
        self.mentionedProfileIds = mentionedProfileIds
        self.status = status
        self.error = error
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case usage, id, senderType, agentProfileId, senderName, accentColorHex, text, tools, files, attachments, mentionedProfileIds, status, error, createdAt, toolOffsets, activities
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(usage, forKey: .usage)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(senderType, forKey: .senderType)
        try c.encodeIfPresent(agentProfileId, forKey: .agentProfileId)
        try c.encodeIfPresent(senderName, forKey: .senderName)
        try c.encodeIfPresent(accentColorHex, forKey: .accentColorHex)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(tools, forKey: .tools)
        try c.encodeIfPresent(files, forKey: .files)
        try c.encodeIfPresent(attachments, forKey: .attachments)
        try c.encodeIfPresent(mentionedProfileIds, forKey: .mentionedProfileIds)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(toolOffsets, forKey: .toolOffsets)
        try c.encode(savedActivities, forKey: .activities)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.senderType = try c.decode(SenderType.self, forKey: .senderType)
        self.agentProfileId = try c.decodeIfPresent(String.self, forKey: .agentProfileId)
        self.senderName = try c.decodeIfPresent(String.self, forKey: .senderName) ?? ""
        self.accentColorHex = try c.decodeIfPresent(String.self, forKey: .accentColorHex)
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.usage = try c.decodeIfPresent(ReplyUsage.self, forKey: .usage)
        self.tools = try c.decodeIfPresent([String].self, forKey: .tools) ?? []
        let offsets = try c.decodeIfPresent([Int].self, forKey: .toolOffsets) ?? []
        let details = try c.decodeIfPresent([ToolActivity].self, forKey: .activities) ?? []
        if offsets.count == tools.count, details.count == tools.count,
           offsets == offsets.sorted(), (offsets.first ?? 0) >= 0, (offsets.last ?? 0) <= text.utf8.count {
            toolOffsets = offsets
            activities = details
        }
        self.files = try c.decodeIfPresent([String].self, forKey: .files) ?? []
        self.attachments = try c.decodeIfPresent([AttachmentSummary].self, forKey: .attachments) ?? []
        self.mentionedProfileIds = try c.decodeIfPresent([String].self, forKey: .mentionedProfileIds) ?? []
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    public var isStreaming: Bool {
        !status.isEmpty
    }
}

public enum CollabDispatchMode: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case sequential // 顺序接力：前一位回复完自动喂给下一位
    case parallel   // 并行发言：同时发给多个智能体，各流各的卡片

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sequential: "顺序接力"
        case .parallel: "并行发言"
        }
    }
}

public struct CollabRoom: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var host: String
    public var cwd: String
    public var participantIds: [String]
    public var agentSessionIds: [String: String]
    public var agentSessionDataDirs: [String: AgyDataDir]
    public var lastSeenMessageIndex: [String: Int]
    public var permissionMode: PermissionMode
    public var dispatchMode: CollabDispatchMode
    public var messages: [CollabMessage]
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "多智能体协作室",
        host: String = "",
        cwd: String = "",
        participantIds: [String] = [AgentProfile.builtInAntigravityID, AgentProfile.builtInCodexID],
        agentSessionIds: [String: String] = [:],
        agentSessionDataDirs: [String: AgyDataDir] = [:],
        lastSeenMessageIndex: [String: Int] = [:],
        permissionMode: PermissionMode = .readOnly,
        dispatchMode: CollabDispatchMode = .sequential,
        messages: [CollabMessage] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.host = host
        self.cwd = cwd
        self.participantIds = participantIds
        self.agentSessionIds = agentSessionIds
        self.agentSessionDataDirs = agentSessionDataDirs
        self.lastSeenMessageIndex = lastSeenMessageIndex
        self.permissionMode = permissionMode
        self.dispatchMode = dispatchMode
        self.messages = messages
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, host, cwd, participantIds, agentSessionIds, agentSessionDataDirs, lastSeenMessageIndex
        case permissionMode, allowEdit, dispatchMode, messages, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "多智能体协作室"
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        self.participantIds = try c.decodeIfPresent([String].self, forKey: .participantIds) ?? [AgentProfile.builtInAntigravityID, AgentProfile.builtInCodexID]
        self.agentSessionIds = try c.decodeIfPresent([String: String].self, forKey: .agentSessionIds) ?? [:]
        self.agentSessionDataDirs = try c.decodeIfPresent([String: AgyDataDir].self, forKey: .agentSessionDataDirs) ?? [:]
        self.lastSeenMessageIndex = try c.decodeIfPresent([String: Int].self, forKey: .lastSeenMessageIndex) ?? [:]
        if let mode = try c.decodeIfPresent(PermissionMode.self, forKey: .permissionMode) {
            self.permissionMode = mode
        } else {
            let legacyEdit = try c.decodeIfPresent(Bool.self, forKey: .allowEdit) ?? false
            self.permissionMode = legacyEdit ? .askApproval : .readOnly
        }
        self.dispatchMode = try c.decodeIfPresent(CollabDispatchMode.self, forKey: .dispatchMode) ?? .sequential
        self.messages = try c.decodeIfPresent([CollabMessage].self, forKey: .messages) ?? []
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(host, forKey: .host)
        try c.encode(cwd, forKey: .cwd)
        try c.encode(participantIds, forKey: .participantIds)
        try c.encode(agentSessionIds, forKey: .agentSessionIds)
        try c.encode(agentSessionDataDirs, forKey: .agentSessionDataDirs)
        try c.encode(lastSeenMessageIndex, forKey: .lastSeenMessageIndex)
        try c.encode(permissionMode, forKey: .permissionMode)
        try c.encode(dispatchMode, forKey: .dispatchMode)
        try c.encode(messages, forKey: .messages)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public var isRemote: Bool { !host.isEmpty }

    public var folderName: String {
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return cwd.isEmpty ? "未选择项目" : "/" }
        return (cwd as NSString).lastPathComponent
    }
}

// MARK: - @Mention Routing Parser

public struct MentionParseResult: Equatable, Sendable {
    public var targets: [AgentProfile]
    public var isAllMentioned: Bool
    public var cleanedPrompt: String

    public init(targets: [AgentProfile], isAllMentioned: Bool, cleanedPrompt: String) {
        self.targets = targets
        self.isAllMentioned = isAllMentioned
        self.cleanedPrompt = cleanedPrompt
    }
}

public enum MentionParser {
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"(?:^|(?<=\s))@([^\s@，。！？,.:;；：()（）]+)"#
    )

    /// Extracts ordered unique `@mention` targets from user text against the room's enabled participants.
    /// Supports `@handle`, `@name`, `@agy`, `@all`, `@全部`.
    public static func parse(text: String, participants: [AgentProfile]) -> MentionParseResult {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = tokenRegex.matches(in: text, options: [], range: range)

        var ordered: [AgentProfile] = []
        var seen = Set<String>()
        var isAll = false

        for m in matches {
            guard let tokenRange = Range(m.range(at: 1), in: text) else { continue }
            let token = String(text[tokenRange]).lowercased()
            if token == "all" || token == "全部" || token == "所有人" {
                isAll = true
                for p in participants where !seen.contains(p.id) {
                    seen.insert(p.id)
                    ordered.append(p)
                }
                continue
            }
            if let matched = matchParticipant(token: token, participants: participants), !seen.contains(matched.id) {
                seen.insert(matched.id)
                ordered.append(matched)
            }
        }

        return MentionParseResult(
            targets: ordered,
            isAllMentioned: isAll,
            cleanedPrompt: text.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func matchParticipant(token: String, participants: [AgentProfile]) -> AgentProfile? {
        // Exact handle or display name match first
        if let exact = participants.first(where: {
            $0.mentionHandle.lowercased() == token || $0.name.lowercased() == token
        }) {
            return exact
        }
        // Common built-in aliases
        if token == "agy" || token == "anti" {
            return participants.first(where: { $0.protocolKind == .agy })
        }
        if token == "gpt" || token == "codex" {
            return participants.first(where: { $0.protocolKind == .codex })
        }
        // Unique prefix match
        let prefixed = participants.filter {
            $0.mentionHandle.lowercased().hasPrefix(token) || $0.name.lowercased().hasPrefix(token)
        }
        return prefixed.count == 1 ? prefixed.first : nil
    }
}

// MARK: - Shared Context Handoff Prompt Builder

public enum CollabPromptBuilder {
    private static let maxContextChars = 16_000
    private static let maxMessageExcerptChars = 3_500

    /// Builds a handoff-aware prompt for `target` inside `room`.
    /// - If `hasExistingSession` is true (stateful Codex/ACP thread), feeds only the delta messages
    ///   posted by user or peer agents since `lastSeenIndex`, keeping token overhead minimal.
    /// - Otherwise feeds a bounded recent window of the room transcript so stateless or newly joined
    ///   agents immediately share the group's full working context.
    public static func buildPrompt(
        for target: AgentProfile,
        in room: CollabRoom,
        participants: [AgentProfile],
        currentInstruction: String,
        hasExistingSession: Bool,
        lastSeenIndex: Int
    ) -> String {
        let peerNames = participants
            .filter { $0.id != target.id }
            .map { "@\($0.mentionHandle) (\($0.name))" }
            .joined(separator: "、")

        let projectLocation: String
        if room.isRemote {
            projectLocation = "SSH (\(room.host)): \(room.cwd.isEmpty ? "未指定" : room.cwd)"
        } else {
            projectLocation = room.cwd.isEmpty ? "未指定" : room.cwd
        }

        var headerLines: [String] = [
            "【多智能体协作室上下文】",
            "你的身份：\(target.name) (@\(target.mentionHandle))" + (target.roleHint.isEmpty ? "" : " — \(target.roleHint)"),
            "当前项目目录：\(projectLocation)"
        ]
        if !peerNames.isEmpty {
            headerLines.append("同窗口协作伙伴：\(peerNames)")
        }

        let cursor = hasExistingSession && lastSeenIndex > 0 && lastSeenIndex <= room.messages.count ? lastSeenIndex : 0
        let completed = room.messages.dropFirst(cursor).filter {
            !$0.isStreaming && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (cursor == 0 || $0.agentProfileId != target.id)
        }
        let slice = completed.suffix(cursor == 0 ? 12 : completed.count)

        // Format shared messages with speaker labels, bounded to maxContextChars
        var transcriptBlocks: [String] = []
        var totalChars = 0
        for msg in slice.reversed() {
            if msg.senderType == .system { continue }
            let speaker: String = switch msg.senderType {
            case .user: "用户"
            case .agent: msg.agentProfileId == target.id ? "\(msg.senderName)（你之前）" : msg.senderName
            case .system: "系统"
            }
            let body = msg.text.count > maxMessageExcerptChars
                ? String(msg.text.prefix(maxMessageExcerptChars)) + "\n…（已截断）"
                : msg.text
            let attNote = msg.attachments.isEmpty
                ? ""
                : "\n（附带文件：\(msg.attachments.map(\.name).joined(separator: "、"))）"
            let block = "[\(speaker)]：\n\(body)\(attNote)"
            if totalChars + block.count > maxContextChars && !transcriptBlocks.isEmpty {
                break
            }
            transcriptBlocks.append(block)
            totalChars += block.count
        }
        transcriptBlocks.reverse()

        var sections: [String] = [headerLines.joined(separator: "\n")]
        if !transcriptBlocks.isEmpty {
            let label = hasExistingSession ? "以下是你上次发言后的最新共享讨论记录：" : "以下是协作室最近的共享讨论记录："
            sections.append(label + "\n\n" + transcriptBlocks.joined(separator: "\n\n---\n\n"))
        }
        sections.append("""
        现在轮到你（\(target.name)）回复。请结合上面的共享上下文直接回应以下请求（无需复述系统头信息）：

        \(currentInstruction)
        """)
        return sections.joined(separator: "\n\n")
    }
}

// MARK: - Persistent Collaboration Room Store

public final class CollabRoomStore: @unchecked Sendable {
    private struct DiskEnvelope: Codable {
        var version: Int = 1
        var rooms: [CollabRoom]
    }

    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.orbitdesk.collab-room-io", qos: .utility)

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("OrbitDesk", isDirectory: true)
                .appendingPathComponent("collab-rooms-v1.json")
        }
    }

    public func loadAll() -> [CollabRoom] {
        let primary = Self.decodeFile(at: fileURL)
        let pendingURL = fileURL.appendingPathExtension("pending-restore")
        if let pending = Self.decodeFile(at: pendingURL), !pending.isEmpty {
            let existingNonEmpty = (primary ?? []).filter { !$0.messages.isEmpty }
            let pendingIds = Set(pending.map(\.id))
            let merged = pending + existingNonEmpty.filter { !pendingIds.contains($0.id) }
            Self.writeToDisk(merged, url: fileURL)
            try? FileManager.default.removeItem(at: pendingURL)
            return merged
        }
        if let primary {
            return primary
        }
        let backupURL = Self.backupURL(for: fileURL)
        if let backupRooms = Self.decodeFile(at: backupURL) {
            return backupRooms
        }
        return []
    }

    private static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("bak")
    }

    private static func decodeFile(at url: URL) -> [CollabRoom]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let env = try? decoder.decode(DiskEnvelope.self, from: data), env.version == 1 else {
            return nil
        }
        // Clear any transient streaming statuses left over from a crash
        return env.rooms.map { room in
            var cleaned = room
            cleaned.messages = room.messages.map { m in
                var mc = m
                mc.status = ""
                return mc
            }
            return cleaned
        }
    }

    public func saveAsync(_ rooms: [CollabRoom]) {
        let url = fileURL
        ioQueue.async {
            Self.writeToDisk(rooms, url: url)
        }
    }

    public func saveSync(_ rooms: [CollabRoom]) {
        let url = fileURL
        ioQueue.sync {
            Self.writeToDisk(rooms, url: url)
        }
    }

    private static func writeToDisk(_ rooms: [CollabRoom], url: URL) {
        let fm = FileManager.default
        // Never clobber an existing room file with an empty array (e.g. shutdown before bootstrap load).
        if rooms.isEmpty, fm.fileExists(atPath: url.path) {
            return
        }
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Preserve the last non-empty message history in a sidecar `.bak` before replacing.
        if let existing = decodeFile(at: url), existing.contains(where: { !$0.messages.isEmpty }) {
            let bak = backupURL(for: url)
            let bakTmp = dir.appendingPathComponent(".\(bak.lastPathComponent).\(UUID().uuidString).tmp")
            if let existingData = try? Data(contentsOf: url) {
                do {
                    try existingData.write(to: bakTmp, options: .atomic)
                    if fm.fileExists(atPath: bak.path) {
                        _ = try fm.replaceItemAt(bak, withItemAt: bakTmp)
                    } else {
                        try fm.moveItem(at: bakTmp, to: bak)
                    }
                } catch {
                    try? fm.removeItem(at: bakTmp)
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(DiskEnvelope(rooms: rooms)) else { return }
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmp)
        }
    }
}
