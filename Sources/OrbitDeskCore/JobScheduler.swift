import Foundation
import Darwin

public struct JobRun: Codable, Identifiable, Sendable {
    public var id = UUID()
    public let scheduled, started: Date
    public var finished: Date?
    public var result: String
    public var threadID: String?
    public var displayResult: String {
        result.replacingOccurrences(of: "CLI 已完成", with: "进程已退出 · 结果待核实")
    }
}

public struct JobEntry: Identifiable, Sendable {
    public var id: String { job.id }
    public let job: ScheduledJob
    public let owned, paused, catchUp: Bool
    public let network, skillAccess: Bool
    public let next: Date?
    public let warning: String?
    public let runs: [JobRun]
}

public struct JobScheduler: Sendable {
    public enum Change: Sendable { case adopt, pause, resume, release, catchUp(Bool), network(Bool), skillAccess(Bool) }
    private struct Settings: Codable {
        let fingerprint: String
        var paused = false
        var catchUp = true
        var network: Bool?
        var skillAccess: Bool?
        var next: Date?
    }
    private struct State: Codable {
        var jobs = [String: Settings]()
        var claimedThrough = [String: Date]()
        var history = [String: [JobRun]]()
        var lastCheck: Date?
    }
    public struct Report: Sendable {
        public let entries: [JobEntry]
        public let notices: [String]
        public let lastCheck: Date?
        public let missing: [String: [JobRun]]
    }

    let home: URL
    private let root: URL
    private var fm: FileManager { .default }
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        root = home.appendingPathComponent("Library/Application Support/OrbitDesk/Scheduler")
    }

    private struct WorkerBusy: Error {}

    private func locked<T>(_ name: String, _ body: () throws -> T) throws -> T {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent(name).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CoreError("无法打开调度锁") }
        defer { close(fd) }
        guard flock(fd, name == "worker.lock" ? LOCK_EX | LOCK_NB : LOCK_EX) == 0 else {
            if name == "worker.lock" && errno == EWOULDBLOCK { throw WorkerBusy() }
            throw CoreError("无法取得调度锁")
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func state<T>(save: Bool = true, _ body: (inout State) throws -> T) throws -> T {
        try locked("state.lock") {
            let file = root.appendingPathComponent("jobs.json")
            var state = fm.fileExists(atPath: file.path)
                ? try JSONDecoder().decode(State.self, from: Data(contentsOf: file)) : State()
            let result = try body(&state)
            if save { try JSONEncoder().encode(state).write(to: file, options: .atomic) }
            return result
        }
    }

    private func scan() -> ([ScheduledJob], [String]) {
        let discovery = JobDiscovery(home: home)
        var jobs = [ScheduledJob](), notices = [String]()
        do { jobs += try discovery.codex() } catch { notices.append(error.localizedDescription) }
        do { jobs += try discovery.agy() } catch { notices.append(error.localizedDescription) }
        return (jobs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, notices)
    }

    private func warning(_ job: ScheduledJob, _ settings: Settings?) -> String? {
        if let problem = job.problem { return problem }
        if let settings {
            if !job.sourcePaused { return "原软件已启用，OrbitDesk 已停止调度" }
            if settings.fingerprint != job.fingerprint { return "原任务已变化，请重新确认接管" }
        }
        return nil
    }

    public func report() throws -> Report {
        let (jobs, notices) = scan()
        return try state(save: false) { state in
            let entries = jobs.map { job in
                let config = state.jobs[job.id]
                let issue = warning(job, config)
                let next = config == nil ? job.sourceNext : (issue == nil ? config?.next : nil)
                return JobEntry(job: job, owned: config != nil, paused: config?.paused ?? job.sourcePaused,
                    catchUp: config?.catchUp ?? true, network: config?.network == true,
                    skillAccess: job.skillName != nil && config?.skillAccess == true, next: next, warning: issue, runs: state.history[job.id] ?? [])
            }
            let missing = Set(state.jobs.keys).union(state.history.keys).subtracting(jobs.map(\.id))
            return Report(entries: entries, notices: notices, lastCheck: state.lastCheck,
                missing: Dictionary(uniqueKeysWithValues: missing.map { ($0, state.history[$0] ?? []) }))
        }
    }

    public func forgetUnavailable(_ id: String) throws {
        let job = scan().0.first { $0.id == id }
        try state { state in
            if let job, warning(job, state.jobs[id]) == nil { throw CoreError("来源已恢复，请刷新后核对。") }
            if let run = state.history[id]?.first, run.finished == nil { throw CoreError("请等待当前执行结束") }
            state.jobs[id] = nil
            state.history[id] = nil
            // Preserve claimedThrough to prevent a duplicate after re-adoption.
        }
    }

    public func change(_ original: ScheduledJob, _ action: Change, now: Date = Date()) throws {
        guard let job = scan().0.first(where: { $0.id == original.id }),
              original.fingerprint == job.fingerprint else { throw CoreError("任务已变化，请刷新") }
        let id = job.id
        let backup = job.sidecar?.deletingLastPathComponent().appendingPathComponent("sidecar.orbitdesk-paused")
        var moved: (URL, URL)?
        do {
            try state { state in
                switch action {
                case .adopt:
                    guard state.jobs[id] == nil, job.problem == nil else { throw CoreError("任务不可接管") }
                    guard let next = try JobSchedule(job.rule).next(after: now) else { throw CoreError("没有有效计划时间") }
                    if !job.sourcePaused {
                        guard let file = job.sidecar, let backup else { throw CoreError("请先在 Codex 暂停原任务") }
                        try fm.moveItem(at: file, to: backup)
                        moved = (file, backup)
                    }
                    state.jobs[id] = Settings(fingerprint: job.fingerprint, next: next)
                case .release:
                    guard state.history[id]?.first?.finished != nil || state.history[id]?.isEmpty != false else {
                        throw CoreError("请等待当前执行结束")
                    }
                    if let file = job.sidecar, let backup, job.sourcePaused {
                        guard !fm.fileExists(atPath: file.path) else { throw CoreError("原配置已存在，未覆盖。请先核对 sidecar.json 和备份。") }
                        guard state.jobs[id]?.fingerprint == job.fingerprint else { throw CoreError("备份已变化，未自动恢复。请先核对原配置。") }
                        try fm.moveItem(at: backup, to: file)
                        moved = (backup, file)
                    }
                    state.jobs[id] = nil
                case .pause:
                    state.jobs[id]?.paused = true
                    state.jobs[id]?.next = nil
                case .resume:
                    guard let config = state.jobs[id], warning(job, config) == nil,
                          let next = try JobSchedule(job.rule).next(after: now) else { throw CoreError("无法恢复此任务") }
                    state.jobs[id]?.next = next
                    state.jobs[id]?.paused = false
                case .network(let enabled):
                    guard job.agent == .codex, let config = state.jobs[id], warning(job, config) == nil else {
                        throw CoreError("请先核对任务来源与接管状态")
                    }
                    state.jobs[id]?.network = enabled
                case .skillAccess(let enabled):
                    guard job.skillName != nil, let config = state.jobs[id], warning(job, config) == nil else {
                        throw CoreError("仅可为已接管且明确指定技能的任务授权")
                    }
                    if enabled { _ = try Self.skillDirectory(home: home, job: job) }
                    state.jobs[id]?.skillAccess = enabled
                case .catchUp(let enabled): state.jobs[id]?.catchUp = enabled
                }
            }
        } catch {
            if let (from, to) = moved { try? fm.moveItem(at: to, to: from) }
            throw error
        }
    }

    public func tick() throws {
        try runWorker(clock: Date.init, execute: run)
    }

    // launchd does not start a second instance while the first one is still running.
    // Continue checking other jobs during long turns, without overlapping the same job.
    func runWorker(clock: @escaping @Sendable () -> Date,
                   execute: @escaping @Sendable (ScheduledJob, Bool, Bool) throws -> (String, String?)) throws {
        do {
            try locked("worker.lock") {
                let group = DispatchGroup()
                defer { group.wait() }
                var recovering = true
                repeat {
                    try claimDue(clock: clock, recovering: recovering) { job in
                        DispatchQueue.global(qos: .utility).async(group: group) {
                            do { try finish(job, clock: clock, execute: execute) }
                            catch { NSLog("OrbitDesk: 无法保存执行结果，下一次启动时将暂停该任务") }
                        }
                    }
                    recovering = false
                } while group.wait(timeout: .now() + 30) == .timedOut
            }
        } catch is WorkerBusy { return }
    }

    func tick(clock: () -> Date, execute: (ScheduledJob) throws -> String) throws {
        try locked("worker.lock") {
            try claimDue(clock: clock, recovering: true) { job in
                try finish(job, clock: clock) { job, _, _ in (try execute(job), job.threadID) }
            }
        }
    }

    private func claimDue(clock: () -> Date, recovering: Bool, launchJob: (ScheduledJob) throws -> Void) throws {
        let ids = try state { state in
            state.lastCheck = clock()
            for id in Array(state.history.keys) where recovering && state.history[id]?.first?.finished == nil {
                guard state.history[id]?.isEmpty == false else { continue }
                state.jobs[id]?.paused = true
                state.jobs[id]?.next = nil
                state.history[id]?[0].finished = clock()
                state.history[id]?[0].result = "上次执行中断，已暂停，请确认后恢复"
            }
            return state.jobs.compactMap { id, s in
                let running = state.history[id]?.first.map { $0.finished == nil } ?? false
                return !running && !s.paused && (s.next ?? .distantFuture) <= clock() ? id : nil
            }
        }
        for id in ids {
            guard let job = scan().0.first(where: { $0.id == id }) else { continue }
            let now = clock()
            let launch = try state { state -> Bool in
                guard var config = state.jobs[id], !config.paused, let due = config.next, due <= now else { return false }
                if warning(job, config) != nil {
                    config.paused = true
                    config.next = nil
                    state.jobs[id] = config
                    return false
                }
                let schedule = try JobSchedule(job.rule)
                config.next = schedule.next(after: now)
                config.paused = config.next == nil
                state.jobs[id] = config
                let slot = max(due, schedule.latest(at: now) ?? due)
                let delayed = now.timeIntervalSince(due) > 90
                let recent = !delayed || (config.catchUp && now.timeIntervalSince(slot) <= 86400)
                let last = state.claimedThrough[id] ?? .distantPast
                let duplicate = (job.lastRun ?? .distantPast) >= slot.addingTimeInterval(-60) || last >= slot
                state.claimedThrough[id] = max(last, slot)
                let skip = !recent || duplicate
                let result = duplicate ? "跳过重复执行" : !recent ? "错过已跳过" : delayed ? "补跑中" : "运行中"
                let run = JobRun(scheduled: slot, started: now, finished: skip ? now : nil, result: result)
                state.history[id] = [run] + Array((state.history[id] ?? []).prefix(99))
                return !skip
            }
            guard launch else { continue }
            try launchJob(job)
        }
    }

    private func finish(_ job: ScheduledJob, clock: () -> Date,
                        execute: (ScheduledJob, Bool, Bool) throws -> (String, String?)) throws {
        let id = job.id
        let outcome: String
        var threadID = job.threadID
        do {
            // Verify the origin again after committing the claim and before launching.
            guard let fresh = scan().0.first(where: { $0.id == id }),
                  fresh.sourcePaused, fresh.problem == nil, fresh.fingerprint == job.fingerprint,
                  fresh.lastRun == job.lastRun else { throw CoreError("来源发生变化，已取消此次执行") }
            let permissions = try state(save: false) { state -> (Bool, Bool) in
                guard let config = state.jobs[id], !config.paused, config.fingerprint == job.fingerprint else {
                    throw CoreError("当前任务已经暂停或变更")
                }
                return (config.network == true, config.skillAccess == true && job.skillName != nil)
            }
            (outcome, threadID) = try execute(job, permissions.0, permissions.1)
        } catch { outcome = "失败 · " + error.localizedDescription }
        try state { state in
            let delayed = state.history[id]?.first?.result == "补跑中"
            state.history[id]?[0].finished = clock()
            state.history[id]?[0].threadID = threadID
            state.history[id]?[0].result = (delayed ? "补跑 · " : "") + outcome
        }
    }

    func configuredProcess(_ job: ScheduledJob, network: Bool) throws -> Process {
        guard let cli = SSHConfig.resolveLocalCLI(job.agent) else { throw CoreError("未找到本机 CLI") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        let cwd = URL(fileURLWithPath: job.cwd)
        if job.agent == .agy { try fm.createDirectory(at: cwd, withIntermediateDirectories: true) }
        let resolved = cwd.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        guard resolved.path == cwd.standardizedFileURL.path, resolved.path != "/",
              resolved.path != home.path, fm.fileExists(atPath: resolved.path, isDirectory: &directory),
              directory.boolValue else { throw CoreError("工作目录缺失、过宽或包含符号链接") }
        process.currentDirectoryURL = resolved
        var env = ProcessInfo.processInfo.environment.filter { ["HOME","USER","LOGNAME","TMPDIR","LANG","SHELL"].contains($0.key) }
        if network {
            for (key, value) in ProcessInfo.processInfo.environment where
                ["HTTP_PROXY","HTTPS_PROXY","NO_PROXY","ALL_PROXY"].contains(key.uppercased()) {
                env[key] = value
            }
        }
        env["PATH"] = (SSHConfig.searchDirectories + ["/usr/bin","/bin","/usr/sbin","/sbin"]).joined(separator: ":")
        process.environment = env
        return process
    }

    private func run(_ job: ScheduledJob, network: Bool, skillAccess: Bool) throws -> (String, String?) {
        let process = try configuredProcess(job, network: network)
        let extra = skillAccess ? try Self.skillDirectory(home: home, job: job) : nil
        process.arguments = job.launchArguments(network: network, extraRoot: extra)
        var input = Data(job.prompt.utf8)
        if job.agent == .agy {
            let event: [String: Any] = ["event": "user", "message": ["role": "user", "content": job.prompt]]
            input = try JSONSerialization.data(withJSONObject: event)
            input.append(0x0a)
        }
        let output = try BoundedProcess().run(process, input: input, timeout: 900)
        return JobOutcome.parse(output.out, code: process.terminationStatus, fallback: job.threadID)
    }
}
