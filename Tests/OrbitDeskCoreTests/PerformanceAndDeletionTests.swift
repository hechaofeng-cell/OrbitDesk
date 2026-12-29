import Foundation
import Testing
@testable import OrbitDeskCore

private final class PoolMockTransport: AgentTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var onStdout: (@Sendable (String) -> Void)?
    private var onClose: (@Sendable () -> Void)?
    private let handler: @Sendable ([String: Any], @escaping @Sendable ([String: Any]) -> Void) -> Void
    private(set) var initCount = 0
    private(set) var methodsReceived: [String] = []
    private var closed = false
    let failBeforeFirstReply: Bool

    init(
        failBeforeFirstReply: Bool = false,
        handler: @escaping @Sendable ([String: Any], @escaping @Sendable ([String: Any]) -> Void) -> Void
    ) {
        self.failBeforeFirstReply = failBeforeFirstReply
        self.handler = handler
    }

    func start(
        onStdoutLine: @escaping @Sendable (String) -> Void,
        onStderrText: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) throws {
        lock.lock()
        self.onStdout = onStdoutLine
        self.onClose = onClose
        lock.unlock()
    }

    func writeLine(_ line: String) {
        lock.lock()
        let stdout = onStdout
        let shouldFail = failBeforeFirstReply
        lock.unlock()

        guard let data = line.data(using: .utf8),
              let packet = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

        let method = (packet["method"] as? String) ?? ""
        lock.lock()
        if method == "initialize" { initCount += 1 }
        if !method.isEmpty { methodsReceived.append(method) }
        lock.unlock()

        if shouldFail && method != "initialize" && method != "initialized" {
            DispatchQueue.global().async { self.closeGracefully() }
            return
        }

        let reply: @Sendable ([String: Any]) -> Void = { payload in
            guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: bytes, encoding: .utf8) else { return }
            stdout?(str)
        }

        let handler = self.handler
        let rawLine = line
        DispatchQueue.global().async {
            guard let d = rawLine.data(using: .utf8),
                  let parsed = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
            if method == "initialize", let id = parsed["id"] {
                reply(["id": id, "result": ["agentCapabilities": ["loadSession": true, "sessionCapabilities": ["list": [:]]]]])
            } else {
                handler(parsed, reply)
            }
        }
    }

    func closeGracefully() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        let closeCb = onClose
        lock.unlock()
        closeCb?()
    }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    var count = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

@Suite("Performance caching, persistent RPC pool, and deletion tests")
struct PerformanceAndDeletionTests {
    @Test("ThreadCacheStore persists, isolates keys, respects TTL, and mutates cleanly on delete")
    func threadCacheStoreLifecycle() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-cache-test-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("threads-v1.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ThreadCacheStore(fileURL: file)
        let desktopKey = ThreadCacheKey(host: "", agent: .agy, agySource: .desktop, archived: false)
        let allKey = ThreadCacheKey(host: "", agent: .agy, agySource: .all, archived: false)
        let t1 = ThreadSummary(id: "conv-11111111", title: "Demo 1", cwd: "/tmp/a", updatedMs: 1000, sourceDataDir: .desktop)
        let t2 = ThreadSummary(id: "conv-22222222", title: "Demo 2", cwd: "/tmp/b", updatedMs: 2000, sourceDataDir: .cli)

        store.save(CachedWorkspaceSnapshot(threads: [t1], updatedAt: Date()), for: desktopKey)
        store.save(CachedWorkspaceSnapshot(threads: [t1, t2], updatedAt: Date().addingTimeInterval(-120)), for: allKey)
        store.flushSync()

        // Reload from disk in a fresh store instance
        let reloaded = ThreadCacheStore(fileURL: file)
        let dSnap = try #require(reloaded.snapshot(for: desktopKey))
        let aSnap = try #require(reloaded.snapshot(for: allKey))
        #expect(dSnap.threads.count == 1)
        #expect(dSnap.isFresh(ttl: 45) == true)
        #expect(aSnap.threads.count == 2)
        #expect(aSnap.isFresh(ttl: 45) == false)

        // Mutating across agent+host updates both `.desktop` and `.all` cache views
        reloaded.mutateSnapshots(host: "", agent: .agy) { snap in
            snap.threads.removeAll { $0.id == "conv-11111111" }
        }
        #expect(reloaded.snapshot(for: desktopKey)?.threads.isEmpty == true)
        #expect(reloaded.snapshot(for: allKey)?.threads.map(\.id) == ["conv-22222222"])
    }

    @Test("PersistentAgentPool reuses warm connection across list and batchDeleteThreads")
    func persistentPoolReusesConnectionAndReportsPerThreadFailures() async throws {
        let spawns = CounterBox()
        let pool = PersistentAgentPool(idleTimeout: 120) { _, _, _, _, _ in
            _ = spawns.next()
            return PoolMockTransport { packet, reply in
                guard let id = packet["id"], let method = packet["method"] as? String else { return }
                if method == "thread/list" {
                    reply(["id": id, "result": ["data": [["id": "t1", "name": "A", "cwd": "/tmp", "updatedAt": 100]]]])
                } else if method == "thread/delete" {
                    let tid = (packet["params"] as? [String: Any])?["threadId"] as? String
                    if tid == "t-missing" {
                        reply(["id": id, "error": ["code": -32600, "message": "no rollout found for thread id t-missing"]])
                    } else {
                        reply(["id": id, "result": [:]])
                    }
                }
            }
        }

        let target = AgentTarget(agent: .codex, host: "")
        let listRes = try await pool.execute(
            request: AgentRequest(target: target, action: .list(cursor: nil, archived: false, includeModels: false)),
            workingDirectory: "/tmp",
            knownHosts: [],
            socket: nil
        )
        #expect(listRes.threads?.count == 1)

        let delRes = try await pool.execute(
            request: AgentRequest(target: target, action: .batchDeleteThreads(ids: ["t1", "t-missing", "t2"])),
            workingDirectory: "/tmp",
            knownHosts: [],
            socket: nil
        )
        let outcome = try #require(delRes.batchDelete)
        #expect(outcome.deletedIds == ["t1", "t2"])
        #expect(outcome.failures.count == 1)
        #expect(outcome.failures["t-missing"]?.contains("no rollout found") == true)
        #expect(outcome.failures["t-missing"]?.contains("-32600") == true)
        // Both list + 3 deletes ran over a single warm spawned process
        #expect(spawns.count == 1)

        await pool.closeAll()
    }

    @Test("PersistentAgentPool reconnects transparently once if a warm transport drops")
    func persistentPoolReconnectsOnce() async throws {
        let spawns = CounterBox()
        let pool = PersistentAgentPool(idleTimeout: 120) { _, _, _, _, _ in
            let idx = spawns.next()
            return PoolMockTransport(failBeforeFirstReply: idx == 1) { packet, reply in
                if let id = packet["id"], (packet["method"] as? String) == "thread/list" {
                    reply(["id": id, "result": ["data": [["id": "ok-1", "name": "Recovered", "cwd": "/tmp", "updatedAt": 1]]]])
                }
            }
        }

        let target = AgentTarget(agent: .codex, host: "")
        let res = try await pool.execute(
            request: AgentRequest(target: target, action: .list()),
            workingDirectory: "/tmp",
            knownHosts: [],
            socket: nil
        )
        #expect(res.threads?.first?.id == "ok-1")
        #expect(spawns.count == 2)
        await pool.closeAll()
    }

    @Test("AntigravityCleaner validates IDs and safely removes local files without touching summaries DB")
    func antigravityCleanerLocalSafety() throws {
        #expect(throws: CoreError.self) {
            _ = try AntigravityCleaner.validateConversationId("../evil")
        }
        #expect(throws: CoreError.self) {
            _ = try AntigravityCleaner.validateConversationId("abc;rm -rf /")
        }

        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("orbitdesk-agy-clean-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let cid = "1fa62754-c8b7-4682-945c-703a8aecd553"
        let base = root.appendingPathComponent("antigravity")
        let fm = FileManager.default
        try fm.createDirectory(at: base.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("brain/\(cid)"), withIntermediateDirectories: true)
        try fm.createDirectory(at: base.appendingPathComponent("annotations"), withIntermediateDirectories: true)

        let dbFile = base.appendingPathComponent("conversations/\(cid).db")
        let walFile = base.appendingPathComponent("conversations/\(cid).db-wal")
        let summaryDB = base.appendingPathComponent("conversation_summaries.db")
        try Data("x".utf8).write(to: dbFile)
        try Data("w".utf8).write(to: walFile)
        try Data("keep".utf8).write(to: summaryDB)

        try AntigravityCleaner.removeLocalConversationFiles(id: cid, dataDir: .desktop, geminiRoot: root.path)
        #expect(!fm.fileExists(atPath: dbFile.path))
        #expect(!fm.fileExists(atPath: walFile.path))
        #expect(!fm.fileExists(atPath: base.appendingPathComponent("brain/\(cid)").path))
        #expect(fm.fileExists(atPath: summaryDB.path))

        // Repeating deletion on already-absent files succeeds cleanly
        try AntigravityCleaner.removeLocalConversationFiles(id: cid, dataDir: .desktop, geminiRoot: root.path)
    }

    @Test("SSHConfig uses GSSAPIAuthentication=no, caches remote binary path, and passes agy app-data-dir")
    func sshOptimizationsAndAgyDataDir() throws {
        let args = try SSHConfig.sshArgs(host: "dev", socket: "/tmp/s", master: true)
        #expect(args.contains("-oGSSAPIAuthentication=no"))

        let cachedCmd = try SSHConfig.commandFor(
            target: AgentTarget(agent: .agy, host: "dev"),
            knownHosts: ["dev"],
            socket: "/tmp/s",
            agyDataDir: .desktop,
            remoteBinaryPath: "/home/u/.local/bin/agy"
        )
        let remoteStr = try #require(cachedCmd.arguments.last)
        #expect(remoteStr.contains("'/home/u/.local/bin/agy'"))
        #expect(remoteStr.contains("--app-data-dir antigravity"))
        #expect(!remoteStr.contains(".nvm/versions/node"))

        let errMsg = AgentSession.formatRPCError(
            agent: .agy,
            isRemote: true,
            code: -32000,
            message: "Authentication required",
            data: nil,
            agyDataDir: .desktop
        )
        #expect(errMsg.contains("远端 Antigravity"))
        #expect(errMsg.contains("agy acp --app-data-dir antigravity --login"))
    }
}
