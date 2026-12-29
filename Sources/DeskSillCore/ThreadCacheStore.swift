import Foundation

/// Cache key isolating snapshots by host, agent, Antigravity source, and archived state.
public struct ThreadCacheKey: Hashable, Codable, Sendable {
    public var host: String
    public var agent: AgentKind
    public var agySource: AgyDataSource
    public var archived: Bool

    public init(host: String, agent: AgentKind, agySource: AgyDataSource = .all, archived: Bool = false) {
        self.host = host
        self.agent = agent
        self.agySource = agent == .agy ? agySource : .all
        self.archived = agent == .codex ? archived : false
    }

    public var storageKey: String {
        "\(agent.rawValue)|\(host)|\(agySource.rawValue)|\(archived ? "1" : "0")"
    }
}

public struct CachedWorkspaceSnapshot: Codable, Equatable, Sendable {
    public var threads: [ThreadSummary]
    public var cursor: String?
    public var models: [ModelOption]
    public var updatedAt: Date

    public init(
        threads: [ThreadSummary],
        cursor: String? = nil,
        models: [ModelOption] = [],
        updatedAt: Date = Date()
    ) {
        self.threads = threads
        self.cursor = cursor
        self.models = models
        self.updatedAt = updatedAt
    }

    public func isFresh(ttl: TimeInterval, now: Date = Date()) -> Bool {
        now.timeIntervalSince(updatedAt) < ttl
    }
}

/// Persistent Stale-While-Revalidate disk cache for thread lists and model catalogs.
/// Keeps an in-memory mirror loaded at init for synchronous zero-flicker hydration on app launch,
/// and flushes mutations atomically to disk on a dedicated serial queue.
public final class ThreadCacheStore: @unchecked Sendable {
    private struct DiskEnvelope: Codable {
        var version: Int = 1
        var entries: [String: CachedWorkspaceSnapshot]
    }

    public static let defaultTTL: TimeInterval = 45

    private let fileURL: URL
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.desksill.thread-cache-io", qos: .utility)
    private var entries: [String: CachedWorkspaceSnapshot] = [:]

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("DeskSill Agent/cache", isDirectory: true)
                .appendingPathComponent("threads-v1.json")
        }
        self.entries = Self.loadFromDisk(url: self.fileURL)
    }

    private static func loadFromDisk(url: URL) -> [String: CachedWorkspaceSnapshot] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let env = try? decoder.decode(DiskEnvelope.self, from: data), env.version == 1 else {
            return [:]
        }
        return env.entries
    }

    public func snapshot(for key: ThreadCacheKey) -> CachedWorkspaceSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key.storageKey]
    }

    public func entryCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func totalCachedThreads() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.reduce(0) { $0 + $1.threads.count }
    }

    public func save(_ snapshot: CachedWorkspaceSnapshot, for key: ThreadCacheKey) {
        let copy: [String: CachedWorkspaceSnapshot]
        lock.lock()
        entries[key.storageKey] = snapshot
        copy = entries
        lock.unlock()
        persistAsync(copy)
    }

    /// Updates all cached snapshots matching a target (e.g. removing deleted threads across `.all`/`.desktop`/`.cli` keys).
    public func mutateSnapshots(
        host: String,
        agent: AgentKind,
        archived: Bool? = nil,
        transform: (inout CachedWorkspaceSnapshot) -> Void
    ) {
        let copy: [String: CachedWorkspaceSnapshot]
        var changed = false
        lock.lock()
        let prefix = "\(agent.rawValue)|\(host)|"
        for (k, var snap) in entries where k.hasPrefix(prefix) {
            if let archived {
                let wantSuffix = archived ? "|1" : "|0"
                guard k.hasSuffix(wantSuffix) else { continue }
            }
            let before = snap
            transform(&snap)
            if snap != before {
                entries[k] = snap
                changed = true
            }
        }
        copy = entries
        lock.unlock()
        if changed {
            persistAsync(copy)
        }
    }

    public func clearAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        let url = fileURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func flushSync() {
        let copy: [String: CachedWorkspaceSnapshot]
        lock.lock()
        copy = entries
        lock.unlock()
        ioQueue.sync {
            Self.writeToDisk(copy, url: self.fileURL)
        }
    }

    private func persistAsync(_ snapshotMap: [String: CachedWorkspaceSnapshot]) {
        let url = fileURL
        ioQueue.async {
            Self.writeToDisk(snapshotMap, url: url)
        }
    }

    private static func writeToDisk(_ snapshotMap: [String: CachedWorkspaceSnapshot], url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(DiskEnvelope(entries: snapshotMap)) else { return }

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
