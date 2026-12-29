import Foundation

public struct NoteHeading: Identifiable, Hashable, Sendable {
    public let id: String
    public let level: Int
    public let title: String

    public init(index: Int, level: Int, title: String) {
        self.id = "\(index)-\(level)-\(title)"
        self.level = level
        self.title = title
    }
}

public struct NoteItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { relativePath }
    public var relativePath: String
    public var title: String
    public var folder: String
    public var tags: [String]
    public var pinned: Bool
    public var body: String
    public var createdAt: Date
    public var updatedAt: Date
    public var appleNoteId: String?
    public var appleNoteSyncedAt: Date?

    public var isLinkedToAppleNotes: Bool {
        !(appleNoteId?.isEmpty ?? true)
    }

    public init(
        relativePath: String,
        title: String,
        folder: String = "",
        tags: [String] = [],
        pinned: Bool = false,
        body: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        appleNoteId: String? = nil,
        appleNoteSyncedAt: Date? = nil
    ) {
        self.relativePath = relativePath
        self.title = title
        self.folder = folder
        self.tags = tags
        self.pinned = pinned
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.appleNoteId = appleNoteId
        self.appleNoteSyncedAt = appleNoteSyncedAt
    }

    public var excerpt: String {
        let plain = body
            .replacingOccurrences(of: #"(?m)^#+\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(plain.prefix(120))
    }

    public var wordCount: Int {
        body.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
    }

    public var headings: [NoteHeading] {
        var out: [NoteHeading] = []
        var inCode = false
        for (idx, rawLine) in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
                continue
            }
            guard !inCode, trimmed.hasPrefix("#") else { continue }
            let level = trimmed.prefix(while: { $0 == "#" }).count
            if level >= 1 && level <= 4 {
                let rest = trimmed.dropFirst(level)
                if rest.first == " " {
                    let headingText = rest.dropFirst().trimmingCharacters(in: .whitespaces)
                    if !headingText.isEmpty {
                        out.append(NoteHeading(index: idx, level: level, title: headingText))
                    }
                }
            }
        }
        return out
    }

    /// Extracts outgoing `[[Target Note]]` wiki-links.
    public var wikiLinks: [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[([^\[\]\n]+)\]\]"#) else { return [] }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        var seen = Set<String>()
        var links: [String] = []
        for match in regex.matches(in: body, range: range) {
            if let r = Range(match.range(at: 1), in: body) {
                let target = body[r].split(separator: "|").first.map(String.init)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !target.isEmpty && !seen.contains(target) {
                    seen.insert(target)
                    links.append(target)
                }
            }
        }
        return links
    }
}

public struct TodoSubtask: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var title: String
    public var completed: Bool

    public init(id: UUID = UUID(), title: String, completed: Bool = false) {
        self.id = id
        self.title = title
        self.completed = completed
    }
}

public enum TodoPriority: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case low
    case medium
    case high

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        }
    }
}

public struct TodoItem: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var completed: Bool
    public var priority: TodoPriority
    public var dueDate: Date?
    public var projectTag: String
    public var subtasks: [TodoSubtask]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        notes: String = "",
        completed: Bool = false,
        priority: TodoPriority = .medium,
        dueDate: Date? = nil,
        projectTag: String = "",
        subtasks: [TodoSubtask] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.completed = completed
        self.priority = priority
        self.dueDate = dueDate
        self.projectTag = projectTag
        self.subtasks = subtasks
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var progress: Double {
        if subtasks.isEmpty { return completed ? 1.0 : 0.0 }
        let done = subtasks.filter(\.completed).count
        return Double(done) / Double(subtasks.count)
    }

    public var isDueToday: Bool {
        guard let dueDate else { return false }
        return Calendar.current.isDateInToday(dueDate)
    }

    public var isOverdue: Bool {
        guard let dueDate, !completed else { return false }
        return Calendar.current.startOfDay(for: dueDate) < Calendar.current.startOfDay(for: Date())
    }
}

public struct BackupStats: Equatable, Sendable {
    public let zipPath: String
    public let fileCount: Int
    public let sizeBytes: Int64

    public init(zipPath: String, fileCount: Int, sizeBytes: Int64) {
        self.zipPath = zipPath
        self.fileCount = fileCount
        self.sizeBytes = sizeBytes
    }
}
