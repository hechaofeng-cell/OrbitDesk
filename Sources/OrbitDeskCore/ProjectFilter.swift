import Foundation

/// Persisted sidebar project filtering, pinning, and hide/ignore rules.
public struct ProjectFilterPreferences: Codable, Equatable, Sendable {
    /// Automatically hide OS temp folders (`/tmp`, `/var/folders`), OrbitDesk internal scratch folders,
    /// and dated one-off chat directories (`~/Documents/Codex/YYYY-MM-DD/...`, `WorkBuddy AI/YYYY-MM-DD...`).
    public var hideTempAndScratch: Bool
    /// Hide local projects whose directory no longer exists on disk.
    public var hideMissingDirectories: Bool
    /// Show only pinned projects (unless "temporarily show all" is toggled on).
    public var onlyPinned: Bool
    /// Hide unpinned projects that only have a single conversation.
    public var hideSingleThreadProjects: Bool
    /// Restrict unpinned projects to those active within the last N days (`0` = no limit, `7`, `30`).
    public var recentDaysLimit: Int
    /// Pinned project keys (`host|normalizedPath`). Pinned projects float to the top and bypass auto-hiding.
    public var pinnedProjects: [String]
    /// Explicitly hidden project keys (`host|normalizedPath`). Hidden from sidebar without deleting history.
    public var hiddenProjects: [String]
    /// Ignored parent directory prefix keys (`host|normalizedPrefixPath`). Hides the folder and all descendants.
    public var ignoredPrefixes: [String]

    public init(
        hideTempAndScratch: Bool = true,
        hideMissingDirectories: Bool = true,
        onlyPinned: Bool = false,
        hideSingleThreadProjects: Bool = false,
        recentDaysLimit: Int = 0,
        pinnedProjects: [String] = [],
        hiddenProjects: [String] = [],
        ignoredPrefixes: [String] = []
    ) {
        self.hideTempAndScratch = hideTempAndScratch
        self.hideMissingDirectories = hideMissingDirectories
        self.onlyPinned = onlyPinned
        self.hideSingleThreadProjects = hideSingleThreadProjects
        self.recentDaysLimit = recentDaysLimit
        self.pinnedProjects = pinnedProjects
        self.hiddenProjects = hiddenProjects
        self.ignoredPrefixes = ignoredPrefixes
    }

    private enum CodingKeys: String, CodingKey {
        case hideTempAndScratch
        case hideMissingDirectories
        case onlyPinned
        case hideSingleThreadProjects
        case recentDaysLimit
        case pinnedProjects
        case hiddenProjects
        case ignoredPrefixes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hideTempAndScratch = try c.decodeIfPresent(Bool.self, forKey: .hideTempAndScratch) ?? true
        self.hideMissingDirectories = try c.decodeIfPresent(Bool.self, forKey: .hideMissingDirectories) ?? true
        self.onlyPinned = try c.decodeIfPresent(Bool.self, forKey: .onlyPinned) ?? false
        self.hideSingleThreadProjects = try c.decodeIfPresent(Bool.self, forKey: .hideSingleThreadProjects) ?? false
        self.recentDaysLimit = try c.decodeIfPresent(Int.self, forKey: .recentDaysLimit) ?? 0
        self.pinnedProjects = try c.decodeIfPresent([String].self, forKey: .pinnedProjects) ?? []
        self.hiddenProjects = try c.decodeIfPresent([String].self, forKey: .hiddenProjects) ?? []
        self.ignoredPrefixes = try c.decodeIfPresent([String].self, forKey: .ignoredPrefixes) ?? []
    }

    /// True when the user enabled stricter filters or added manual hide/ignore rules beyond defaults.
    public var hasCustomActiveFilters: Bool {
        onlyPinned
            || hideSingleThreadProjects
            || recentDaysLimit > 0
            || !hiddenProjects.isEmpty
            || !ignoredPrefixes.isEmpty
    }

    /// True when all filter toggles match factory defaults (pins are preserved when resetting filters).
    public var hasNonDefaultFilterSettings: Bool {
        !hideTempAndScratch
            || !hideMissingDirectories
            || onlyPinned
            || hideSingleThreadProjects
            || recentDaysLimit != 0
            || !hiddenProjects.isEmpty
            || !ignoredPrefixes.isEmpty
    }

    public var hiddenRuleCount: Int {
        hiddenProjects.count + ignoredPrefixes.count
    }
}

public struct ProjectGroup: Identifiable, Hashable, Sendable {
    public var cwd: String
    public var folderName: String
    public var existsOnDisk: Bool
    public var isPinned: Bool
    public var isExplicitlyHidden: Bool
    public var isTempOrScratch: Bool
    public var items: [ThreadSummary]

    public var id: String { cwd }

    public init(
        cwd: String,
        folderName: String,
        existsOnDisk: Bool,
        isPinned: Bool,
        isExplicitlyHidden: Bool,
        isTempOrScratch: Bool,
        items: [ThreadSummary]
    ) {
        self.cwd = cwd
        self.folderName = folderName
        self.existsOnDisk = existsOnDisk
        self.isPinned = isPinned
        self.isExplicitlyHidden = isExplicitlyHidden
        self.isTempOrScratch = isTempOrScratch
        self.items = items
    }
}

public struct ProjectFilterResult: Sendable {
    public var groups: [ProjectGroup]
    public var visibleThreadCount: Int
    public var filteredOutProjectCount: Int
    public var filteredOutThreadCount: Int

    public init(
        groups: [ProjectGroup],
        visibleThreadCount: Int,
        filteredOutProjectCount: Int,
        filteredOutThreadCount: Int
    ) {
        self.groups = groups
        self.visibleThreadCount = visibleThreadCount
        self.filteredOutProjectCount = filteredOutProjectCount
        self.filteredOutThreadCount = filteredOutThreadCount
    }
}

public enum ProjectFilterEngine {
    private static let standardHomeSubfolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Library",
        "Movies", "Music", "Pictures", "Public", "Applications"
    ]

    public static func normalizePath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == "/" { return "/" }
        var result = trimmed
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    public static func projectKey(host: String, cwd: String) -> String {
        "\(host)|\(normalizePath(cwd))"
    }

    public static func parseProjectKey(_ key: String) -> (host: String, path: String) {
        guard let sep = key.firstIndex(of: "|") else {
            return ("", normalizePath(key))
        }
        let host = String(key[..<sep])
        let path = normalizePath(String(key[key.index(after: sep)...]))
        return (host, path)
    }

    public static func displayLabel(forKey key: String) -> String {
        let (host, path) = parseProjectKey(key)
        let folder = path == "/" ? "/" : (path as NSString).lastPathComponent
        let base = folder.isEmpty ? path : folder
        return host.isEmpty ? base : "\(host) · \(base)"
    }

    /// Detects OS temp paths, OrbitDesk/Codex internal scratch directories, and auto-generated dated one-off chat folders.
    public static func isTempOrScratchPath(_ rawPath: String) -> Bool {
        let path = normalizePath(rawPath)
        guard !path.isEmpty else { return false }

        // 1. OS temporary directories (local macOS & remote Linux)
        let tempPrefixes = [
            "/tmp",
            "/private/tmp",
            "/var/tmp",
            "/private/var/tmp",
            "/var/folders",
            "/private/var/folders"
        ]
        for prefix in tempPrefixes {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return true
            }
        }

        // 2. Internal app scratch & git worktree paths (current OrbitDesk & legacy DeskSill Agent)
        if path.contains("/Library/Application Support/OrbitDesk/chat/")
            || path.hasSuffix("/Library/Application Support/OrbitDesk/chat/Projects")
            || path.contains("/Library/Application Support/DeskSill Agent/chat/")
            || path.hasSuffix("/Library/Application Support/DeskSill Agent/chat/Projects")
            || path.contains("/.codex/worktrees/") {
            return true
        }

        // 3. Auto-generated dated scratch folders from Codex desktop / WorkBuddy AI
        if let range = path.range(of: "/Documents/Codex/") {
            let tail = path[range.upperBound...]
            if startsWithISODate(tail) {
                return true
            }
        }
        if let range = path.range(of: "/WorkBuddy AI/") {
            let tail = path[range.upperBound...]
            if startsWithISODate(tail) {
                return true
            }
        }

        return false
    }

    /// Returns a safe parent folder suitable for the one-click "hide entire parent directory" action,
    /// guarding against hiding `/` or top-level home directories (`~`, `~/Documents`, `~/Desktop`, etc.).
    public static func hideableParentDirectory(for rawPath: String) -> String? {
        let path = normalizePath(rawPath)
        guard !path.isEmpty && path != "/" else { return nil }
        let parent = normalizePath((path as NSString).deletingLastPathComponent)
        guard !parent.isEmpty && parent != "/" && parent != path else { return nil }

        let comps = parent.split(separator: "/").map(String.init)
        // Guard `/tmp`, `/Users`, `/Users/<name>`, `/home/<name>`, `/Volumes/<name>`
        if comps.count <= 2 {
            return nil
        }
        // Guard standard macOS home subfolders like `/Users/<name>/Documents` or `/Users/<name>/Desktop`
        if comps.count == 3, (comps[0] == "Users" || comps[0] == "home"), standardHomeSubfolders.contains(comps[2]) {
            return nil
        }
        return parent
    }

    public static func matchesIgnoredPrefix(host: String, cwd: String, ignoredPrefixes: [String]) -> Bool {
        let normCwd = normalizePath(cwd)
        guard !normCwd.isEmpty else { return false }
        for key in ignoredPrefixes {
            let (pHost, pPath) = parseProjectKey(key)
            guard pHost == host, !pPath.isEmpty else { continue }
            if normCwd == pPath || normCwd.hasPrefix(pPath == "/" ? "/" : pPath + "/") {
                return true
            }
        }
        return false
    }

    public static func filterAndGroup(
        threads: [ThreadSummary],
        target: AgentTarget,
        filterText: String,
        preferences: ProjectFilterPreferences,
        directoryExistsCache: [String: Bool],
        showAllOverride: Bool = false,
        nowMs: Double = Date().timeIntervalSince1970 * 1000
    ) -> ProjectFilterResult {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isLocal = !target.isRemote
        let pinnedSet = Set(preferences.pinnedProjects)
        let hiddenSet = Set(preferences.hiddenProjects)

        var order: [String] = []
        var grouped: [String: [ThreadSummary]] = [:]
        for thread in threads {
            let groupCwd = (thread.projectRoot?.isEmpty == false) ? thread.projectRoot! : thread.cwd
            if grouped[groupCwd] == nil {
                order.append(groupCwd)
                grouped[groupCwd] = []
            }
            grouped[groupCwd]?.append(thread)
        }

        let cutoffMs: Double = preferences.recentDaysLimit > 0
            ? nowMs - Double(preferences.recentDaysLimit) * 86_400_000.0
            : 0

        var pinnedGroups: [ProjectGroup] = []
        var regularGroups: [ProjectGroup] = []
        var filteredOutProjects = 0
        var filteredOutThreads = 0

        for cwd in order {
            let allItems = grouped[cwd] ?? []
            let key = projectKey(host: target.host, cwd: cwd)
            let exists = !isLocal || (directoryExistsCache[cwd] ?? true)
            let isPinned = pinnedSet.contains(key)
            let isExplicitlyHidden = hiddenSet.contains(key)
                || matchesIgnoredPrefix(host: target.host, cwd: cwd, ignoredPrefixes: preferences.ignoredPrefixes)
            let isTemp = isTempOrScratchPath(cwd)
            let latestMs = allItems.reduce(0.0) { max($0, $1.updatedMs) }

            let hiddenByFilter: Bool
            if showAllOverride {
                hiddenByFilter = false
            } else if isExplicitlyHidden {
                hiddenByFilter = true
            } else if isLocal && preferences.hideMissingDirectories && !exists {
                hiddenByFilter = true
            } else if preferences.onlyPinned && !isPinned {
                hiddenByFilter = true
            } else if !isPinned {
                if preferences.hideTempAndScratch && isTemp {
                    hiddenByFilter = true
                } else if preferences.hideSingleThreadProjects && allItems.count < 2 {
                    hiddenByFilter = true
                } else if cutoffMs > 0 && latestMs < cutoffMs {
                    hiddenByFilter = true
                } else {
                    hiddenByFilter = false
                }
            } else {
                hiddenByFilter = false
            }

            if hiddenByFilter {
                filteredOutProjects += 1
                filteredOutThreads += allItems.count
                continue
            }

            let visibleItems: [ThreadSummary]
            if query.isEmpty {
                visibleItems = allItems
            } else {
                visibleItems = allItems.filter {
                    ($0.title + " " + $0.cwd + " " + ($0.projectName ?? "")).lowercased().contains(query)
                }
            }
            guard !visibleItems.isEmpty else { continue }

            let folderName = allItems.first?.folderName ?? (cwd.isEmpty ? "未指定项目" : (cwd as NSString).lastPathComponent)
            let group = ProjectGroup(
                cwd: cwd,
                folderName: folderName,
                existsOnDisk: exists,
                isPinned: isPinned,
                isExplicitlyHidden: isExplicitlyHidden,
                isTempOrScratch: isTemp,
                items: visibleItems
            )
            if isPinned {
                pinnedGroups.append(group)
            } else {
                regularGroups.append(group)
            }
        }

        let allGroups = pinnedGroups + regularGroups
        let visibleCount = allGroups.reduce(0) { $0 + $1.items.count }
        return ProjectFilterResult(
            groups: allGroups,
            visibleThreadCount: visibleCount,
            filteredOutProjectCount: filteredOutProjects,
            filteredOutThreadCount: filteredOutThreads
        )
    }

    private static func startsWithISODate(_ s: Substring) -> Bool {
        guard s.count >= 10 else { return false }
        let chars = Array(s.prefix(10))
        return chars[0].isASCII && chars[0].isNumber
            && chars[1].isASCII && chars[1].isNumber
            && chars[2].isASCII && chars[2].isNumber
            && chars[3].isASCII && chars[3].isNumber
            && chars[4] == "-"
            && chars[5].isASCII && chars[5].isNumber
            && chars[6].isASCII && chars[6].isNumber
            && chars[7] == "-"
            && chars[8].isASCII && chars[8].isNumber
            && chars[9].isASCII && chars[9].isNumber
    }
}
