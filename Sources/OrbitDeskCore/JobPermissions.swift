import Foundation

extension ScheduledJob {
    func sandboxOptions(network: Bool, extraRoot: URL?) -> [String] {
        var options = ["-c", "sandbox_workspace_write.network_access=" + (network ? "true" : "false")]
        if let skillName, let root = extraRoot, root.lastPathComponent == skillName {
            let path = root.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            options += ["-c", "sandbox_workspace_write.writable_roots=[\"\(path)\"]"]
        }
        return options
    }
}

extension JobScheduler {
    static func skillDirectory(home: URL, job: ScheduledJob) throws -> URL {
        guard let name = job.skillName else { throw CoreError("请在任务中明确指定一个技能。") }
        let root = home.appendingPathComponent(".codex/skills").appendingPathComponent(name)
        let manifest = root.appendingPathComponent("SKILL.md")
        let fm = FileManager.default
        guard root.resolvingSymlinksInPath().path == root.path,
              manifest.resolvingSymlinksInPath().path == manifest.path,
              fm.isReadableFile(atPath: manifest.path), fm.isWritableFile(atPath: root.path) else {
            throw CoreError("技能目录不存在、不可写或包含符号链接。")
        }
        return root
    }

    public func checkPermissions(_ entry: JobEntry) throws -> String {
        guard let current = try report().entries.first(where: { $0.id == entry.id }),
              current.owned, current.warning == nil, current.job.agent == .codex,
              current.job.fingerprint == entry.job.fingerprint,
              current.network == entry.network, current.skillAccess == entry.skillAccess else {
            throw CoreError("权限或任务已变更，请刷新后重新测试。")
        }
        let job = current.job
        let extra = current.skillAccess ? try Self.skillDirectory(home: home, job: job) : nil
        let base = ["sandbox", "-c", "sandbox_mode=\"workspace-write\""] +
            job.sandboxOptions(network: current.network, extraRoot: extra) + ["--"]
        func probe(_ args: [String]) throws -> Int32 {
            let process = try configuredProcess(job, network: current.network)
            process.arguments = base + args
            // A standalone sandbox probe lacks the Codex session context used by the skill.
            if let thread = job.threadID { process.environment?["CODEX_THREAD_ID"] = thread }
            _ = try BoundedProcess().run(process, timeout: 30)
            return process.terminationStatus
        }
        guard try probe(["/bin/test", "-w", "."]) == 0 else {
            throw CoreError("工作目录不可写，请检查目录权限。")
        }
        if let extra, try probe(["/bin/test", "-w", extra.path]) != 0 {
            throw CoreError("技能目录不可写，请检查目录权限。")
        }
        return "工作目录可写" + (extra == nil ? "" : " · 技能目录可写") +
            (entry.network ? " · 已允许联网，未访问外部服务" : " · 联网未开启")
    }
}
