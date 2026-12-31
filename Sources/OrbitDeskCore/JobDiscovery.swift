import Foundation
import SQLite3
import CryptoKit

public struct ScheduledJob: Identifiable, Sendable {
    public let id, name, rule, kind, cwd, prompt: String
    public let sourcePaused: Bool
    public let sourceNext: Date?
    public let problem: String?
    let agent: AgentKind
    let arguments: [String]
    public var threadID: String? {
        guard agent == .codex, let index = arguments.firstIndex(of: "resume"),
              index + 1 < arguments.count, UUID(uuidString: arguments[index+1]) != nil else { return nil }
        return arguments[index+1]
    }

    // Only an explicit, unambiguous skill reference can offer an optional write grant.
    public var skillName: String? {
        guard agent == .codex else { return nil }
        let names = Set(prompt.matches(of: /(?:^|\s)\$([a-zA-Z0-9_-]{1,80})(?=\s|$)/).map { String($0.output.1) })
        return names.count == 1 ? names.first : nil
    }

    // Keep execution options separate from the original source fingerprint.
    func launchArguments(network: Bool, extraRoot: URL? = nil) -> [String] {
        guard agent == .codex else { return arguments }
        var args = arguments
        args.insert(contentsOf: ["--json"] + sandboxOptions(network: network, extraRoot: extraRoot), at: 1)
        return args
    }
    let fingerprint: String
    let sidecar: URL?
    let lastRun: Date?

    init(id: String, name: String, rule: String, kind: String, cwd: String, prompt: String,
         sourcePaused: Bool, sourceNext: Date?, problem: String?, agent: AgentKind, arguments: [String],
         sidecar: URL? = nil, lastRun: Date? = nil, extra: String = "") {
        self.id = id
        self.name = name
        self.rule = rule
        self.kind = kind
        self.cwd = cwd
        self.prompt = prompt
        self.sourcePaused = sourcePaused
        self.sourceNext = sourceNext
        self.agent = agent
        self.arguments = arguments
        self.sidecar = sidecar
        self.lastRun = lastRun
        let valid = (try? JobSchedule(rule)) != nil
        self.problem = problem ?? (!valid ? "暂不支持此时间规则" :
            (prompt.isEmpty || !cwd.hasPrefix("/") ? "缺少提示词或本地目录" : nil))
        let data = try? JSONEncoder().encode([id, name, rule, kind, cwd, prompt, extra] + arguments)
        fingerprint = SHA256.hash(data: data ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

struct JobDiscovery {
    let home: URL
    private let fm = FileManager.default

    func query(_ url: URL, _ sql: String) throws -> [[String]] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw CoreError("无法读取 " + url.lastPathComponent)
        }
        sqlite3_busy_timeout(db, 500)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw CoreError("不兼容的索引 " + url.lastPathComponent)
        }
        var rows = [[String]]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(stmt)).map {
                    sqlite3_column_text(stmt, $0).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE: return rows
            default: throw CoreError("索引读取失败")
            }
        }
    }

    func codex() throws -> [ScheduledJob] {
        let root = home.appendingPathComponent(".codex")
        let file = root.appendingPathComponent("sqlite/codex.db")
        guard fm.fileExists(atPath: file.path) else { return [] }
        let records = try query(file, """
            SELECT id,name,kind,status,rrule,cwds,target_thread_id,execution_environment,remote_host,
                   model,reasoning_effort,prompt,next_run_at,last_run_at,account_id,local_environment_config_path
            FROM automations WHERE status IN ('ACTIVE','PAUSED')
            """)
        var folders = [String: String]()
        if records.contains(where: { $0[2] == "heartbeat" }) {
            for row in (try? query(root.appendingPathComponent("state_5.sqlite"),
                "SELECT id,cwd FROM threads WHERE archived=0")) ?? [] { folders[row[0]] = row[1] }
        }
        func time(_ ms: String) -> Date? { Double(ms).map { Date(timeIntervalSince1970: $0 / 1000) } }
        return records.map { r in
            var args = ["exec", "--sandbox", "workspace-write", "--skip-git-repo-check"]
            if !r[9].isEmpty { args.append("--model=" + r[9]) }
            if ["minimal","low","medium","high","xhigh"].contains(r[10]) {
                args += ["-c", "model_reasoning_effort=" + r[10]]
            }
            let heartbeat = r[2] == "heartbeat"
            let dirs = (try? JSONDecoder().decode([String].self, from: Data(r[5].utf8))) ?? []
            let cwd = heartbeat ? folders[r[6]] ?? "" : dirs.first ?? ""
            var issue: String?
            if !r[8].isEmpty || !["","local"].contains(r[7]) || !r[15].isEmpty {
                issue = "远端、工作树或自定义环境仅供查看"
            } else if heartbeat {
                if UUID(uuidString: r[6]) == nil || cwd.isEmpty { issue = "原会话不可用" }
                args += ["resume", r[6]]
            } else if r[2] != "cron" || dirs.count != 1 { issue = "仅可接管单目录项目任务" }
            args.append("-")
            return ScheduledJob(id: "codex:" + r[0], name: r[1], rule: r[4], kind: heartbeat ? "Codex 心跳" : "Codex",
                cwd: cwd, prompt: r[11], sourcePaused: r[3] == "PAUSED", sourceNext: time(r[12]),
                problem: issue, agent: .codex, arguments: args, lastRun: time(r[13]), extra: r[14])
        }
    }

    func agy() throws -> [ScheduledJob] {
        let root = home.appendingPathComponent(".gemini/config/sidecars")
        guard fm.fileExists(atPath: root.path) else { return [] }
        var jobs = [ScheduledJob]()
        for dir in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let file = dir.appendingPathComponent("sidecar.json")
            let backup = dir.appendingPathComponent("sidecar.orbitdesk-paused")
            let paused = fm.fileExists(atPath: backup.path)
            let src = paused ? backup : file
            guard (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? src.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  (try? src.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: src),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["builtin"] as? String == "schedule",
                  let args = obj["args"] as? [String], let rule = args.first else { continue }
            var cli = ["--sandbox", "--disable-slash-commands", "--print-timeout", "14m",
                       "--input-format", "stream-json", "--output-format", "stream-json", "-p="]
            var issue: String?
            if args.count == 6 && args[3].hasPrefix("--model=") { cli.insert(args[3], at: 0) }
            if !(args.count == 5 || (args.count == 6 && args[3].hasPrefix("--model="))) ||
                args[1] != "agentapi" || args[2] != "new-conversation" || args[args.count - 2] != "--" {
                issue = "自定义命令或复用会话仅供查看"
            }
            if paused && fm.fileExists(atPath: file.path) { issue = "原任务已恢复，停止调度" }
            let id = dir.lastPathComponent
            jobs.append(ScheduledJob(id: "agy:" + id, name: obj["display_name"] as? String ?? id,
                rule: rule, kind: "Antigravity", cwd: home.appendingPathComponent("Library/Application Support/OrbitDesk/ScheduledWorkspace").path, prompt: args.last ?? "",
                sourcePaused: paused, sourceNext: nil, problem: issue, agent: .agy, arguments: cli,
                sidecar: file, extra: SHA256.hash(data: data).description))
        }
        return jobs
    }
}
