import Foundation
import SQLite3

/// Read only the desktop applications' project and session metadata. Never open a rollout or a conversation database.
public enum LocalSessionIndex {
    private struct Project {
        let id: String
        let name: String
        let primaryRoot: String
        let roots: [String]
    }

    /// Loads local desktop-app-matched session summaries.
    /// Returns `nil` when the desktop app's local metadata index does not exist or has no configured desktop projects,
    /// allowing the caller to fall back cleanly to CLI RPC listing.
    public static func load(agent: AgentKind, source: AgyDataSource, archived: Bool,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [ThreadSummary]? {
        switch agent {
        case .codex:
            return try codex(home.appendingPathComponent(".codex"), archived: archived)
        case .agy:
            return try antigravity(home, source: source)
        }
    }

    private static func rows(_ file: URL, _ query: String) throws -> [[String]] {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        // With a live WAL, always use SQLite's normal snapshot so recent changes are visible.
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI
        let hasWAL = FileManager.default.fileExists(atPath: file.path + "-wal")
        let uri = file.absoluteString + (hasWAL ? "?mode=ro" : "?mode=ro&immutable=1")
        guard sqlite3_open_v2(uri, &handle, flags, nil) == SQLITE_OK else {
            throw CoreError("无法只读打开本机索引：\(file.lastPathComponent)")
        }
        sqlite3_busy_timeout(handle, 200)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(handle, query, -1, &stmt, nil) == SQLITE_OK else {
            throw CoreError("本机索引格式不可用：\(file.lastPathComponent)")
        }
        var result: [[String]] = []
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(stmt)).map { col in
                    sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE: return result
            default: throw CoreError("本机索引正忙，请刷新重试。")
            }
        }
    }

    private static func codex(_ dir: URL, archived: Bool) throws -> [ThreadSummary]? {
        let db = dir.appendingPathComponent("state_5.sqlite")
        guard FileManager.default.fileExists(atPath: db.path) else { return nil }
        let projectRows = try rows(db, """
            SELECT p.id,p.name,r.path FROM projects p JOIN project_roots r ON r.project_id=p.id
            ORDER BY p.position,r.position
            """)
        guard !projectRows.isEmpty else { return nil }

        var projectOrder: [String] = []
        var projectNames: [String: String] = [:]
        var projectRoots: [String: [String]] = [:]
        for row in projectRows {
            let pid = row[0], name = row[1], root = row[2]
            if projectRoots[pid] == nil {
                projectOrder.append(pid)
                projectNames[pid] = name
                projectRoots[pid] = []
            }
            if !projectRoots[pid]!.contains(root) {
                projectRoots[pid]!.append(root)
            }
        }
        let projects: [Project] = projectOrder.compactMap { pid in
            guard let roots = projectRoots[pid], let primary = roots.first else { return nil }
            return Project(id: pid, name: projectNames[pid] ?? "", primaryRoot: primary, roots: roots)
        }

        let settings = try? rows(dir.appendingPathComponent(".codex-global-state.sqlite"), """
            SELECT key,value FROM settings WHERE key IN
            ('thread-project-assignments','projectless-thread-ids','local-projects','unified-sidebar-project-order-v1')
            """)
        var values: [String: Any] = [:]
        for pair in settings ?? [] {
            values[pair[0]] = try? JSONSerialization.jsonObject(with: Data(pair[1].utf8))
        }
        let legacy = values["local-projects"] as? [String: [String: Any]] ?? [:]
        let assignments = values["thread-project-assignments"] as? [String: [String: Any]] ?? [:]
        let excluded = Set(values["projectless-thread-ids"] as? [String] ?? [])
        let order = values["unified-sidebar-project-order-v1"] as? [String] ?? []

        var rootsById: [String: [String]] = [:]
        var rootToProject: [String: Project] = [:]
        for project in projects {
            rootsById[project.id] = project.roots
            for root in project.roots where rootToProject[root] == nil {
                rootToProject[root] = project
            }
        }
        for (id, info) in legacy {
            if let paths = info["rootPaths"] as? [String], !paths.isEmpty {
                rootsById[id] = paths
            }
        }

        let preferredPrimaryRoots: [String] = order
            .filter { $0.hasPrefix("codex:project:") }
            .compactMap { entry -> String? in
                let id = String(entry.dropFirst("codex:project:".count))
                guard let candidateRoots = rootsById[id] else { return nil }
                return candidateRoots.compactMap { rootToProject[$0]?.primaryRoot }.first
            }

        var grouped: [String: [ThreadSummary]] = [:]
        let records = try rows(db, """
            SELECT id,cwd,substr(coalesce(nullif(name,''),title),1,160),
                   coalesce(recency_at_ms,updated_at_ms,updated_at*1000),model,project_id
            FROM threads WHERE archived=\(archived ? 1 : 0) AND attached_thread_parent_id IS NULL
              AND (thread_source IN ('user','agent_created_thread') OR
                   (thread_source IS NULL AND source IN ('vscode','cli','exec')))
            ORDER BY is_pinned DESC,4 DESC
            """)
        for record in records {
            let id = record[0], path = record[1]
            guard !excluded.contains(id), let project = rootToProject[path] else { continue }
            if !record[5].isEmpty {
                guard rootsById[record[5]]?.contains(path) == true else { continue }
            } else if let assigned = assignments[id] {
                guard assigned["projectKind"] as? String == "local",
                      let projectID = assigned["projectId"] as? String,
                      rootsById[projectID]?.contains(path) == true else { continue }
            }
            let item = ThreadSummary(
                id: id,
                title: record[2].isEmpty ? "未命名对话" : record[2],
                cwd: path,
                updatedMs: Double(record[3]) ?? 0,
                model: record[4].isEmpty ? nil : record[4],
                projectName: project.name.isEmpty ? nil : project.name,
                projectRoot: project.primaryRoot == path ? nil : project.primaryRoot
            )
            grouped[project.primaryRoot, default: []].append(item)
        }
        var seen = Set<String>()
        return (preferredPrimaryRoots + projects.map(\.primaryRoot))
            .filter { seen.insert($0).inserted }
            .flatMap { grouped[$0] ?? [] }
    }

    private static func localPath(_ value: String?) -> String? {
        guard let value, let url = URL(string: value), url.isFileURL,
              url.host?.isEmpty != false || url.host == "localhost", url.path.hasPrefix("/") else { return nil }
        return url.path
    }

    private static func antigravity(_ home: URL, source: AgyDataSource) throws -> [ThreadSummary]? {
        let gemini = home.appendingPathComponent(".gemini")
        let config = gemini.appendingPathComponent("config/projects")
        var projectsById: [String: Project] = [:]
        var projectsByPath: [String: Project] = [:]
        let fm = FileManager.default
        let projectFiles = ((try? fm.contentsOfDirectory(at: config, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var parsedProjects: [Project] = []
        for file in projectFiles {
            guard let data = try? Data(contentsOf: file),
                  let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = info["id"] as? String, let name = info["name"] as? String,
                  let group = info["projectResources"] as? [String: Any],
                  let resources = group["resources"] as? [[String: Any]] else { continue }
            var roots: [String] = []
            for resource in resources {
                let git = resource["gitFolder"] as? [String: Any]
                if let path = localPath((resource["folderUri"] ?? git?["folderUri"]) as? String),
                   !roots.contains(path) {
                    roots.append(path)
                }
            }
            guard let primary = roots.first else { continue }
            let project = Project(id: id, name: name, primaryRoot: primary, roots: roots)
            parsedProjects.append(project)
            projectsById[id] = project
        }
        // Prefer single-root projects when mapping path -> project (for CLI matching) so multi-resource
        // projects sharing a secondary gitFolder never shadow the primary project for that path.
        for project in parsedProjects.sorted(by: { ($0.roots.count, $0.id) < ($1.roots.count, $1.id) }) {
            for root in project.roots where projectsByPath[root] == nil {
                projectsByPath[root] = project
            }
        }

        var ids = Set<String>()
        var items: [ThreadSummary] = []
        var loaded = false
        for dir in source.dataDirs {
            let base = gemini.appendingPathComponent(dir.rawValue)
            let db = base.appendingPathComponent("conversation_summaries.db")
            guard fm.fileExists(atPath: db.path) else { continue }
            let records = try rows(db, """
                SELECT conversation_id,substr(title,1,160),workspace_uris,project_id,app_data_dir,
                       round((julianday(last_modified_time)-2440587.5)*86400000),pinned
                FROM conversation_summaries s
                WHERE non_top_level=0 AND step_count>0 AND coalesce(parent_conversation_id,'')=''
                  AND NOT EXISTS (SELECT 1 FROM conversations_fts_content f
                                  WHERE f.c0=s.conversation_id AND f.c7=1)
                ORDER BY pinned DESC,last_modified_time DESC
                """)
            loaded = true
            for row in records {
                guard row[4] == dir.rawValue, UUID(uuidString: row[0]) != nil,
                      let urls = try? JSONDecoder().decode([String].self, from: Data(row[2].utf8)),
                      let path = localPath(urls.first),
                      !ProjectFilterEngine.isTempOrScratchPath(path) else { continue }
                let matchedProject: Project?
                if dir == .desktop {
                    guard let proj = projectsById[row[3]], proj.roots.contains(path) else { continue }
                    matchedProject = proj
                } else {
                    let proj = projectsByPath[path]
                    if source == .all && proj == nil { continue }
                    matchedProject = proj
                }
                guard ["db", "pb"].contains(where: { fm.fileExists(atPath: base.appendingPathComponent("conversations/\(row[0]).\($0)").path) }),
                      ids.insert(row[0]).inserted else { continue }
                let item = ThreadSummary(
                    id: row[0],
                    title: row[1].isEmpty ? "未命名对话" : row[1],
                    cwd: path,
                    updatedMs: Double(row[5]) ?? 0,
                    sourceDataDir: dir,
                    projectName: matchedProject?.name,
                    projectRoot: (matchedProject != nil && matchedProject!.primaryRoot != path) ? matchedProject!.primaryRoot : nil
                )
                items.append(item)
            }
        }
        guard loaded else { return nil }
        return items
    }
}
