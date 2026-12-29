import Foundation
import SQLite3
import Testing
@testable import OrbitDeskCore

@Suite("Local desktop session index and pool cancellation")
struct LocalSessionIndexTests {
    private func execSQL(_ dbURL: URL, _ sql: String) throws {
        try FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(dbURL.path, &handle) == SQLITE_OK else {
            throw CoreError("Failed to open test sqlite DB at \(dbURL.path)")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQL error"
            sqlite3_free(errMsg)
            throw CoreError(msg)
        }
    }

    @Test("Codex index matches saved desktop projects, merges multi-root projects, and respects sidebar order")
    func codexIndexMatchesSavedProjectsAndMergesMultiRoot() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("orbitdesk-idx-codex-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }

        // Missing desktop index returns nil so callers can fall back to CLI RPC
        #expect(try LocalSessionIndex.load(agent: .codex, source: .all, archived: false, home: home) == nil)

        let codexDir = home.appendingPathComponent(".codex")
        try execSQL(codexDir.appendingPathComponent("state_5.sqlite"), """
            CREATE TABLE projects (id TEXT PRIMARY KEY, name TEXT, position INTEGER);
            CREATE TABLE project_roots (project_id TEXT, position INTEGER, path TEXT);
            CREATE TABLE threads (
                id TEXT PRIMARY KEY, cwd TEXT, name TEXT, title TEXT,
                recency_at_ms INTEGER, updated_at_ms INTEGER, updated_at INTEGER,
                model TEXT, project_id TEXT, archived INTEGER,
                attached_thread_parent_id TEXT, thread_source TEXT, source TEXT, is_pinned INTEGER
            );
            INSERT INTO projects VALUES ('p-beta', 'Beta', 1);
            INSERT INTO projects VALUES ('p-alpha', 'Alpha', 2);
            INSERT INTO project_roots VALUES ('p-beta', 0, '/work/beta');
            INSERT INTO project_roots VALUES ('p-beta', 1, '/work/beta-old');
            INSERT INTO project_roots VALUES ('p-alpha', 0, '/work/alpha');

            INSERT INTO threads VALUES ('t-alpha', '/work/alpha', 'Alpha Chat', '', 2000, 2000, 2, 'gpt-5', NULL, 0, NULL, 'user', 'vscode', 0);
            INSERT INTO threads VALUES ('t-beta-1', '/work/beta', 'Beta Primary', '', 3000, 3000, 3, 'gpt-5', NULL, 0, NULL, 'user', 'vscode', 0);
            INSERT INTO threads VALUES ('t-beta-2', '/work/beta-old', 'Beta Legacy', '', 1500, 1500, 1, 'gpt-5', NULL, 0, NULL, 'user', 'vscode', 0);
            INSERT INTO threads VALUES ('t-projectless', '/work/beta-old', 'Excluded', '', 4000, 4000, 4, 'gpt-5', NULL, 0, NULL, 'user', 'vscode', 0);
            INSERT INTO threads VALUES ('t-scratch', '/tmp/scratch', 'Scratch', '', 5000, 5000, 5, 'gpt-5', NULL, 0, NULL, 'user', 'vscode', 0);
            INSERT INTO threads VALUES ('t-subagent', '/work/alpha', 'Subagent', '', 6000, 6000, 6, 'gpt-5', NULL, 0, NULL, 'subagent', 'vscode', 0);
            INSERT INTO threads VALUES ('t-archived', '/work/alpha', 'Archived', '', 7000, 7000, 7, 'gpt-5', NULL, 1, NULL, 'user', 'vscode', 0);
            """)

        try execSQL(codexDir.appendingPathComponent(".codex-global-state.sqlite"), """
            CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO settings VALUES ('unified-sidebar-project-order-v1', '["codex:project:p-alpha","codex:project:p-beta"]');
            INSERT INTO settings VALUES ('projectless-thread-ids', '["t-projectless"]');
            """)

        let active = try #require(try LocalSessionIndex.load(agent: .codex, source: .all, archived: false, home: home))
        #expect(active.map(\.id) == ["t-alpha", "t-beta-1", "t-beta-2"])
        let legacy = try #require(active.first { $0.id == "t-beta-2" })
        #expect(legacy.cwd == "/work/beta-old")
        #expect(legacy.projectRoot == "/work/beta")
        #expect(legacy.projectName == "Beta")

        // Grouping collapses multi-root project Beta into ONE group under its primary root
        let grouped = ProjectFilterEngine.filterAndGroup(
            threads: active,
            target: AgentTarget(agent: .codex, host: ""),
            filterText: "",
            preferences: ProjectFilterPreferences(),
            directoryExistsCache: [:]
        )
        #expect(grouped.groups.map(\.folderName) == ["Alpha", "Beta"])
        #expect(grouped.groups.map(\.cwd) == ["/work/alpha", "/work/beta"])
        #expect(grouped.groups[1].items.map(\.id) == ["t-beta-1", "t-beta-2"])

        let archived = try #require(try LocalSessionIndex.load(agent: .codex, source: .all, archived: true, home: home))
        #expect(archived.map(\.id) == ["t-archived"])
    }

    @Test("Antigravity index resolves desktop projects by ID even when two projects share a gitFolder")
    func antigravityIndexSharedGitFolderDoesNotShadowProject() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("orbitdesk-idx-agy-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }

        let configDir = home.appendingPathComponent(".gemini/config/projects")
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)

        let smsJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "SMS",
          "projectResources": {
            "resources": [
              { "gitFolder": { "folderUri": "file:///work/zaxiang/SMS" } }
            ]
          }
        }
        """
        // Sorts after 0001-sms.json and also references /work/zaxiang/SMS as a secondary gitFolder.
        let forwardJSON = """
        {
          "id": "99999999-9999-9999-9999-999999999999",
          "name": "Forward",
          "projectResources": {
            "resources": [
              { "folderUri": "file:///work/zaxiang/Forward" },
              { "gitFolder": { "folderUri": "file:///work/zaxiang/SMS" } }
            ]
          }
        }
        """
        try Data(smsJSON.utf8).write(to: configDir.appendingPathComponent("0001-sms.json"))
        try Data(forwardJSON.utf8).write(to: configDir.appendingPathComponent("9999-forward.json"))

        let idSMS = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let idArchived = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let idMissingFile = "cccccccc-cccc-cccc-cccc-cccccccccccc"
        let idCLISaved = "dddddddd-dddd-dddd-dddd-dddddddddddd"
        let idCLIOnly = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
        let idCLITemp = "ffffffff-ffff-ffff-ffff-ffffffffffff"

        let desktopBase = home.appendingPathComponent(".gemini/antigravity")
        try fm.createDirectory(at: desktopBase.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        try Data().write(to: desktopBase.appendingPathComponent("conversations/\(idSMS).pb"))
        try Data().write(to: desktopBase.appendingPathComponent("conversations/\(idArchived).pb"))

        try execSQL(desktopBase.appendingPathComponent("conversation_summaries.db"), """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT, title TEXT, workspace_uris TEXT, project_id TEXT,
                app_data_dir TEXT, last_modified_time TEXT, pinned INTEGER,
                non_top_level INTEGER, step_count INTEGER, parent_conversation_id TEXT
            );
            CREATE TABLE conversations_fts_content (c0 TEXT, c7 INTEGER);
            INSERT INTO conversation_summaries VALUES ('\(idSMS)', 'SMS Active', '["file:///work/zaxiang/SMS"]', '11111111-1111-1111-1111-111111111111', 'antigravity', '2026-12-29T10:00:00Z', 0, 0, 5, '');
            INSERT INTO conversation_summaries VALUES ('\(idArchived)', 'SMS Archived', '["file:///work/zaxiang/SMS"]', '11111111-1111-1111-1111-111111111111', 'antigravity', '2026-12-29T09:00:00Z', 0, 0, 5, '');
            INSERT INTO conversation_summaries VALUES ('\(idMissingFile)', 'SMS Missing', '["file:///work/zaxiang/SMS"]', '11111111-1111-1111-1111-111111111111', 'antigravity', '2026-12-29T08:00:00Z', 0, 0, 5, '');
            INSERT INTO conversations_fts_content VALUES ('\(idArchived)', 1);
            """)

        let cliBase = home.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: cliBase.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        try Data().write(to: cliBase.appendingPathComponent("conversations/\(idCLISaved).db"))
        try Data().write(to: cliBase.appendingPathComponent("conversations/\(idCLIOnly).db"))
        try Data().write(to: cliBase.appendingPathComponent("conversations/\(idCLITemp).db"))

        try execSQL(cliBase.appendingPathComponent("conversation_summaries.db"), """
            CREATE TABLE conversation_summaries (
                conversation_id TEXT, title TEXT, workspace_uris TEXT, project_id TEXT,
                app_data_dir TEXT, last_modified_time TEXT, pinned INTEGER,
                non_top_level INTEGER, step_count INTEGER, parent_conversation_id TEXT
            );
            CREATE TABLE conversations_fts_content (c0 TEXT, c7 INTEGER);
            INSERT INTO conversation_summaries VALUES ('\(idCLISaved)', 'CLI In SMS', '["file:///work/zaxiang/SMS"]', 'default-cli-project', 'antigravity-cli', '2026-12-29T11:00:00Z', 0, 0, 3, '');
            INSERT INTO conversation_summaries VALUES ('\(idCLIOnly)', 'CLI Standalone', '["file:///work/other-cli"]', 'default-cli-project', 'antigravity-cli', '2026-12-29T10:30:00Z', 0, 0, 3, '');
            INSERT INTO conversation_summaries VALUES ('\(idCLITemp)', 'CLI Temp', '["file:///tmp/scratch"]', 'default-cli-project', 'antigravity-cli', '2026-12-29T12:00:00Z', 0, 0, 3, '');
            """)

        let desktop = try #require(try LocalSessionIndex.load(agent: .agy, source: .desktop, archived: false, home: home))
        #expect(desktop.map(\.id) == [idSMS])
        #expect(desktop.first?.projectName == "SMS")

        let cli = try #require(try LocalSessionIndex.load(agent: .agy, source: .cli, archived: false, home: home))
        #expect(cli.map(\.id) == [idCLISaved, idCLIOnly])
        #expect(cli.first?.projectName == "SMS")

        let all = try #require(try LocalSessionIndex.load(agent: .agy, source: .all, archived: false, home: home))
        #expect(all.map(\.id) == [idSMS, idCLISaved])
    }

    private final class StallingMockTransport: AgentTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var onLine: (@Sendable (String) -> Void)?
        private var onClose: (@Sendable () -> Void)?
        private var closed = false
        private let stallThreadId: String?
        private let agent: AgentKind
        var closeCount = 0

        init(agent: AgentKind, stallThreadId: String?) {
            self.agent = agent
            self.stallThreadId = stallThreadId
        }

        func start(
            onStdoutLine: @escaping @Sendable (String) -> Void,
            onStderrText: @escaping @Sendable (String) -> Void,
            onClose: @escaping @Sendable () -> Void
        ) throws {
            lock.withLock {
                self.onLine = onStdoutLine
                self.onClose = onClose
            }
        }

        func writeLine(_ line: String) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? Int,
                  let method = obj["method"] as? String else { return }
            let params = obj["params"] as? [String: Any] ?? [:]

            if method == "initialize" {
                if agent == .codex {
                    emit(["jsonrpc": "2.0", "id": id, "result": ["agentCapabilities": [:]]])
                } else {
                    emit(["jsonrpc": "2.0", "id": id, "result": ["agentCapabilities": ["loadSession": true]]])
                }
            } else if method == "thread/read" {
                let tid = params["threadId"] as? String ?? ""
                if tid == stallThreadId { return } // deliberately stall
                emit([
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "thread": [
                            "id": tid,
                            "title": "Loaded \(tid)",
                            "cwd": "/work/a",
                            "updatedAt": 1700000000,
                            "turns": [[
                                "id": "turn-1",
                                "items": [["type": "agentMessage", "text": "hello \(tid)"]]
                            ]]
                        ]
                    ]
                ])
            } else if method == "session/load" {
                let sid = params["sessionId"] as? String ?? ""
                if sid == stallThreadId { return } // deliberately stall
                emit([
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": [
                        "sessionId": sid,
                        "update": [
                            "sessionUpdate": "agent_message_chunk",
                            "content": ["type": "text", "text": "agy \(sid)"]
                        ]
                    ]
                ])
                emit(["jsonrpc": "2.0", "id": id, "result": [:]])
            }
        }

        private func emit(_ obj: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: obj),
                  let str = String(data: data, encoding: .utf8) else { return }
            let cb = lock.withLock { closed ? nil : onLine }
            DispatchQueue.global().async { cb?(str) }
        }

        func closeGracefully() {
            let cb: (@Sendable () -> Void)? = lock.withLock {
                if closed { return nil }
                closed = true
                closeCount += 1
                return onClose
            }
            DispatchQueue.global().async { cb?() }
        }
    }

    @Test("PersistentAgentPool cancels queued waiters and stalled reads promptly without poisoning subsequent reads")
    func persistentPoolCancellationRecoversCleanly() async throws {
        let targetCodex = AgentTarget(agent: .codex, host: "")
        let pool = PersistentAgentPool(transportFactory: { key, _, _, _, _ in
            StallingMockTransport(agent: key.target.agent, stallThreadId: "stall-1")
        })
        defer { Task { await pool.closeAll() } }

        // 1. Start a stalled read on Codex
        let stalledTask = Task {
            try await pool.execute(
                request: AgentRequest(target: targetCodex, action: .read(id: "stall-1", cwd: "/work/a")),
                workingDirectory: "/tmp",
                knownHosts: [],
                socket: nil
            )
        }
        try await Task.sleep(for: .milliseconds(80))

        // 2. Queue a second read behind the stalled one and cancel the waiter immediately
        let queuedTask = Task {
            try await pool.execute(
                request: AgentRequest(target: targetCodex, action: .read(id: "fast-2", cwd: "/work/a")),
                workingDirectory: "/tmp",
                knownHosts: [],
                socket: nil
            )
        }
        try await Task.sleep(for: .milliseconds(50))
        let cancelQueuedStart = Date()
        queuedTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await queuedTask.value
        }
        #expect(Date().timeIntervalSince(cancelQueuedStart) < 1.0)

        // 3. Cancel the stalled in-flight read
        let cancelStalledStart = Date()
        stalledTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await stalledTask.value
        }
        #expect(Date().timeIntervalSince(cancelStalledStart) < 1.0)

        // 4. Subsequent Codex read succeeds cleanly on the pool
        let nextCodex = try await pool.execute(
            request: AgentRequest(target: targetCodex, action: .read(id: "fast-3", cwd: "/work/a")),
            workingDirectory: "/tmp",
            knownHosts: [],
            socket: nil
        )
        #expect(nextCodex.messages?.first?.text == "hello fast-3")

        // 5. Same cancellation recovery for Antigravity session/load (evicts & reconnects cleanly)
        let targetAgy = AgentTarget(agent: .agy, host: "")
        let agyStall = Task {
            try await pool.execute(
                request: AgentRequest(target: targetAgy, action: .read(id: "stall-1", cwd: "/work/a"), agyDataDir: .desktop),
                workingDirectory: "/tmp",
                knownHosts: [],
                socket: nil
            )
        }
        try await Task.sleep(for: .milliseconds(80))
        agyStall.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await agyStall.value
        }
        let nextAgy = try await pool.execute(
            request: AgentRequest(target: targetAgy, action: .read(id: "agy-ok", cwd: "/work/a"), agyDataDir: .desktop),
            workingDirectory: "/tmp",
            knownHosts: [],
            socket: nil
        )
        #expect(nextAgy.messages?.first?.text == "agy agy-ok")
    }
}
