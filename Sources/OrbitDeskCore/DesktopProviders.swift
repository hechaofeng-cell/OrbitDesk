import Foundation

public enum AvailabilityMode: String, CaseIterable, Sendable {
    case automatic = "自动", enabled = "启用", disabled = "禁用"
    public func allows(detected: Bool) -> Bool {
        self == .enabled || (self == .automatic && detected)
    }
}

public extension AgentKind {
    var profileID: String { self == .codex ? AgentProfile.builtInCodexID : AgentProfile.builtInAntigravityID }
}

public struct SourcedThread: Identifiable, Sendable {
    public let target: AgentTarget
    public let thread: ThreadSummary
    public var id: String { target.id + ":" + thread.id }
}

public struct UnifiedProject: Identifiable, Sendable {
    public var group: ProjectGroup
    public var rows: [SourcedThread]
    public var id: String { group.cwd }

    /// Call once per host, after applying each provider's project visibility rules.
    public static func merge(_ sources: [(AgentTarget, [ProjectGroup])]) -> [Self] {
        var groups = [String: Self]()
        for (target, projects) in sources {
            for project in projects {
                let key = ProjectFilterEngine.projectKey(host: target.host, cwd: project.cwd)
                if groups[key] == nil { groups[key] = Self(group: project, rows: []) }
                groups[key]?.rows.append(contentsOf: project.items.map { SourcedThread(target: target, thread: $0) })
            }
        }
        return groups.values.map { item in
            var result = item
            result.rows.sort { $0.thread.updatedMs == $1.thread.updatedMs ? $0.id < $1.id : $0.thread.updatedMs > $1.thread.updatedMs }
            return result
        }.sorted {
            if $0.group.isPinned != $1.group.isPinned { return $0.group.isPinned }
            let a = $0.rows.first?.thread.updatedMs ?? 0, b = $1.rows.first?.thread.updatedMs ?? 0
            return a == b ? $0.id < $1.id : a > b
        }
    }
}

public struct UsageSample: Codable, Sendable {
    public let agent: String
    public let date: Date
    public let usage: ReplyUsage?
    public init(_ agent: String, date: Date = Date(), usage: ReplyUsage?) {
        self.agent = agent
        self.date = date
        self.usage = usage
    }
}

public struct DailyUsage: Sendable {
    public private(set) var input = 0, output = 0, total = 0, missing = 0, measured = 0
    public static func aggregate(_ samples: [UsageSample], calendar: Calendar = .current) -> [Date: Self] {
        var result = [Date: Self]()
        for sample in samples {
            let day = calendar.startOfDay(for: sample.date)
            guard let u = sample.usage else {
                result[day, default: Self()].missing += 1
                continue
            }
            result[day, default: Self()].input += u.input
            result[day, default: Self()].output += u.output
            result[day, default: Self()].total += u.total
            result[day, default: Self()].measured += 1
        }
        return result
    }
}
